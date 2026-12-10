-- Pass E gate: spatial pane focus, layout binds, tab binds, space toggle, agent jump
-- and "plain Ctrl+letter stays with the terminal", driven through real key dispatch.
local app = dofile(os.getenv("SIDE2_ROOT") .. "/lua/ui/init.lua")
local orig_init, orig_draw = app.init, app.draw

local function key(spec)
    -- spec like "Alt+Shift+H", "Ctrl+PageUp", "Ctrl+Alt+Left"
    local ev = {kind = "key", ctrl = false, shift = false, alt = false, super = false}
    for tok in spec:gmatch("[^+]+") do
        if tok == "Ctrl" then ev.ctrl = true
        elseif tok == "Shift" then ev.shift = true
        elseif tok == "Alt" then ev.alt = true
        else ev.key = tok end
    end
    if spec:sub(-1) == "+" then ev.key = "+" end
    return ev
end

local function press(s, spec)
    local ok = side2.keys.dispatch(key(spec), s)
    local ld = side2.keys.last_dispatch or {}
    return ok, ld.command
end

local function expect_cmd(s, spec, cmd)
    local ok, got = press(s, spec)
    assert(ok and got == cmd, ("%s -> %s (got %s, handled=%s)"):format(spec, cmd, tostring(got), tostring(ok)))
end

local function active_tab(nav)
    local _, sp, tab = nav.active()
    return sp, tab
end

app.init = function(s)
    orig_init(s)
    s._gate_frame = 0
end

app.draw = function(s, w, h, id)
    orig_draw(s, w, h, id)
    s._gate_frame = s._gate_frame + 1
    local f = s._gate_frame
    local nav = side2.ui.load("navigation.lua")
    local C = side2.commands

    if f == 1 then
        -- Every Pass E command is registered (palette + Settings Keybinds list).
        for _, cid in ipairs({
            "pane.focus_left", "pane.focus_down", "pane.focus_up", "pane.focus_right",
            "pane.focus_previous", "pane.cycle_next", "pane.cycle_prev",
            "pane.split_down", "pane.split_editor", "pane.resize_left", "pane.resize_down",
            "pane.resize_up", "pane.resize_right", "pane.equalize", "pane.swap_sibling",
            "tab.jump_1", "tab.jump_9", "tab.next", "tab.prev", "tab.move_left", "tab.move_right",
            "tab.new_shell", "tab.new_picker", "agent.next_attention", "space.toggle_last",
            "picker.grep", "picker.files",
        }) do
            assert(C.get(cid), "registered " .. cid)
            local found = false
            for _, c in ipairs(C.list(cid)) do if c.id == cid then found = true end end
            assert(found, "palette lists " .. cid)
        end
        assert(C.get("focus.editor").shortcut == "" and C.get("focus.terminal").shortcut == "",
            "Alt+H/L no longer bound to focus.editor/terminal")

        -- Default Dev Split: node1 vertical split, 2 editor | 3 terminal.
        local _, tab = active_tab(nav)
        assert(tab and #tab.nodes == 3 and tab.nodes[1].vertical, "dev split tab")
        assert(nav.focus_leaf(tab, 2) and side2.state.focus() == "editor", "focus editor leaf")
        expect_cmd(s, "Alt+L", "pane.focus_right")
        _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 3 and side2.state.focus() == "terminal", "Alt+L -> terminal leaf")
        expect_cmd(s, "Alt+H", "pane.focus_left")
        _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 2 and side2.state.focus() == "editor", "Alt+H -> editor leaf")
        expect_cmd(s, "Ctrl+Alt+Right", "pane.focus_right")
        _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 3, "Ctrl+Alt+Right -> terminal leaf")

        -- Plain Ctrl+A..Z is never claimed by a global binding while a terminal is focused.
        for c = string.byte("A"), string.byte("Z") do
            local ok, got = press(s, "Ctrl+" .. string.char(c))
            assert(not ok, "Ctrl+" .. string.char(c) .. " stays with terminal (got " .. tostring(got) .. ")")
        end

        -- Split the terminal down via Ctrl+Shift+\ : 3 -> horizontal split(4 old, 5 new).
        expect_cmd(s, "Ctrl+Shift+\\", "pane.split_down")
        _, tab = active_tab(nav)
        assert(#tab.nodes == 5 and tab.nodes[3].is_split and not tab.nodes[3].vertical, "split down")
        assert(nav.current_leaf(tab) == 5, "new pane focused")
    elseif f == 2 then
        local _, tab = active_tab(nav)
        expect_cmd(s, "Alt+K", "pane.focus_up")
        _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 4, "Alt+K -> upper terminal")
        expect_cmd(s, "Alt+J", "pane.focus_down")
        _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 5, "Alt+J -> lower terminal")
        expect_cmd(s, "Alt+H", "pane.focus_left")
        _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 2, "Alt+H from lower terminal -> editor")
    elseif f == 3 then
        -- Previous pane ping-pong (history is tracked per frame) and return-to-origin on Alt+L.
        expect_cmd(s, "Alt+L", "pane.focus_right")
        local _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 5, "Alt+L returns to the pane we came from")
        -- Cycling in tree order: 2, 4, 5
        expect_cmd(s, "Alt+]", "pane.cycle_next")
        _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 2, "Alt+] wraps 5 -> 2")
        expect_cmd(s, "Alt+[", "pane.cycle_prev")
        _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 5, "Alt+[ wraps 2 -> 5")
        expect_cmd(s, "Alt+[", "pane.cycle_prev")
        _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 4, "Alt+[ 5 -> 4")
    elseif f == 4 then
        expect_cmd(s, "Alt+;", "pane.focus_previous")
        local _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 5, "Alt+; returns to previous pane")
    elseif f == 5 then
        expect_cmd(s, "Alt+;", "pane.focus_previous")
        local _, tab = active_tab(nav)
        assert(nav.current_leaf(tab) == 4, "Alt+; ping-pongs back")

        -- Resize: from 4 (inside horizontal split 3, inside vertical split 1)
        expect_cmd(s, "Alt+Shift+J", "pane.resize_down")
        _, tab = active_tab(nav)
        assert(math.abs(tab.nodes[3].ratio - 0.55) < 1e-3, "Alt+Shift+J grows top pane")
        expect_cmd(s, "Alt+Shift+H", "pane.resize_left")
        _, tab = active_tab(nav)
        assert(math.abs(tab.nodes[1].ratio - 0.45) < 1e-3, "Alt+Shift+H moves vertical divider left")
        expect_cmd(s, "Alt+Shift+=", "pane.equalize")
        _, tab = active_tab(nav)
        assert(math.abs(tab.nodes[1].ratio - 0.5) < 1e-3 and math.abs(tab.nodes[3].ratio - 0.5) < 1e-3, "equalized")
        -- Swap 4 with its sibling 5.
        expect_cmd(s, "Alt+Shift+X", "pane.swap_sibling")
        _, tab = active_tab(nav)
        assert(tab.nodes[3].first == 5 and tab.nodes[3].second == 4, "swapped siblings")
        assert(nav.current_leaf(tab) == 4, "focus stays on swapped pane")

        -- Alt+Shift+- also splits down; Alt+Shift+E splits an editor to the right.
        expect_cmd(s, "Alt+Shift+-", "pane.split_down")
        expect_cmd(s, "Alt+Shift+E", "pane.split_editor")
        _, tab = active_tab(nav)
        assert(#tab.nodes == 9 and side2.state.focus() == "editor", "two more splits")
    elseif f == 6 then
        -- Tabs: Ctrl+Shift+T from a terminal makes new shell tabs.
        local sp, tab = active_tab(nav)
        local first_tab = tab.id
        nav.focus_leaf(tab, nav.leaves(tab)[2])
        assert(side2.state.focus() == "terminal", "terminal focused")
        expect_cmd(s, "Ctrl+Shift+T", "tab.new_shell")
        expect_cmd(s, "Ctrl+Shift+T", "tab.new_shell")
        local ws = side2.spaces.state()
        sp, tab = active_tab(nav)
        local tabs = nav.space_tabs(ws, sp)
        assert(#tabs == 3 and tab.id == tabs[3].id, "two new tabs, last active")
        expect_cmd(s, "Ctrl+1", "tab.jump_1")
        sp, tab = active_tab(nav)
        assert(tab.id == first_tab, "Ctrl+1 -> first tab")
        expect_cmd(s, "Ctrl+9", "tab.jump_9")
        sp, tab = active_tab(nav)
        assert(tab.id == tabs[3].id, "Ctrl+9 -> last tab")
        assert(side2.state.focus() == "terminal" and side2.state.info().session == tab.nodes[1].session_id,
            "tab jump routes focus into the tab's pane")
        expect_cmd(s, "Ctrl+PageDown", "tab.next")
        sp, tab = active_tab(nav)
        assert(tab.id == first_tab, "Ctrl+PageDown wraps to first")
        expect_cmd(s, "Ctrl+PageUp", "tab.prev")
        sp, tab = active_tab(nav)
        assert(tab.id == tabs[3].id, "Ctrl+PageUp wraps to last")
        expect_cmd(s, "Ctrl+Shift+PageUp", "tab.move_left")
        ws = side2.spaces.state()
        sp = select(2, nav.active())
        local order = nav.space_tabs(ws, sp)
        assert(order[2].id == tabs[3].id and order[3].id == tabs[2].id, "Ctrl+Shift+PageUp reorders")
        expect_cmd(s, "Ctrl+Shift+PageDown", "tab.move_right")
        ws = side2.spaces.state()
        order = nav.space_tabs(ws, select(2, nav.active()))
        assert(order[3].id == tabs[3].id, "Ctrl+Shift+PageDown reorders back")

        -- Template picker palette
        expect_cmd(s, "Alt+Shift+N", "tab.new_picker")
        local pal = side2.ui.state("palette")
        assert(pal and pal.open and pal.input.text == "New Tab: " and #pal.items > 0, "template palette open")
        local tpl_first = pal.items[1].cmd.id
        assert(tpl_first:match("^tab%.new"), "template palette filters to New Tab commands: " .. tpl_first)
        pal.open = false

        -- Space toggle: create & switch to a second space.
        s._gate_space1 = sp.id
        local s2 = side2.spaces.create("second", os.getenv("SIDE2_GATE_DIR"), {}, "")
        side2.spaces.select(s2)
        s._gate_space2 = s2
    elseif f == 7 then
        expect_cmd(s, "Alt+0", "space.toggle_last")
        local _, sp = nav.active()
        assert(sp.id == s._gate_space1, "Alt+0 -> previous space")
    elseif f == 8 then
        expect_cmd(s, "Alt+0", "space.toggle_last")
        local _, sp = nav.active()
        assert(sp.id == s._gate_space2, "Alt+0 toggles back")
        side2.spaces.select(s._gate_space1)

        -- Global pickers work from terminal focus.
        local _, tab = active_tab(nav)
        nav.focus_leaf(tab, nav.leaves(tab)[1])
        side2.state.focus("terminal")
        expect_cmd(s, "Ctrl+Shift+F", "picker.grep")
        local pk = side2.ui.state("picker")
        assert(pk and pk.mode == "grep", "grep picker open")
        pk.mode = nil
        expect_cmd(s, "Alt+P", "picker.files")
        assert(pk.mode == "files", "file picker open")
        pk.mode = nil

        -- Picker's built-in plain Ctrl+P only fires from the editor, never a terminal.
        local pmod = side2.ui.load("panes/picker.lua")
        local ctrl_p = {kind = "key", key = "P", ctrl = true, shift = false, alt = false}
        side2.state.focus("terminal")
        assert(not pmod.on_event(pk, ctrl_p) and not pk.mode, "Ctrl+P passes through to terminal")
        side2.state.focus("editor")
        assert(pmod.on_event(pk, ctrl_p) and pk.mode == "files", "Ctrl+P opens file picker in editor")
        pk.mode = nil
        side2.state.focus("terminal")

        -- Agent attention: nothing flagged is a harmless no-op; candidates list is well-formed.
        local cands = nav.attention_candidates()
        assert(type(cands) == "table", "attention candidates")
        expect_cmd(s, "Alt+A", "agent.next_attention")
        print("pane_navigation spatial focus, layout, tabs, spaces, pickers and terminal Ctrl keys verified")
    end
end

return app
