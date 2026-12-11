local ui = side2.ui
local T = ui.load("toolkit.lua")
local windows = ui.load("pane_windows.lua")
local M = {}

local function filter(s)
    s.rows, s.choice = {}, 1
    for _, row in ipairs(s.all) do
        row.score = T.fuzzy_score(row.search, s.input.text)
        if row.score then s.rows[#s.rows + 1] = row end
    end
    table.sort(s.rows, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        if a.title ~= b.title then return a.title < b.title end
        return a.key < b.key
    end)
end

function M.open(s, mode)
    local source = windows.source()
    if not source then return false end
    local ws = side2.spaces.state()
    s.open, s.mode, s.source = true, mode, source
    s.input, s.all, s.notice = T.input_init(""), {}, nil
    if mode == "push" then
        for _, sp in ipairs(ws.spaces) do
            if sp.id ~= ws.active_space_id then
                s.all[#s.all + 1] = {space_id = sp.id, key = sp.id, title = sp.name,
                    detail = sp.cwd, badge = "Space", search = sp.name .. " " .. (sp.cwd or "")}
            end
        end
    else
        local ok, entities = pcall(windows.catalog, ws)
        if not ok then
            s.rows, s.choice, s.notice = {}, 1, tostring(entities)
            return true
        end
        for _, e in ipairs(entities) do
            local kind = e.kind == "pane" and "Tool" or e.kind == "editor" and "Editor"
                or e.is_agent and "Agent" or "Terminal"
            local badge = ("%s · %s · %d %s"):format(e.home_space_name, kind, e.active_view_count,
                e.active_view_count == 1 and "view" or "views")
            local detail = e.path or ""
            if e.kind == "terminal" then
                detail = ("#%d  %s  %s"):format(e.session_id, e.harness,
                    e.alive and (e.is_agent and e.agent_state or "running") or "exited")
            end
            local title = e.title .. (e.dirty and " ●" or "")
            s.all[#s.all + 1] = {entity = e, key = e.key, title = title, detail = detail, badge = badge,
                search = table.concat({title, detail, badge, e.key}, " ")}
        end
    end
    filter(s)
    return true
end

local function close(s)
    s.open, s.mode, s.rows, s.all, s.source = false, nil, {}, {}, nil
end

local function submit(s, shift, alt)
    local row = s.rows[s.choice]
    if not row then return end
    local called, ok, reason
    if s.mode == "push" then
        called, ok, reason = pcall(windows.push, row.space_id, shift, s.source)
    else
        called, ok, reason = pcall(windows.show, row.entity, alt and "home" or shift and "split" or "pull", s.source)
    end
    if called and ok then close(s)
    else s.notice = called and (reason or "Window is unavailable") or tostring(ok) end
end

function M.register()
    local function open(mode)
        local s = ui.state("pane_switcher")
        return s ~= nil and M.open(s, mode)
    end
    local commands = side2.commands
    commands.register("pane.switcher", {
        title = "Switch Pane Window…", category = "Panes", shortcut = "Alt+B",
        chords = {"Space f b", "Alt+Space b b", {"Ctrl+X Ctrl+B", when = "editor"}},
        run = function() return open("switch") end,
    })
    commands.register("pane.window_back", {
        title = "Previous Window in Focused Pane", category = "Panes", shortcut = "Alt+Backspace",
        run = function() windows.window_back(); return true end,
    })
    commands.register("pane.push_to_space", {
        title = "Push Focused Pane to Space…", category = "Panes", run = function() return open("push") end,
    })
    commands.register("pane.promote_to_tab", {
        title = "Promote Focused Pane to Tab", category = "Panes", run = windows.promote_to_tab,
    })
end

function M.on_event(s, ev)
    if not s.open then return false end
    if ev.kind == "down" and s.box and not T.inside(s.box, ev.x, ev.y) then
        close(s)
        return true
    end
    if ev.kind == "key" then
        local step
        if ev.key == "Down" or (ev.ctrl and ev.key == "N") then step = 1 end
        if ev.key == "Up" or (ev.ctrl and ev.key == "P") then step = -1 end
        if step then
            if #s.rows > 0 then s.choice = ((s.choice - 1 + step) % #s.rows) + 1 end
            return true
        end
    end
    T.input_event(s.input, ev, {
        on_change = function() s.notice = nil; filter(s) end,
        on_submit = function() submit(s, ev.shift, ev.alt) end,
        on_cancel = function() close(s) end,
    })
    return true
end

function M.draw(s, d, r)
    if not s.open then return end
    local th = T.theme
    local _, lh = d.measure_text("M")
    local row_h = lh * 2 + 8
    local margin = 12
    local width = math.max(1, math.min(740, r.w - 2 * margin))
    local header = lh * 3 + 36
    local visible = math.max(1, math.min(10, #s.rows, math.floor((r.h - header - margin * 2) / row_h)))
    local height = header + visible * row_h
    local x, y = r.x + math.floor((r.w - width) / 2), r.y + math.max(0, math.floor((r.h - height) / 4))
    s.box = {x = x, y = y, w = width, h = height}
    ui.hit("modal", r.x, r.y, r.w, r.h)
    d.rect(r.x, r.y, r.w, r.h, th.shadow)
    T.panel(s.box, th.panel_bg, th.panel_border, 8)
    local push = s.mode == "push"
    d.text(x + margin, y + 6, push and "Push focused pane to Space" or "Switch pane window", th.ink)
    T.input_draw("query", s.input, {x = x + margin, y = y + lh + 12, w = width - 2 * margin, h = lh + 12},
        {focused = true, placeholder = push and "Find a destination Space…" or "Find a buffer, terminal, agent or tool…"})
    local top = y + 2 * lh + 28
    local first = math.max(1, s.choice - visible + 1)
    if #s.rows == 0 then d.text(x + margin, top, push and "No matching destination Spaces" or "No matching entities", th.muted) end
    for i = first, math.min(first + visible - 1, #s.rows) do
        local row = s.rows[i]
        local yy = top + (i - first) * row_h
        local rr = {x = x + 6, y = yy, w = width - 12, h = row_h}
        local hit = ui.hit("row_" .. row.key, rr.x, rr.y, rr.w, rr.h)
        if hit.hovered or i == s.choice then
            d.rect(rr.x, yy, rr.w, row_h, i == s.choice and th.active_bg or th.hover_bg, 4)
        end
        local badge = T.truncate(row.badge, width * 0.60)
        local bw = d.measure_text(badge)
        d.text(x + width - margin - bw, yy + 2, badge, th.accent)
        d.text(x + margin, yy + 2, T.truncate(row.title, width - bw - 3 * margin), th.ink)
        d.text(x + margin, yy + lh + 4, T.truncate(row.detail or "", width - 2 * margin), th.muted)
        if hit.clicked then s.choice = i; submit(s); return end
    end
    local hint = push and "Enter mirror · Shift+Enter move · Esc cancel"
        or "Enter pull · Shift+Enter split · Alt+Enter go home · Esc cancel"
    d.text(x + margin, y + height - lh - 4, T.truncate(s.notice or hint, width - 2 * margin),
        s.notice and th.attention or th.muted)
end

return M
