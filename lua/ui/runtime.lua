local d = side2.draw
local windows, modules, helpers = {}, {}, {}
local module_errors = {}
local current, scope
local ui = {}
side2.ui = ui
ui.request_animation_frame = d.request_animation_frame
if side2.system then
    ui.set_cursor = side2.system.set_cursor
    ui.zoom = side2.system.zoom
    ui.font_size = side2.system.font_size
    ui.after = side2.system.after
    ui.reload = side2.system.reload
    ui.daemon_reload = side2.system.daemon_reload
    ui.cwd = side2.system.cwd
end

local function window(id)
    windows[id] = windows[id] or {panes={}, hits={}, x=-1, y=-1}
    return windows[id]
end
local function inside(r, x, y)
    return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h
end
local function load_module(path)
    local chunk, err = loadfile(path)
    if not chunk then return {error = err} end
    local ok, mod = pcall(chunk)
    if not ok then return {error = tostring(mod)} end
    if type(mod) ~= "table" or type(mod.draw) ~= "function" then
        return {error = "Pane needs draw(state, ctx, rect)"}
    end
    return mod
end
local function invoke(p, name, ...)
    local mod = modules[p.path]
    local fn = mod and mod[name]
    if not fn then return end
    if p.runtime_error then return end
    local ok, result = pcall(fn, p.state, ...)
    if not ok then
        p.runtime_error = tostring(result)
        p.error = p.runtime_error
        return
    end
    return result
end

function ui.inspect_info()
    if not current then return {} end
    local errs = {}
    for _, p in pairs(current.panes or {}) do
        if p.error then errs[#errs + 1] = {name = p.name, path = p.path, error = p.error} end
    end
    return {
        hovered_pane = current.hovered_pane,
        hovered_path = current.hovered_path,
        hovered_hit = current.hovered_hit,
        mouse_x = current.x or -1,
        mouse_y = current.y or -1,
        last_key = side2.keys and side2.keys.last_dispatch or nil,
        errors = errs,
    }
end

function ui.load(relpath)
    if helpers[relpath] ~= nil then return helpers[relpath] end
    local full = relpath:sub(1, 1) == "/" and relpath or (SIDE2_UI_DIR .. "/" .. relpath)
    local chunk, err = loadfile(full)
    if not chunk then error(err) end
    local mod = chunk()
    helpers[relpath] = mod
    return mod
end

function ui.state(name)
    local p = current and current.panes[name]
    return p and p.state
end

function ui.mouse()
    if not current then return -1, -1 end
    return current.x or -1, current.y or -1
end

function ui.capture(id)
    if not current then return end
    current.captured = id
    current.capture_scope = scope
end

function ui.release_capture()
    if not current then return end
    current.captured = nil
    current.capture_scope = nil
end

function ui.captured()
    return current and current.captured
end

function ui.hit(id, x, y, w, h)
    local cx, cy, cw, ch = d.clip()
    local key = (scope or "") .. "/" .. tostring(id)
    local r = {x = math.max(cx, x), y = math.max(cy, y), key = key}
    r.w = math.min(cx + cw, x + w) - r.x
    r.h = math.min(cy + ch, y + h) - r.y
    current.hits[#current.hits + 1] = r
    local clicked = current.clicked == key
    local rclicked = current.rclicked == key
    local dbl = current.dblclicked == key
    if clicked then current.clicked = nil end
    if rclicked then current.rclicked = nil end
    if dbl then current.dblclicked = nil end
    local hov = r.w > 0 and r.h > 0 and inside(r, current.x, current.y)
    if hov then
        current.hovered_hit = key
    end
    return {
        hovered = hov,
        pressed = current.pressed == key,
        clicked = clicked,
        right_clicked = rclicked,
        double_clicked = dbl,
    }
end

function ui.mount(name, r, path, ...)
    path = path or SIDE2_UI_DIR .. "/panes/" .. name .. ".lua"
    local p = current.panes[name]
    if not p then
        modules[path] = modules[path] or load_module(path)
        p = {name = name, path = path, state = {}, error = modules[path].error}
        current.panes[name] = p
        invoke(p, "init")
    end
    current.order[#current.order + 1] = p
    p.rect = r
    local full_overlay = (r.x == 0 and r.y == 0 and r.w == (current.w or 0) and r.h == (current.h or 0))
    local overlay_active = (p.state and (p.state.open or p.state.mode))
    if r.w > 0 and r.h > 0 and inside(r, current.x or -1, current.y or -1)
        and name ~= "inspector" and (not full_overlay or overlay_active) then
        current.hovered_pane = name
        current.hovered_path = path
    end
    local _, _, _, _, depth = d.clip()
    d.push_clip(r.x, r.y, r.w, r.h)
    local parent = scope
    scope = name
    local before = d.shader_scope()
    invoke(p, "draw", d, r, ...)
    while d.shader_scope() > before do d.pop_shader() end
    scope = parent
    d.restore_clip(depth)
    if p.error then
        d.push_clip(r.x, r.y, r.w, r.h)
        local has_fallback = modules[p.path] and type(modules[p.path].draw) == "function" and not p.runtime_error
        if has_fallback then
            local bar_h = math.min(24, math.max(18, r.h))
            d.rect(r.x + 2, r.y + 2, math.max(40, r.w - 4), bar_h, 0x8b2434ee, 4)
            d.text(r.x + 8, r.y + 4, "Lua err (" .. name .. "): " .. tostring(p.error), 0xffffffff)
        else
            d.rect(r.x, r.y, r.w, r.h, 0x792f3cff, 4)
            d.text(r.x + 5, r.y + 2, name .. "  " .. p.error, 0xffffffff)
        end
        d.pop_clip()
    end
    return p.state, p.error
end

local function load_commands_and_user_overlay()
    helpers = {}
    local cmd_path = SIDE2_UI_DIR .. "/commands.lua"
    local f = io.open(cmd_path, "r")
    if f then
        f:close()
        pcall(function() ui.load("commands.lua") end)
    end
    local ui_path = SIDE2_UI_PATH or ""
    if not os.getenv("SIDE2_NO_USER_CONFIG") and ui_path:match("lua/ui/init%.lua$") then
        local home = os.getenv("HOME")
        if home and home ~= "" then
            local user_init = home .. "/.config/side2/init.lua"
            local uf = io.open(user_init, "r")
            if uf then
                uf:close()
                local chunk, err = loadfile(user_init)
                if chunk then
                    local ok, rerr = pcall(chunk, side2)
                    if not ok then
                        side2._user_config_error = tostring(rerr)
                    else
                        side2._user_config_error = nil
                    end
                else
                    side2._user_config_error = tostring(err)
                end
            end
        end
    end
end

load_commands_and_user_overlay()

function side2_wrap(root)
    local draw, event, reload = root.draw, root.on_event, root.on_reload
    root.draw = function(s, w, h, id)
        current = window(id)
        current.w, current.h = w, h
        current.swallow_text = false
        current.hits = {}
        s.hint_hits = current.hits
        current.order = {}
        current.hovered_pane = nil
        current.hovered_path = nil
        current.hovered_hit = nil
        scope = nil
        for _, p in pairs(current.panes) do p.rect = nil end
        draw(s, w, h, id)
        current.clicked = nil
        current.rclicked = nil
        current.dblclicked = nil
    end
    root.on_event = function(s, ev)
        current = window(ev.window)
        local pointer = ev.kind ~= "key" and ev.kind ~= "text"
        if pointer then
            current.x, current.y = ev.x, ev.y
            local target
            for i = #current.hits, 1, -1 do
                local h = current.hits[i]
                if h.w > 0 and h.h > 0 and inside(h, ev.x, ev.y) then
                    target = h.key
                    break
                end
            end
            if ev.kind == "down" then
                if (ev.button or 1) == 3 then
                    current.rpressed = target
                else
                    current.pressed = target
                end
            elseif ev.kind == "up" then
                if (ev.button or 1) == 3 then
                    if current.rpressed == target then current.rclicked = target end
                    current.rpressed = nil
                else
                    if current.pressed == target then
                        current.clicked = target
                        if (ev.clicks or 1) >= 2 then current.dblclicked = target end
                    end
                    current.pressed = nil
                end
            end
            if current.captured then
                local cap_scope = current.capture_scope
                local handled = false
                if cap_scope and current.panes[cap_scope] then
                    handled = invoke(current.panes[cap_scope], "on_event", ev) and true or false
                elseif event then
                    handled = event(s, ev) and true or false
                end
                if ev.kind == "up" then
                    current.captured = nil
                    current.capture_scope = nil
                end
                if handled then return true end
            end
        end
        local ok_po, po = pcall(ui.load, "pane_popout.lua")
        local is_popout = s.popouts and s.popouts[ev.window] ~= nil
        if ok_po and po and po.on_event and po.on_event(s, ev) then return true end
        if is_popout then
            for i = #(current.order or {}), 1, -1 do
                local p = current.order[i]
                if p.rect and (not pointer or inside(p.rect, ev.x, ev.y)) and invoke(p, "on_event", ev) then
                    return true
                end
            end
            return false
        end
        local ok_z, pz = pcall(ui.load, "pane_zoom.lua")
        if ok_z and pz and pz.on_event and pz.on_event(s, ev) then return true end
        local function any_modal_open()
            for _, oname in ipairs({"settings", "palette", "picker", "inbox", "overview", "task_review", "herdr_picker", "pane_switcher", "hints", "active_agents"}) do
                local os = current.panes[oname] and current.panes[oname].state
                if os and (os.open or os.mode) then return true end
            end
            local sb = current.panes["sidebar"] and current.panes["sidebar"].state
            if sb and sb.modal then return true end
            return false
        end
        if ev.kind == "space_hold_allowed" then
            return (not root.disable_key_dispatch) and (not any_modal_open())
                and side2.keys ~= nil and side2.keys.allow_hold_space ~= nil
                and side2.keys.allow_hold_space()
        end
        if ev.kind == "space_chord_probe" then
            return (not root.disable_key_dispatch) and (not any_modal_open())
                and side2.keys ~= nil and side2.keys.has_space_chord ~= nil
                and side2.keys.has_space_chord(ev)
        end
        if ev.kind == "space_chord" then
            if (not root.disable_key_dispatch) and (not any_modal_open())
                and side2.keys ~= nil and side2.keys.dispatch_space_chord ~= nil
                and side2.keys.dispatch_space_chord(ev, s) then
                current.swallow_text = true
                return true
            end
            return false
        end
        -- Swallow companion SDL_EVENT_TEXT_INPUT for keys consumed by multi-step Emacs chords!
        if ev.kind == "text" and (current.swallow_text or (side2.keys and side2.keys.is_pending and side2.keys.is_pending())) then
            current.swallow_text = false
            return true
        end
        if ev.kind == "key" then
            current.swallow_text = false
            -- When a modal overlay (settings/palette/picker/inbox/etc.) is NOT open, let active
            -- multi-step chord prefixes (e.g. `Space f e`, `Space f Ctrl+c`, `Alt+Space ...`) fire first!
            if side2.keys and not root.disable_key_dispatch and side2.keys.should_intercept_prefix then
                if not any_modal_open() and side2.keys.should_intercept_prefix(ev) then
                    if side2.keys.dispatch(ev, s) then
                        if not ev.ctrl and not ev.super then  -- Alt chords may still emit text on some layouts
                            current.swallow_text = true
                        end
                        return true
                    end
                end
            end
        end
        for i = #(current.order or {}), 1, -1 do
            local p = current.order[i]
            if p.rect and (not pointer or inside(p.rect, ev.x, ev.y)) and invoke(p, "on_event", ev) then
                return true
            end
        end
        if event and event(s, ev) then return true end
        if ev.kind == "key" and side2.keys and side2.keys.dispatch and not root.disable_key_dispatch then
            if side2.keys.dispatch(ev, s) then
                if not ev.ctrl and not ev.super then  -- Alt chords may still emit text on some layouts
                    current.swallow_text = true
                end
                return true
            end
        end
        return false
    end
    root.on_reload = function(s)
        load_commands_and_user_overlay()
        for path, prev in pairs(modules) do
            local fresh = load_module(path)
            if fresh.error then
                -- Keep last-working module live so UI stays interactive during syntax errors!
                module_errors[path] = fresh.error
                if not prev or not prev.draw then
                    modules[path] = fresh
                end
            else
                module_errors[path] = nil
                modules[path] = fresh
            end
        end
        for _, w in pairs(windows) do
            for _, p in pairs(w.panes) do
                p.runtime_error = nil
                p.error = module_errors[p.path] or (modules[p.path] and modules[p.path].error)
                if not p.error then
                    invoke(p, "on_reload")
                end
            end
        end
        if reload then reload(s) end
    end
    local changed = root.on_windows
    root.on_windows = function(s)
        local alive = {}
        for _, id in ipairs(side2.window.list()) do alive[id] = true end
        for id in pairs(windows) do if not alive[id] then windows[id] = nil end end
        if changed then changed(s) end
    end
    return root
end
