-- Desktop gate against a private daemon. The two shell hooks below also let
-- this test run on the feature branch before the shared init.lua is wired.
local root = assert(os.getenv("SIDE2_ROOT"))
local app = dofile(root .. "/lua/ui/init.lua")
local draw = app.draw
local standalone = os.getenv("SIDE2_PANE_WINDOWS_TEST_HOOKS") == "1"
local ui, api, spaces = side2.ui, side2.state, side2.spaces
local W = ui.load("pane_windows.lua")
local S = ui.load("panes/pane_switcher.lua")
local Tpl = ui.load("templates.lua")
local nav = ui.load("navigation.lua")

local function active()
    local _, _, tab = nav.active()
    return tab
end

local function tab_by_id(id)
    for _, t in ipairs(spaces.state().tabs) do
        if t.id == id then return t end
    end
end

local function entity(key)
    local _, map = W.catalog()
    return assert(map[key], key)
end

local function key(k, mods)
    local e = mods or {}
    e.kind, e.key = "key", k
    return e
end

local function search(modal, text)
    assert(S.on_event(modal, {kind = "text", key = text}))
    assert(#modal.rows > 0, "no matches for " .. text)
end

local function select_row(modal, id)
    for i, row in ipairs(modal.rows) do
        if row.key == id then modal.choice = i; return end
    end
    error("missing row " .. id)
end

local function new_tab(sp, title, nodes)
    return spaces.tab_create(sp, {title = title, nodes = nodes, pinned = true,
        labels = {project = "retained"}, meta = '{"test":true}'})
end

app.draw = function(s, w, h, id)
    draw(s, w, h, id)
    if standalone then
        if not side2.commands.get("pane.switcher") then S.register() end
        ui.mount("pane_switcher", {x = 0, y = 0, w = w, h = h})
    end
    local modal = assert(ui.state("pane_switcher"), "mount pane_switcher in the root overlay")
    assert(side2.commands.get("pane.switcher"), "register pane window commands in the root")
    local f = (s.w_frame or 0) + 1
    local g = s.window_gate or {}
    s.window_gate = g

    if f == 1 then
        g.a = spaces.create("Forge", root, {}, "")
        g.b = spaces.create("Lab", root .. "/tests", {}, "")
        g.buf = api.buffer(root .. "/lua/ui/templates.lua")
        g.loose = api.buffer(root .. "/tests/pane_windows.lua")
        side2.editor.replace(0, 0, "-- private gate\n", 0)
        g.side = api.terminal_create("", {})
        g.shell = api.terminal_create("", {})
        g.at = new_tab(g.a, "Main editor", {{kind = "editor", buffer_id = g.buf}})
        g.bt = new_tab(g.b, "Build agent", {{kind = "terminal", session_id = g.shell,
            keep = {enabled = true, harness = "codex", template = "codex", argv = {"codex"}}}})
        spaces.tab_select(g.a, g.at)
        W.focus_leaf(active(), 1)
        g.editor, g.agent = "editor." .. g.buf, "terminal." .. g.shell
        local e = entity(g.editor)
        assert(e.home_space_id == g.a and e.home_tab_id == g.at and e.active_view_count == 1)
        assert(e.path == root .. "/lua/ui/templates.lua" and e.basename == "templates.lua" and not e.dirty)
        local orphan = entity("editor." .. g.loose)
        assert(orphan.home_space_id == g.b and orphan.active_view_count == 0 and orphan.dirty)
        assert(api.info().buffer == g.buf and api.focus() == "editor", "catalog preserves focus")
        assert(entity("terminal." .. g.side).active_view_count == 0)
        local agent = entity(g.agent)
        assert(agent.harness == "codex" and agent.is_agent and agent.alive and agent.tab_title == "Build agent")
        assert(agent.home_space_name == "Lab" and agent.home_tab_id == g.bt)
        for _, name in ipairs({"explorer", "results", "inbox", "task_review", "timeline"}) do
            assert(entity("pane." .. name).active_view_count == 0)
        end
        for _, seq in ipairs({
            {key("B", {alt = true})}, {key("Space", {alt = true}), key("B"), key("B")},
            {key("X", {ctrl = true}), key("B", {ctrl = true})},
        }) do
            for _, ev in ipairs(seq) do assert(side2.keys.dispatch(ev, s)) end
            assert(modal.open and modal.mode == "switch")
            S.on_event(modal, key("Escape"))
        end
        assert(side2.keys.dispatch_space_chord(key("F"), s))
        assert(side2.keys.dispatch(key("B"), s) and modal.open)
        search(modal, "bldagt") -- non-contiguous match in another Space
        assert(modal.rows[modal.choice].entity.session_id == g.shell)
        S.draw(modal, side2.draw, {x = 0, y = 0, w = w, h = h})
        S.on_event(modal, key("Return"))
        assert(not modal.open and active().id == g.at and active().nodes[1].session_id == g.shell)
        assert(api.info().session == g.shell and api.focus() == "terminal")
        assert(tab_by_id(g.bt).nodes[1].session_id == g.shell and entity(g.agent).active_view_count == 2)
        assert(not side2.keys.should_intercept_prefix(key("X", {ctrl = true})), "terminal keeps Ctrl+X")
        assert(side2.keys.dispatch(key("Backspace", {alt = true}), s))
        assert(active().nodes[1].buffer_id == g.buf and not W.window_back())
    elseif f == 2 then
        -- Each slot has independent LIFO history, including through appends
        -- and compaction when closing the sibling of a nested split.
        assert(W.show(entity(g.agent), "pull"))
        assert(W.show(entity("pane.inbox"), "pull"))
        assert(S.open(modal, "switch"))
        select_row(modal, "pane.results")
        S.on_event(modal, key("Return", {shift = true}))
        local t = active()
        assert(#t.nodes == 3 and t.nodes[2].pane_name == "inbox" and t.nodes[3].pane_name == "results")
        assert(not W.window_back(), "new split has its own history")
        assert(W.show(entity("pane.timeline"), "pull"))
        assert(W.show(entity("pane.explorer"), "split"))
        t = active()
        assert(Tpl.close_leaf(t, 5))
        t = active()
        assert(t.active_leaf == 3 and t.nodes[3].pane_name == "timeline")
        assert(W.window_back() and active().nodes[3].pane_name == "results")
        assert(Tpl.close_leaf(active(), 3))
        assert(active().nodes[1].pane_name == "inbox")
        assert(W.window_back() and active().nodes[1].session_id == g.shell)
        assert(W.window_back() and active().nodes[1].buffer_id == g.buf)
        assert(not W.window_back())
        t = active()
        assert(t.pinned and t.title == "Main editor" and t.labels.project == "retained" and t.meta == '{"test":true}')
        assert(not Tpl.close_leaf(t, 99) and tab_by_id(g.at))
    elseif f == 3 then
        assert(W.show(entity(g.agent), "pull"))
        local captured = {}
        local d = {measure_text = side2.draw.measure_text, rect = function() end,
            text = function(_, _, label) captured[#captured + 1] = label end}
        local rect = {x = 0, y = 0, w = 400, h = 90}
        local ws = spaces.state()
        W.draw_portal_badge(d, rect, active().nodes[1], g.a, ws)
        assert(captured[1] == "Lab ↗ · 2 views")
        W.draw_portal_badge(d, rect, tab_by_id(g.bt).nodes[1], g.b, ws)
        assert(captured[2] == "2 views")
        assert(W.window_back())
        W.draw_portal_badge(d, rect, active().nodes[1], g.a, spaces.state())
        assert(#captured == 2, "single home view is unbadged")

        assert(S.open(modal, "push"))
        select_row(modal, g.b)
        S.on_event(modal, key("Return"))
        assert(not modal.open and active().id == g.at and entity(g.editor).active_view_count == 2)
        assert(W.show(entity(g.agent), "pull"))
        assert(S.open(modal, "push"))
        select_row(modal, g.b)
        S.on_event(modal, key("Return", {shift = true}))
        assert(not modal.open and active().space_id == g.b and active().nodes[1].session_id == g.shell)
        assert(tab_by_id(g.at).nodes[1].buffer_id == g.buf, "move pops source history")
        local moved = active()
        assert(W.promote_to_tab())
        local promoted = active()
        assert(promoted.id ~= moved.id and entity(g.agent).active_view_count == 3)
        assert(Tpl.close_leaf(promoted, 1))
        assert(entity(g.agent).alive and entity(g.agent).active_view_count == 2, "closing a tab preserves PTY")

        spaces.tab_select(g.a, g.at)
        W.focus_leaf(active(), 1)
        assert(S.open(modal, "switch"))
        select_row(modal, g.agent)
        S.on_event(modal, key("Return", {alt = true}))
        assert(not modal.open and active().id == g.bt and active().nodes[1].session_id == g.shell)
        assert(tab_by_id(g.at).nodes[1].buffer_id == g.buf)
    elseif f == 4 then
        -- Move a sole slot; the stored Home Space survives the Lua state being
        -- discarded and has a usable jump even after its original tab is gone.
        local t = new_tab(g.a, "Tools", {{kind = "custom", pane_name = "task_review"}})
        W.focus_leaf(active(), 1)
        assert(W.push(g.b, true))
        assert(not tab_by_id(t) and active().nodes[1].pane_name == "task_review")
        side2._pane_windows = nil
        local tool = entity("pane.task_review")
        assert(tool.home_space_id == g.a and not tool.home_tab_id and tool.active_view_count == 1)
        assert(W.show(tool, "home"))
        assert(active().space_id == g.a and active().nodes[1].pane_name == "task_review")
        for _, name in ipairs(Tpl.tool_names) do
            assert(W.show(entity("pane." .. name), "pull"))
            local ok = W.mount_tool(active(), 1, {x = 4, y = 4, w = w - 8, h = h - 8}, s)
            assert(ok and #ui.inspect_info().errors == 0, "rendered " .. name)
        end
        -- Confirming an old picker after another client changes the active
        -- tab must leave both the original and new tree untouched.
        assert(S.open(modal, "switch"))
        select_row(modal, g.editor)
        spaces.tab_select(g.b, g.bt)
        W.focus_leaf(active(), 1)
        S.on_event(modal, key("Return"))
        assert(modal.open and modal.notice and active().nodes[1].session_id == g.shell)
        S.on_event(modal, key("Escape"))
        assert(not W.push(g.b, true))
        local nodes = Tpl.copy_nodes({{kind = "pane", pane_name = "results", home_space_id = g.a}})
        assert(nodes[1].kind == "pane" and nodes[1].home_space_id == g.a)
    elseif f == 5 then
        -- Pull from a newer tab into an older tab in the same Space. The
        -- first enumerated view is now the mirror; Home still jumps to origin.
        local home = new_tab(g.a, "Original", {{kind = "editor", buffer_id = g.loose}})
        spaces.tab_select(g.a, g.at)
        W.focus_leaf(active(), 1)
        local loose = "editor." .. g.loose
        assert(W.show(entity(loose), "pull"))
        side2._pane_windows = nil
        assert(entity(loose).home_tab_id == home)
        assert(W.show(entity(loose), "home") and active().id == home)

        -- Reject a source detach after the destination exists. Move rolls
        -- back its mirror, leaves focus at the source and is safe to retry.
        assert(W.show(entity(g.agent), "pull"))
        local update, tab_count = spaces.tab_update, #spaces.state().tabs
        spaces.tab_update = function(tid, data)
            if tid == home then error("injected tab update rejection") end
            return update(tid, data)
        end
        local called, moved = pcall(W.push, g.b, true)
        spaces.tab_update = update
        assert(called and not moved and #spaces.state().tabs == tab_count)
        assert(active().id == home and active().nodes[1].session_id == g.shell)
        assert(W.push(g.b, true) and tab_by_id(home).nodes[1].buffer_id == g.loose)
        assert(#spaces.state().tabs == tab_count + 1)

        -- Duplicated IDs cannot identify which physical slot received a click.
        assert(W.show(entity(g.agent), "split"))
        local r = {x = 10, y = 20, w = 600, h = 200}
        assert(W.note_leaf_click({content_r = r}, {kind = "down", button = 1, x = 20, y = 40}) == 2)
        assert(W.source().leaf == 2)
        local shared, ws = active(), spaces.state()
        assert(W.drives_terminal_size(shared, 2, ws) and not W.drives_terminal_size(shared, 3, ws))
        assert(not W.drives_terminal_size(tab_by_id(g.bt), 1, ws))
        api.focus("editor")
        assert(not W.drives_terminal_size(shared, 2, ws))
        print("pane_windows catalog, chords, history, portal badges, mirror, move, promote and tool leaves verified")
    end
    s.w_frame = f
end

return app
