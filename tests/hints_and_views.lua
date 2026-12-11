-- Desktop gate. Use the normal pane mounts and commands when present, or
-- supply them here while the other sprint branches are being integrated.
local app = dofile(os.getenv("SIDE2_ROOT") .. "/lua/ui/init.lua")
local base_init, base_draw = app.init, app.draw
local ui, d = side2.ui, side2.draw
local hints = ui.load("panes/hints.lua")
local overview = ui.load("panes/overview.lua")
local agents = ui.load("panes/active_agents.lua")
local nav = ui.load("navigation.lua")
local windows = ui.load("pane_windows.lua")
local key = function(name) return {kind = "key", key = name} end
local text_input = function(str) return {kind = "text", key = str} end

local function temporarily(run)
    local restore = {}
    local function set(t, k, v)
        local old = t[k]
        restore[#restore + 1] = function() t[k] = old end
        t[k] = v
    end
    local ok, err = pcall(run, set)
    for i = #restore, 1, -1 do restore[i]() end
    assert(ok, err)
end

local function check_hints(s, st, r)
    local _, _, tab = nav.active()
    local leaves = nav.leaves(tab)
    assert(#leaves >= 2, "expected the default split")
    local rects = nav.leaf_rects(tab, s.content_r)
    local function open(mode)
        assert(side2.commands.run("hints." .. mode, s))
        assert(st.open and st.mode == mode)
    end
    local original_hits = s.hint_hits
    s.hint_hits = nil
    hints.clear()
    open("jump")
    assert(#st.targets == #leaves)
    for i, t in ipairs(st.targets) do
        assert(t.leaf_idx == leaves[i] and t.rect.x == rects[t.leaf_idx].x)
    end
    local jump = st.targets[2]
    assert(hints.on_event(st, key(jump.tag:upper())))
    assert(not st.open and not st.mode and select(3, nav.active()).active_leaf == jump.leaf_idx)
    assert(hints.on_event(st, text_input(jump.tag)), "companion text leaked after exact match")
    assert(not hints.on_event(st, text_input(jump.tag)))

    local kinds, chosen = {"space", "tab", "button"}, nil
    for _, count in ipairs({1, 17, 18, 33, 290}) do
        hints.clear()
        for i = 1, count do
            hints.add_target({kind = kinds[(i - 1) % 3 + 1], label = "Target " .. i,
                rect = {x = 20 + i, y = 20, w = 24, h = 20}, action = function() chosen = i end})
        end
        hints.open(st, "jump", {}) -- exercise chrome-only windows
        assert(#st.targets == count)
        local tags, singles, long = {}, 0, nil
        for _, target in ipairs(st.targets) do
            assert(target.tag:match("^[asdfjklghqweruiop]+$") and not tags[target.tag])
            tags[target.tag] = true
            if #target.tag == 1 then singles = singles + 1 else long = target.tag end
        end
        for tag in pairs(tags) do
            for i = 1, #tag - 1 do assert(not tags[tag:sub(1, i)], "prefix collision") end
        end
        assert(singles == math.max(0, math.min(count, 17) - math.max(0, math.ceil((count - 17) / 16))))
        if count == 17 then assert(st.targets[17].tag == "p") end
        if count == 18 then
            assert(long == "ps")
            hints.on_event(st, key("P"))
            hints.on_event(st, text_input("p"))
            assert(st.open and st.prefix == "p")
            hints.draw(st, d, r)
            hints.on_event(st, key("Backspace"))
            assert(st.open and st.prefix == "")
            hints.on_event(st, text_input("p"))
            hints.on_event(st, text_input("s"))
            assert(not st.open and chosen == 18)
        else
            hints.on_event(st, key("Escape"))
            assert(not st.open and not st.mode)
        end
    end

    -- Pane-only actions must ignore registered chrome and must never replace
    -- an unavailable destructive operation with an action on another leaf.
    temporarily(function(set)
        for _, mode in ipairs({"swap", "chomp", "kill"}) do
            local owner = mode == "kill" and windows or nav
            local method = ({swap = "swap_leaves", chomp = "chomp_leaf", kill = "kill_leaf"})[mode]
            local called
            set(owner, method, function(actual, a, b)
                assert(actual.id == tab.id)
                called = {a, b}
            end)
            hints.open(st, mode, s)
            assert(#st.targets == #leaves - (mode == "kill" and 0 or 1))
            local t, source = st.targets[1], st.source
            assert(t.kind == "pane")
            hints.on_event(st, key(t.tag))
            assert(not st.open and called)
            if mode == "kill" then assert(called[1] == t.leaf_idx)
            else assert(called[1] == source and called[2] == t.leaf_idx) end
            set(owner, method, nil)
            hints.open(st, mode, s)
            if mode == "kill" then
                local victim = st.targets[1]
                local closed
                set(ui.load("templates.lua"), "close_leaf", function(actual, idx)
                    assert(actual.id == tab.id)
                    closed = idx
                end)
                assert(st.notice:find("keep session", 1, true))
                hints.on_event(st, key(victim.tag))
                assert(not st.open and closed == victim.leaf_idx)
            else
                hints.on_event(st, key(st.targets[1].tag))
                assert(st.open and st.notice and st.prefix == "")
                hints.on_event(st, key("Escape"))
            end
        end
    end)
    hints.clear()
    hints.open(st, "jump", {zoomed = true, content_r = s.content_r})
    assert(#st.targets == 1 and st.targets[1].rect == s.content_r)
    hints.on_event(st, key("Escape"))
    local _, sp = nav.active()
    local extra_tab = {key = "tabbar/tab_" .. tab.id, x = 10, y = 0, w = 100, h = 20}
    local extra_space = {key = "sidebar/space_local_" .. sp.id, x = 0, y = 30, w = 100, h = 25}
    local chrome = {hint_hits = {extra_tab, extra_space,
        {key = "tabbar/tab_2", x = 50, y = 0, w = -20, h = 20},
        {key = "tabbar/tab_x_1", x = 60, y = 0, w = 20, h = 20}}}
    hints.open(st, "jump", chrome)
    assert(#st.targets == 2 and st.targets[1].kind == "tab" and st.targets[2].kind == "space")
    hints.on_event(st, text_input(st.targets[1].tag))
    assert(not st.open and select(3, nav.active()).id == tab.id)
    hints.open(st, "jump", chrome)
    hints.on_event(st, text_input(st.targets[2].tag))
    assert(not st.open and select(2, nav.active()).id == sp.id)
    s.hint_hits, st.root = original_hits, s
end

local function check_chords(s, st, drawer)
    local keys = side2.keys
    for _, binding in ipairs({
        {"jump", {";"}}, {"swap", {"S", ";"}}, {"chomp", {"C", ";"}},
        {"kill", {"K", ";"}}, {"active_agents", {"A", "W"}},
    }) do
        assert(keys.dispatch({kind = "key", key = "Space", alt = true}, s))
        for _, k in ipairs(binding[2]) do assert(keys.dispatch(key(k), s)) end
        if binding[1] == "active_agents" then
            assert(drawer.open)
            agents.on_event(drawer, key("Escape"))
        else
            assert(st.open and st.mode == binding[1])
            hints.on_event(st, key("Escape"))
        end
    end
    for _, suffix in ipairs({";", "W"}) do
        assert(keys.dispatch_space_chord(key("F"), s) and keys.dispatch(key(suffix), s))
        if suffix == ";" then
            assert(st.open and st.mode == "jump")
            hints.on_event(st, key("Escape"))
        else
            assert(drawer.open)
            agents.on_event(drawer, key("Escape"))
        end
    end
end

local function check_grid()
    for _, viewport in ipairs({{1200, 480}, {440, 980}, {150, 90}}) do
        for _, n in ipairs({1, 2, 7, 160}) do
            local width, height = unpack(viewport)
            local cols, w, h, content = overview.grid_layout(width, height, n)
            assert(cols >= 1 and cols <= n and cols * w <= width)
            assert(w / h > 1.15 and w / h < 1.35)
            assert(content >= math.ceil(n / cols) * h)
            if n == 160 then assert(content > height, "crowded grid scrolls") end
        end
    end
end

local function fixture(id, states)
    local sp = {id = 1, name = "Lab", active_tab_id = 1}
    local ws = {spaces = {sp}, tabs = {}, active_space_id = sp.id}
    for i = 1, #states do
        ws.tabs[i] = {id = i, title = "Job " .. i, space_id = sp.id, active_leaf = 1,
            nodes = {{kind = "terminal", session_id = i}}}
    end
    return {id = id, label = id, workspace = ws, statuses = states, status = "connected"}
end

local function check_views(r)
    temporarily(function(set)
        local local_host = fixture("local", {{alive = true, agent_state = "working", agent_harness = "codex"}})
        local remote = fixture("builder", {
            {alive = true, agent_state = "working", agent_harness = "claude", agent_detail = "Compiling"},
            {alive = true, agent_state = "idle", agent_harness = "agy"},
            {alive = false, agent_state = "exited", attention = true},
            {alive = true, unread = true},
            {alive = true, agent_state = "blocked"},
        })
        -- Put Job 1 in a split at index 3. Both hosts use terminal ID 1.
        local tab = remote.workspace.tabs[1]
        tab.nodes = {{is_split = true, first = 2, second = 3, vertical = true},
            {kind = "editor", buffer_id = 1}, tab.nodes[1]}
        tab.active_leaf = 2
        remote.workspace.tabs[6] = {id = 6, title = "Mirror", space_id = 1, active_leaf = 1,
            nodes = {{kind = "terminal", session_id = 1}}}
        remote.statuses[12] = {alive = true, agent_state = "working", agent_harness = "codex"}
        local active, calls, hits, click = local_host, {}, {}, nil
        local function record(name) calls[#calls + 1] = active.id .. "/" .. name end
        set(side2.hosts, "all_spaces", function()
            local_host.active, remote.active = active == local_host, active == remote
            return {local_host, remote, {id = "down", workspace = remote.workspace, status = "disconnected"}}
        end)
        local function attention()
            return {{kind = "attention", host_id = "builder", session_id = 1, detail = "Check logs"},
                {kind = "prompt", host_id = "builder"}}
        end
        set(side2.hosts, "attention", nil)
        set(side2.hosts, "attention_items", attention)
        set(side2.hosts, "select", function(id)
            if id ~= "builder" then return false end
            active = remote
            record("host")
            return true
        end)
        set(side2.state, "info", function() return {host = active.id} end)
        set(side2.spaces, "state", function() return active.workspace end)
        set(side2.spaces, "select", function(sp) record("space" .. sp) end)
        set(side2.spaces, "tab_select", function(sp, t) record("tab" .. t) end)
        set(side2.spaces, "tab_update", function(t, spec) record("leaf" .. spec.active_leaf) end)
        set(side2.state, "terminal", function(id) record("term" .. id) end)
        set(side2.spaces, "clear_flags", function(id) record("clear" .. id) end)
        set(side2.state, "focus", function(focus) record(focus) end)
        set(side2.terminal, "visible_lines", function(id)
            assert(active == local_host and id == 1, "read screen from incorrect host")
            record("screen")
            return {{text = "local preview"}}
        end)
        local actual_hit = ui.hit
        set(ui, "hit", function(id, ...)
            local hit = actual_hit(id, ...)
            hits[id] = true
            if click == id then hit.clicked = true end
            return hit
        end)
        local function hits_with(prefix)
            local count = 0
            for id in pairs(hits) do if id:sub(1, #prefix) == prefix then count = count + 1 end end
            return count
        end

        local cards = overview.collect_cards()
        assert(#cards == 7 and cards[2].host_label == "builder" and cards[2].leaf_idx == 3)
        local ov = {}
        overview.init(ov)
        overview.toggle(ov)
        overview.on_event(ov, key("2"))
        overview.draw(ov, d, r)
        assert(hits_with("ov_card_") == 3 and #calls == 1)
        hits, click = {}, "ov_filter_3"
        overview.draw(ov, d, r)
        assert(ov.filter == 3 and hits_with("ov_card_") == 3)
        hits, click = {}, nil
        overview.on_event(ov, key("1"))
        overview.draw(ov, d, {x = 0, y = 0, w = 280, h = 260})
        overview.on_event(ov, {kind = "wheel", x = ov.grid_rect.x, y = ov.grid_rect.y, delta = -20})
        assert(ov.scroll > 0 and hits_with("ov_card_") < #cards)

        local st = {}
        agents.init(st)
        agents.toggle(st)
        agents.draw(st, d, r)
        assert(#st.rows == 5 and st.rows[1].priority == 1 and st.rows[3].priority == 1
            and st.rows[4].status == "Working", "ordered, deduplicated, live terminals")
        agents.on_event(st, key("J"))
        agents.on_event(st, text_input("j"))
        assert(st.choice == 2 and st.input.text == "")
        agents.on_event(st, key("K"))
        assert(st.choice == 1)
        agents.on_event(st, key("Tab"))
        assert(#st.rows == 6 and st.rows[6].status == "Idle")
        agents.on_event(st, key("/"))
        agents.on_event(st, text_input("/"))
        agents.on_event(st, text_input("bldrjb1"))
        assert(#st.rows == 1 and st.rows[1].harness == "claude" and st.rows[1].detail == "Compiling")
        assert(st.rows[1].status == "Attention" and st.rows[1].card.tab.id == 1)
        calls = {}
        agents.on_event(st, key("Return"))
        assert(not st.open and table.concat(calls, " ") ==
            "builder/host builder/space1 builder/tab1 builder/leaf3 builder/term1 builder/clear1 builder/terminal")

        active, calls = local_host, {}
        ov.scroll, ov.filter, click = 0, 2, "ov_card_" .. cards[2].key
        overview.draw(ov, d, r)
        assert(not ov.open and active == remote and calls[#calls - 1] == "builder/clear1")
        active, calls = local_host, {}
        set(side2.hosts, "select", function() return false end)
        assert(not overview.jump(cards[2]) and #calls == 0, "disconnected host cannot select a local ID")

        -- Live updates, drawer click, both attention API spellings, fallback
        -- to local summaries (including mutable flags), and an empty filter.
        set(side2.hosts, "attention", attention)
        set(side2.hosts, "attention_items", nil)
        agents.toggle(st)
        click = nil
        agents.draw(st, d, r)
        local_host.statuses[1].agent_state = "idle"
        agents.on_event(st, key("Tab"))
        agents.draw(st, d, r)
        assert(#st.rows == 4)
        set(side2.hosts, "all_spaces", function() return {} end)
        set(side2.state, "summaries", function() return {{id = 1, alive = true, unread = true}} end)
        set(side2.spaces, "status", function() return {agent_state = "working"} end)
        agents.draw(st, d, r)
        assert(#st.rows == 1 and st.rows[1].card.host_id == "local" and st.rows[1].status == "Attention")
        click = "agent_" .. st.rows[1].card.key
        agents.draw(st, d, r)
        assert(not st.open and calls[#calls - 1] == "local/clear1")
        click = nil
        agents.toggle(st)
        agents.on_event(st, text_input("missing"))
        agents.draw(st, d, r)
        agents.on_event(st, key("Return"))
        assert(st.open and #st.rows == 0)
        agents.on_event(st, key("Escape"))
        assert(not st.open)
    end)
end

app.init = function(s)
    base_init(s)
    if not side2.commands.get("hints.jump") then hints.register(s) end
    if not side2.commands.get("view.active_agents_toggle") then agents.register(s) end
    s.gate_frame = 0
end

app.draw = function(s, w, h, id)
    base_draw(s, w, h, id)
    s.gate_frame = s.gate_frame + 1
    local r = {x = 0, y = 0, w = w, h = h}
    local st = ui.state("hints") or ui.mount("hints", r, nil, s)
    local drawer = ui.state("active_agents") or ui.mount("active_agents", r)
    if s.gate_frame == 1 then
        check_grid()
        check_hints(s, st, r)
        check_chords(s, st, drawer)
        assert(side2.keys.dispatch({kind = "key", key = "G", alt = true}, s) and st.open)
        hints.on_event(st, key("Escape"))
        assert(side2.keys.dispatch({kind = "key", key = "W", alt = true}, s) and drawer.open)
        agents.on_event(drawer, key("Escape"))
    elseif s.gate_frame == 2 then
        check_views({x = 0, y = 0, w = 1100, h = 820})
        overview.toggle(ui.state("overview"))
    elseif s.gate_frame == 3 then
        -- Exercise normal runtime hit-testing, independent of the fixture IDs.
        local ov = ui.state("overview")
        assert(ov.open and ov.grid_rect and ov.content_h > 0)
        local _, lh = d.measure_text("M")
        local x, y = 16 + d.measure_text("1  All") + 18 + 12, lh + 28
        ui.after(1, function()
            for _, kind in ipairs({"move", "down", "up"}) do
                app.on_event(s, {kind = kind, window = id, x = x, y = y, button = 1, clicks = 1})
            end
            s.gate_clicked = true
        end)
    elseif s.gate_clicked and not s.gate_done then
        assert(ui.state("overview").filter == 2, "real click selected Working filter")
        local card = assert(overview.collect_cards()[1], "private daemon terminal card")
        assert(overview.jump(card))
        assert(side2.state.info().session == card.session_id and select(3, nav.active()).active_leaf == card.leaf_idx)
        assert(#ui.inspect_info().errors == 0, "pane runtime error")
        s.gate_done = true
        print("hints, near-square overview, cross-host agent filtering and jumps verified")
    end
end
return app
