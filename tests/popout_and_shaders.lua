-- Run directly under LuaJIT for persistence, routing and clock tests, or as
-- a desktop gate to compile and draw both effects through the Vulkan backend.
local root = assert(os.getenv("SIDE2_ROOT"))
if side2 then
    local fx, d = side2.ui.load("shader_fx.lua"), side2.draw
    return {
        init = function(s) s.frame = 0 end,
        draw = function(s, w, h)
            s.frame = s.frame + 1
            local key = "editor.1"
            if s.frame == 1 then
                s.pane_shaders = {["local:" .. key] = "vignette"}
            elseif s.frame == 2 then
                s.pane_shaders = {}
                s.pane_focus_pulse = true
                fx.on_focus_change(s, key, "local")
            elseif s.frame >= 3 then
                s.shader_pulse_start = nil
            end
            local before = d.shader_scope()
            d.push_clip(8, 8, w - 16, h - 16)
            local pushed = fx.push_pane_shader(s, d, "local", key, true, 0x80cfbaff)
            assert(pushed == (s.frame <= 2))
            d.rect(8, 8, w - 16, h - 16, 0x203948ff)
            d.text(24, 24, "Pane effects", 0xcbdedaff)
            fx.pop_pane_shader(d, pushed)
            d.pop_clip()
            assert(d.shader_scope() == before)
            if s.frame == 4 then
                assert(side2.state.info().notice == "", side2.state.info().notice)
                print("per-pane vignette and focus shaders verified on the desktop")
            end
        end,
    }
end

local function noop() end
local clock, next_id, writes, reads = 1000, 0, 0, 0
local timers, windows, commands = {}, {}, {}
local config, host, remote_status = nil, "local", "disconnected"
local offline_status = "disconnected"
local function after(ms, fn)
    timers[#timers + 1] = {at = clock + ms, fn = fn}
end
local function advance(ms)
    local until_time = clock + ms
    while #timers > 0 do
        table.sort(timers, function(a, b) return a.at < b.at end)
        if timers[1].at > until_time then break end
        local t = table.remove(timers, 1)
        clock = t.at
        t.fn()
    end
    clock = until_time
end
local function open(desc)
    next_id = next_id + 1
    windows[next_id] = {role = desc.role, title = desc.title, width = desc.width or 960, height = desc.height or 680}
    return next_id
end
local function find(role)
    for id, desc in pairs(windows) do if desc.role == role then return id end end
end
local win = {open = open, list = function()
    local ids = {}
    for id in pairs(windows) do ids[#ids + 1] = id end
    return ids
end, describe = function(id) return assert(windows[id]) end, close = function(id) windows[id] = nil end}
local title = 'Compiler "output"\nα'
local tab = {id = 17, space_id = 1, nodes = {{kind = "terminal", session_id = 4}, {kind = "editor", buffer_id = 9}}}
local leaf = 1
local modules = {
    ["pane_windows.lua"] = {current_leaf = function() return leaf end, leaf_title = function() return title end,
        dock_entity = function() return true end},
    ["navigation.lua"] = {active = function() return nil, nil, tab end, leaves = function() return {1, 2} end},
    ["toolkit.lua"] = {theme = {}, truncate = function(str) return str end, button = function() return {} end},
}
side2 = {
    state = {info = function() return {host = host} end, summaries = function()
        return {{id = 4, alive = true}, {id = 5, alive = false}}
    end, buffers = function() return host == "local" and {9} or {12} end},
    ui = {load = function(name) return assert(modules[name], name) end, after = after},
    window = win,
    commands = {register = function(id, spec) commands[id] = spec end},
    draw = {measure_text = function() return 18, 12 end, rect = noop, text = noop, push_clip = noop, pop_clip = noop},
    system = {now_ms = function() return clock end, config_read = function(name)
        assert(name == "windows.lua"); reads = reads + 1; return config
    end, config_write = function(name, src) assert(name == "windows.lua"); writes = writes + 1; config = src end},
    hosts = {all_spaces = function() return {{id = "builder", status = remote_status,
        statuses = {[4] = {alive = true}, [5] = {alive = false}}}, {id = "offline", status = offline_status}} end,
        select = function(id) host = id; return true end},
}
modules["templates.lua"] = dofile(root .. "/lua/ui/templates.lua")
local pop = dofile(root .. "/lua/ui/pane_popout.lua")
local fx = dofile(root .. "/lua/ui/shader_fx.lua")
local function saved() return assert(load(config, "@windows.lua", "t", {}))() end
local function append_saved(row)
    config = config:gsub("}%s*$", function() return "  " .. row .. ",\n}" end)
end

local function persistence()
    local workspace = open({role = "workspace", title = "Main"})
    local s = {}
    pop.register(s)
    local id = assert(pop.pop_out(s))
    assert(writes == 0 and #timers == 1)
    windows[id].width, windows[id].height = 802, 601
    local ws = {tabs = {tab}, spaces = {{id = 1}}, rev = 1}
    for _ = 1, 5 do
        pop.draw_popout_window(s, id, 401, 301, ws, {}, function(t)
            assert(t.nodes[1].session_id == 4)
        end)
    end
    assert(#timers == 1, "one resize timer")
    advance(500)
    assert(writes == 1)
    local v = saved()[1]
    assert(v.title == title and v.width == 802 and v.height == 601 and v.origin_tab_id == 17 and v.origin_leaf == 1)
    assert(v.host == "local" and v.key == "terminal.4" and v.role == "pane:terminal.4")

    -- Close/restart the mocked GUI, keeping only its serialized file. Include
    -- a legacy-open role, a dead terminal, an unknown tool and delayed hosts.
    win.close(id)
    local legacy = open({role = "pane:editor.9", title = "Legacy"})
    for _, tuple in ipairs({
        {"editor.9", "local"}, {"editor.9", "local"}, {"terminal.5", "local"}, {"editor.404", "local"},
        {"pane.results", "local"}, {"pane.nonexistent", "local"}, {"terminal.4", "builder"},
        {"terminal.5", "builder"}, {"editor.12", "builder"}, {"editor.9", "builder"},
        {"pane.results", "offline"},
    }) do
        local key, owner = unpack(tuple)
        local role = "pane:" .. key .. (owner ~= "local" and "@" .. owner or "")
        append_saved(('{role=%q,key=%q,host=%q,title=%q,width=640,height=480,origin_tab_id=22,origin_leaf=3}')
            :format(role, key, owner, "Saved"))
    end
    s = {}
    pop.register(s)
    commands["pane.restore_popouts"].run()
    pop.restore_saved(s)
    assert(reads == 1 and #win.list() == 4)
    id = assert(find("pane:terminal.4"))
    assert(windows[id].width == 802 and windows[id].height == 601 and s.popouts[id].origin == 17)
    assert(s.popouts[legacy].origin == 22 and s.popouts[legacy].leaf == 3)
    assert(find("pane:pane.results"))
    assert(not find("pane:terminal.5") and not find("pane:editor.404") and not find("pane:pane.nonexistent"))
    assert(not find("pane:terminal.4@builder"))
    advance(250)
    assert(config:find("pane:editor.12@builder", 1, true), "pending rows survive intervening writes")
    remote_status = "connected"
    advance(500)
    assert(find("pane:terminal.4@builder") and find("pane:editor.12@builder"))
    assert(host == "local" and not find("pane:terminal.5@builder") and not find("pane:editor.9@builder"))
    advance(5000)
    assert(#timers == 0 and config:find("pane:pane.results@offline", 1, true))
    offline_status = "connected"
    commands["pane.restore_popouts"].run()
    assert(find("pane:pane.results@offline") and reads == 1, "manual retry after startup timeout")
    assert(pop.dock_back(id) and not s.popouts[id])
    win.close(legacy)
    pop.on_windows(s)
    advance(500)
    assert(not config:find('role = "pane:editor.9"', 1, true))
    assert(not config:find('role = "pane:terminal.4"', 1, true))
    assert(win.describe(workspace).role == "workspace")
    commands["pane.close_all_popouts"].run()
    advance(500)
    assert(#saved() == 0 and #win.list() == 1 and windows[workspace])

    -- Immediate fallback and config opt-out both use the normal commands.
    local after_fn, getenv = side2.ui.after, os.getenv
    side2.ui.after = nil
    id = assert(pop.pop_out(s))
    assert(#saved() == 1 and #timers == 0)
    os.getenv = function(k) if k == "SIDE2_NO_USER_CONFIG" then return "1" end; return getenv(k) end
    local before, reads_before = writes, reads
    pop.restore_saved({})
    pop.close_all_popouts(s)
    assert(writes == before and reads == reads_before)
    side2.ui.after, os.getenv = after_fn, getenv
end

local function shaders()
    local s, pushes, pops, frames = {}, {}, 0, 0
    local d = {push_shader = function(path, u) pushes[#pushes + 1] = {path = path, u = u} end,
        pop_shader = function() pops = pops + 1 end}
    side2.ui.request_animation_frame = function() frames = frames + 1 end
    local function paint(owner, key, focused)
        local pushed = fx.push_pane_shader(s, d, owner, key, focused, 0x4080ffff)
        fx.pop_pane_shader(d, pushed)
        assert(#pushes == pops, "balanced scopes")
        return pushed and pushes[#pushes]
    end
    fx.register(s)
    local a, b = "terminal.4", "editor.9"
    assert(table.concat(fx.presets, ",") == "none,focus_pulse,vignette,crt,phosphor")
    fx.on_focus_change(s, a)
    assert(not paint("local", a, true) and frames == 0)
    local cycle = commands["pane.cycle_shader"]
    assert(cycle.chords[1] == "Space f g")
    for _, name in ipairs({"vignette", "crt", "phosphor", "none"}) do
        assert(cycle.run() and s.pane_shader_notice)
        local effect = paint("local", a, true)
        assert((effect and effect.path:match("/([%w_]+)%.frag$") or "none") == name)
        assert(not paint("local", b, false) and not paint("builder", a, false))
    end
    advance(1500)
    assert(not s.pane_shader_notice and frames == 0)
    commands["view.toggle_focus_pulse"].run()
    fx.on_focus_change(s, b)
    local pulse = paint("local", b, true)
    assert(pulse.path:find("focus_glow", 1, true) and pulse.u[1] == 1)
    assert(pulse.u[2] == 64 / 255 and pulse.u[3] == 128 / 255 and pulse.u[4] == 1)
    assert(not paint("local", b, false) and not paint("builder", b, true))
    advance(125)
    fx.on_focus_change(s, b)
    assert(paint("local", b, true).u[1] == 0.25 and frames == 2)
    advance(125)
    assert(not paint("local", b, true) and frames == 2 and not s.shader_pulse_start)
    side2._settings = {pane_shader_fx = "vignette", pane_vignette_strength = 0.3}
    assert(paint("local", b, false).u[1] == 0.3 and not paint("local", a, true))
    assert(frames == 2, "static shaders do not schedule frames")
    local full = {push_shader = function() error("maximum 32 shader scopes per window") end,
        pop_shader = function() error("unbalanced pop") end}
    local pushed = fx.push_pane_shader(s, full, "local", b, false)
    assert(not pushed)
    fx.pop_pane_shader(full, pushed)

    local function signature(file)
        local f = assert(io.open(root .. "/shaders/effects/" .. file .. ".frag"))
        local src = f:read("*a"); f:close()
        return assert(src:match("^(.-)void main%s*%(")):gsub("%s+", "")
    end
    local expected = signature("crt")
    assert(signature("focus_glow") == expected and signature("vignette") == expected)
end

persistence()
shaders()
print("popout persistence, host validation, shader isolation and 250ms focus decay verified")
