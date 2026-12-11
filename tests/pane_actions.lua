-- Run with desktop_gate.py pane_actions. Before shell integration only, set
-- SIDE2_PANE_ACTIONS_TEST_HOOKS=1 to install the registration/render hooks.
local root = assert(os.getenv("SIDE2_ROOT"))
local app = dofile(root .. "/lua/ui/init.lua")
local original_init, original_draw = app.init, app.draw
local hooks = os.getenv("SIDE2_PANE_ACTIONS_TEST_HOOKS") == "1"
local ui, d, api, spaces = side2.ui, side2.draw, side2.state, side2.spaces
local nav, W = ui.load("navigation.lua"), ui.load("pane_windows.lua")
local zoom, pop = ui.load("pane_zoom.lua"), ui.load("pane_popout.lua")
local Tpl = ui.load("templates.lua")
local g = {}

local function active() local _, _, tab = nav.active(); return tab end
local function entity(key) local _, map = W.catalog(); return assert(map[key], key) end
local function key(name, mods)
    local ev = mods or {}
    ev.kind, ev.key = "key", name
    return ev
end
local function shell(sid) return {kind = "terminal", session_id = sid} end
local function editor(bid) return {kind = "editor", buffer_id = bid} end
local function split(a, b, vertical)
    return {is_split = true, first = a, second = b, ratio = 0.5, vertical = vertical}
end
local function create(nodes)
    return spaces.tab_create(g.space, {title = "Layout", nodes = nodes, pinned = true,
        labels = {fixture = "kept"}, meta = '{"layout":true}'})
end
local function find_leaf(tab, key)
    for _, i in ipairs(nav.leaves(tab)) do if Tpl.entity_key(tab.nodes[i]) == key then return i end end
end
local function summary_map()
    local sums = {}
    for _, t in ipairs(api.summaries()) do sums[t.id] = t end
    return sums
end

-- Use the native editor/PTY and the regular tool module loader in the callback.
local function render(s, tab, idx, r)
    local node = tab.nodes[idx]
    if W.mount_tool(tab, idx, r, s) then return end
    if node.kind == "editor" then d.editor(node.buffer_id, r.x, r.y, r.w, r.h)
    else d.terminal(node.session_id, r.x, r.y, r.w, r.h, false) end
end

local function scrim(tab, idx, focused, auto)
    local color
    nav.draw_dim_scrim({rect = function(x, y, w, h, c)
        assert(x == 3 and y == 4 and w == 5 and h == 6)
        color = c
    end}, {x = 3, y = 4, w = 5, h = 6}, tab, idx, focused, auto)
    return color and color % 256
end

app.init = function(s)
    original_init(s)
    if hooks then nav.register_actions(s) end
    g.main = side2.window.list()[1]
end

local function layout_checks(s)
    for _, action in ipairs({"zoom_toggle", "toggle_dim", "close", "kill", "pop_out", "dock_back",
        "unchomp", "chomp_up", "chomp_down", "chomp_left", "chomp_right",
        "swap_up", "swap_down", "swap_left", "swap_right"}) do
        assert(side2.commands.get("pane." .. action), action)
    end
    assert(side2.commands.get("editor.save").chords[1] == "Space f s")
    g.space = spaces.create("Pane actions", root, {}, "")
    g.a = api.buffer(root .. "/tests/pane_actions.lua")
    g.b = api.buffer(root .. "/lua/ui/pane_zoom.lua")
    g.term = api.terminal_create("", {})
    g.ea, g.eb, g.pty = "editor." .. g.a, "editor." .. g.b, "terminal." .. g.term
    -- Left and right columns have aligned rows, but different parents.
    g.tab = create({split(2, 5, true), split(3, 4, false), editor(g.a), editor(g.b),
        split(6, 7, false), shell(g.term), {kind = "custom", pane_name = "explorer"}})
    local tab = active()
    assert(nav.focus_leaf(tab, 6) and nav.toggle_dim())
    assert(scrim(tab, 6, true, false) and not scrim(tab, 3, true, true))
    assert(scrim(tab, 3, false, true) < scrim(tab, 6, false, true))
    assert(nav.focus_leaf(tab, 3))
    local box = {x = 0, y = 0, w = 800, h = 600}
    s.content_r = box
    assert(side2.keys.dispatch(key("Right", {alt = true, shift = true}), s))
    assert(active().active_leaf == 6 and active().nodes[6].buffer_id == g.a)
    assert(scrim(active(), 3, false, false) and not scrim(active(), 6, true, false))
    assert(nav.swap_leaves(active(), 6, 3))
    assert(side2.keys.dispatch(key("Space", {alt = true}), s))
    assert(side2.keys.dispatch(key("C"), s) and side2.keys.dispatch(key("L"), s))
    tab = active()
    local pane = nav.leaf_rects(tab, box)[tab.active_leaf]
    assert(tab.nodes[tab.active_leaf].buffer_id == g.a and pane.x == 0 and pane.w == box.w)
    assert(pane.y == 0 and math.abs(pane.h - 298) <= 1 and #nav.leaves(tab) == 3)
    local t = entity(g.pty)
    assert(t.active_view_count == 0 and t.alive and t.home_space_id == g.space)
    assert(nav.chomp_leaf(tab, find_leaf(tab, g.eb))) -- generalized target at a T-junction
    assert(#nav.leaves(active()) == 2 and nav.unchomp() and nav.unchomp())
    tab = active()
    assert(tab.nodes[1].first == 2 and tab.nodes[1].second == 5 and tab.active_leaf == 3)
    assert(tab.pinned and tab.meta == '{"layout":true}' and tab.labels.fixture == "kept")
    assert(scrim(tab, 6, false, false) and not nav.unchomp())
    assert(not nav.chomp_leaf(tab, 3, 3) and not nav.swap_leaves(tab, 1, 3))
    -- A later edit cannot be silently overwritten by an old undo snapshot.
    assert(nav.chomp_leaf(tab, 3, 4))
    tab = active()
    assert(nav.swap_leaves(tab, tab.active_leaf, find_leaf(tab, g.pty)))
    assert(not nav.unchomp())
end

local function hover_zoom_checks(s)
    g.twins = create({split(2, 3, true), editor(g.a), editor(g.a)})
    local tab = active()
    assert(nav.focus_leaf(tab, 2))
    side2._settings = side2._settings or {}
    side2._settings.focus_follows_mouse = false
    s.content_r = {x = 20, y = 30, w = 400, h = 240}
    local move = {kind = "move", window = g.main, x = 370, y = 100, button = 0}
    assert(not nav.focus_follows_mouse_move(s, move))
    side2._settings.focus_follows_mouse = true
    move.button = 1
    assert(not nav.focus_follows_mouse_move(s, move))
    move.button = 0
    local picker = ui.state("picker")
    picker.mode = "files"
    assert(not nav.focus_follows_mouse_move(s, move))
    picker.mode = nil
    s.drag_split = {}
    assert(not nav.focus_follows_mouse_move(s, move))
    s.drag_split = nil
    assert(nav.focus_follows_mouse_move(s, move) and active().active_leaf == 3)
    local rev = spaces.state().rev
    assert(not nav.focus_follows_mouse_move(s, move) and spaces.state().rev == rev)
    move.x = 0
    assert(not nav.focus_follows_mouse_move(s, move))
    assert(nav.toggle_dim() and scrim(active(), 3, true, false) and not scrim(active(), 2, false, false))

    local ws, sp, current = nav.active()
    assert(side2.keys.dispatch(key("Z", {ctrl = true, shift = true}), s) and s.zoomed)
    local drawn
    assert(zoom.draw_zoom_overlay(s, ws, sp, current, 3, s.content_r, function(t, i, r)
        assert(t == current and i == 3 and r.x == 42 and r.w == 356 and r.h > 0)
        render(s, t, i, r)
        drawn = true
    end) and drawn)
    assert(zoom.on_event(s, {kind = "down", x = 21, y = 31}) and not nav.focus_follows_mouse_move(s, move))
    local km = ui.state("keymap")
    km.mode = "INSERT"
    assert(not zoom.on_event(s, key("Escape")) and s.zoomed)
    km.mode, km.pending, km.op = "NORMAL", nil, nil
    picker.mode = "files"
    assert(not zoom.on_event(s, key("Escape")))
    assert(zoom.on_event(s, {kind = "space_chord", key = "F"}) and zoom.on_event(s, key("Z")))
    assert(not s.zoomed and zoom.on_event(s, {kind = "text", key = "z"}))
    picker.mode = nil
    assert(zoom.toggle(s) and zoom.on_event(s, key("Escape")) and not s.zoomed)
    spaces.tab_select(g.space, g.tab)
    tab = active()
    assert(nav.focus_leaf(tab, find_leaf(tab, g.pty)))
    assert(zoom.toggle(s))
    s.terminal_modal = true
    assert(not zoom.on_event(s, key("Escape")) and s.zoomed)
    s.terminal_modal = nil
    assert(zoom.on_event(s, key("Z", {ctrl = true, shift = true})) and not s.zoomed)
    for _, target in ipairs({g.pty, "pane.explorer"}) do
        ws, sp, current = nav.active()
        local i = assert(find_leaf(current, target))
        assert(nav.focus_leaf(current, i) and zoom.toggle(s))
        assert(zoom.draw_zoom_overlay(s, ws, sp, current, i, s.content_r, function(t, j, r)
            assert(Tpl.entity_key(t.nodes[j]) == target)
            render(s, t, j, r)
        end))
        assert(zoom.on_event(s, key("Escape")) and not s.zoomed)
    end
    -- Zoom state persists per (host, tab) across tab switches.
    ws, sp, current = nav.active()
    local pty_leaf = assert(find_leaf(current, g.pty))
    assert(nav.focus_leaf(current, pty_leaf) and zoom.toggle(s) and s.zoomed)
    spaces.tab_select(g.space, g.twins)
    ws, sp, current = nav.active()
    assert(not zoom.draw_zoom_overlay(s, ws, sp, current, current.active_leaf, s.content_r, function()
        error("unzoomed tab must not render zoom overlay")
    end) and not s.zoomed)
    spaces.tab_select(g.space, g.tab)
    ws, sp, current = nav.active()
    local restored
    assert(zoom.draw_zoom_overlay(s, ws, sp, current, current.active_leaf, s.content_r, function(t, j, r)
        assert(t.id == g.tab and Tpl.entity_key(t.nodes[j]) == g.pty)
        render(s, t, j, r)
        restored = true
    end) and restored and s.zoomed)
    assert(zoom.toggle(s) and not s.zoomed)
end

local function close_kill_checks(s)
    local live = api.terminal_create("", {})
    local id = create({split(2, 3, true), shell(live), editor(g.b)})
    assert(nav.focus_leaf(active(), 2))
    assert(side2.commands.run("pane.close", s))
    assert(active().id == id and active().nodes[1].buffer_id == g.b)
    local e = entity("terminal." .. live)
    assert(e.alive and e.active_view_count == 0)
    assert(W.show(e, "split"))
    local native_kill, calls = api.terminal_kill, 0
    g.killed = native_kill and live
    api.terminal_kill = function(sid)
        assert(sid == live)
        calls = calls + 1
        return false
    end
    assert(not W.close(true) and active().nodes[active().active_leaf].session_id == live)
    api.terminal_kill = function(sid)
        assert(sid == live)
        calls = calls + 1
        if native_kill then return native_kill(sid) end
        return true -- base binary: verify routing without terminating the test shell
    end
    assert(side2.keys.dispatch(key("K", {ctrl = true, shift = true}), s))
    assert(calls == 2 and #active().nodes == 1 and active().nodes[1].buffer_id == g.b)
    assert(W.close(true) and calls == 2 and entity(g.eb).buffer_id == g.b)
    create({{kind = "custom", pane_name = "results"}})
    assert(W.close(true) and calls == 2)
    api.terminal_kill = native_kill
    g.detached = api.buffer(root .. "/tests/multi_window.lua")
    create({editor(g.detached)})
    assert(nav.focus_leaf(active(), 1))
    g.source = active().id
    g.pop = assert(pop.pop_out(s))
    local desc = side2.window.describe(g.pop)
    assert(desc.role == "pane:editor." .. g.detached and desc.title == "multi_window.lua")
    assert(not pop.dock_back(g.main))
end

app.draw = function(s, w, h, id)
    local desc = side2.window.describe(id)
    if desc.role:match("^pane:") then
        if hooks then
            assert(pop.draw_popout_window(s, id, w, h, spaces.state(), summary_map(), function(tab, i, r)
                assert(tab.popout == id and tab.nodes[i].buffer_id == g.detached and r.y > 0 and r.w == w)
                render(s, tab, i, r)
            end))
        else
            original_draw(s, w, h, id)
        end
        assert(not ui.state("sidebar") and s.popouts[id].body and #ui.inspect_info().errors == 0)
        g.pop_drawn = true
        return
    end
    original_draw(s, w, h, id)
    local f = (g.frame or 0) + 1
    if f == 1 then
        layout_checks(s)
        hover_zoom_checks(s)
        close_kill_checks(s)
    elseif f == 2 then
        assert(W.close(false) and active().id ~= g.source)
        g.main_tab = create({editor(g.b)})
        nav.focus_leaf(active(), 1)
    elseif f == 3 then
        assert(g.pop_drawn and api.info().buffer == g.b, "passive popout never redirects typing")
        assert(not pop.on_event(s, {kind = "text", key = "a", window = g.pop}))
        assert(api.info().buffer == g.detached and active().id == g.main_tab)
        assert(not pop.on_event(s, {kind = "key", key = "Left", window = g.main}))
        assert(api.info().buffer == g.b)
        assert(pop.dock_back(g.pop) and active().nodes[1].buffer_id == g.detached)
    elseif f == 4 then
        pop.on_windows(s)
        if g.killed then
            local term = summary_map()[g.killed]
            assert(not term or not term.alive, "native kill must terminate the process")
        end
        assert(not s.popouts[g.pop] and #side2.window.list() == 1 and entity(g.ea))
        print("pane_actions directional layout, undo, dim, zoom, hover, close/kill and native popout/dock verified")
    end
    g.frame = f
end

return app
