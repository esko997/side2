-- Playtest polish gate (no FFI input): text-box readline chords, Vim arrows,
-- INSERT readline, clipboard-synced registers, Ctrl+A/C/V, unified `:` palette
-- and the line-number gutter API. Events go through the real runtime dispatch.
local root = os.getenv("SIDE2_ROOT")
local path = os.getenv("SIDE2_GATE_DIR") .. "/playtest.txt"
local saved = os.getenv("SIDE2_GATE_DIR") .. "/playtest-saved.txt"
local app = dofile(root .. "/lua/ui/init.lua")
local base_init, base_draw = app.init, app.draw
local editor, api = side2.editor, side2.state

local function write_file(p, s)
    local f = assert(io.open(p, "w")); f:write(s); f:close()
end

local function key(id, spec)
    local ev = {kind = "key", window = id, ctrl = false, shift = false, alt = false, super = false}
    for tok in spec:gmatch("[^+]+") do
        if tok == "Ctrl" then ev.ctrl = true
        elseif tok == "Shift" then ev.shift = true
        elseif tok == "Alt" then ev.alt = true
        else ev.key = tok end
    end
    return app.on_event(app._root_state, ev)
end

local function text(id, s)
    for ch in s:gmatch("[^\128-\191][\128-\191]*") do
        app.on_event(app._root_state, {kind = "text", key = ch, window = id})
    end
end

local function expect(want_text, want_cursor, label)
    local t, p = editor.snapshot()
    assert(t == want_text and (want_cursor == nil or p == want_cursor),
        ("%s: got %q @%d, want %q @%s"):format(label, t, p, want_text, tostring(want_cursor)))
end

local function toolkit_checks()
    local T = side2.ui.load("toolkit.lua")
    local st = T.input_init("hello big world")
    local changes = 0
    local opts = {on_change = function() changes = changes + 1 end}
    local function k(spec) local ev = {kind = "key"}
        for tok in spec:gmatch("[^+]+") do
            if tok == "Ctrl" then ev.ctrl = true elseif tok == "Shift" then ev.shift = true else ev.key = tok end
        end
        return T.input_event(st, ev, opts)
    end
    assert(k("Ctrl+A") and st.anchor == 0 and st.cursor == #st.text, "Ctrl+A selects all")
    assert(k("Ctrl+A") and st.anchor == nil and st.cursor == 0, "second Ctrl+A jumps to start")
    assert(k("Ctrl+E") and st.cursor == #st.text, "Ctrl+E end")
    assert(k("Ctrl+W") and st.text == "hello big " and st.cursor == 10, "Ctrl+W deletes word back: " .. st.text)
    st.cursor = 6
    assert(k("Ctrl+K") and st.text == "hello " and st.cursor == 6, "Ctrl+K kills to end")
    st.text, st.cursor = "abc def", 4
    assert(k("Ctrl+U") and st.text == "def" and st.cursor == 0, "Ctrl+U kills to start")
    k("Ctrl+A"); T.input_event(st, {kind = "text", key = "X"}, opts)
    assert(st.text == "X" and st.cursor == 1 and not st.anchor, "typing replaces selection")
    st.text, st.cursor = "abcd", 1
    k("Shift+Right"); k("Shift+Right")
    local a, b = T.input_selection(st)
    assert(a == 1 and b == 3, "Shift+Right extends selection")
    assert(k("Backspace") and st.text == "ad", "Backspace deletes selection")
    assert(k("Ctrl+H") and st.text == "d", "Ctrl+H backspace")
    assert(changes > 0, "on_change fired")
    return T, st, k
end

app.init = function(s)
    write_file(path, "alpha beta\ngamma delta\nepsilon\n")
    base_init(s)
    app._root_state = s
    editor.open(path)
    api.focus("editor")
    s._gate = 0
end

app.draw = function(s, w, h, id)
    base_draw(s, w, h, id)
    s._gate = s._gate + 1
    if s._gate ~= 2 then
        if s._gate == 3 then print("editor_playtest textbox, vim arrows, readline, clipboard, ex palette and gutter verified") end
        return
    end
    local km = side2.ui.state("keymap")
    local pal = side2.ui.state("palette")
    assert(km and pal, "keymap + palette mounted")
    api.focus("editor")

    -- (1) Text boxes
    local T, st, k = toolkit_checks()
    local clip_ok = false
    pcall(side2.clipboard.set, "side2-clip-probe")
    clip_ok = side2.clipboard.get() == "side2-clip-probe"
    if clip_ok then
        st.text, st.cursor, st.anchor = "copy me", 0, nil
        k("Ctrl+A"); k("Ctrl+C")
        assert(side2.clipboard.get() == "copy me", "text box Ctrl+C")
        st.text, st.cursor, st.anchor = "x", 1, nil
        k("Ctrl+V")
        assert(st.text == "xcopy me", "text box Ctrl+V: " .. st.text)
    else
        print("note: clipboard not owned by this window; clipboard assertions skipped")
    end

    -- (3) Arrow keys move in NORMAL
    assert(km.mode == "NORMAL", "starts NORMAL")
    editor.set_cursor(0)
    key(id, "Right"); key(id, "Right")
    expect("alpha beta\ngamma delta\nepsilon\n", 2, "Right x2")
    key(id, "Down")
    expect("alpha beta\ngamma delta\nepsilon\n", 13, "Down")
    key(id, "End")
    expect("alpha beta\ngamma delta\nepsilon\n", 21, "End")
    key(id, "Home")
    expect("alpha beta\ngamma delta\nepsilon\n", 11, "Home")
    key(id, "Left") -- at column 0: stays
    expect("alpha beta\ngamma delta\nepsilon\n", 11, "Left at col 0")
    key(id, "Up")
    expect("alpha beta\ngamma delta\nepsilon\n", 0, "Up")
    key(id, "PageDown")
    local _, pd = editor.snapshot()
    assert(pd >= 23, "PageDown moves several lines: " .. pd)
    key(id, "PageUp")
    expect("alpha beta\ngamma delta\nepsilon\n", 0, "PageUp")
    -- Shift+Right starts VISUAL; arrows extend it
    key(id, "Shift+Right")
    assert(km.mode == "VISUAL" and km.anchor == 0, "Shift+Right -> VISUAL")
    key(id, "Right")
    expect("alpha beta\ngamma delta\nepsilon\n", 2, "VISUAL Right")
    key(id, "Escape")
    assert(km.mode == "NORMAL", "Escape -> NORMAL")

    -- (4) INSERT readline chords
    text(id, "i")
    assert(km.mode == "INSERT", "i -> INSERT")
    editor.set_cursor(10)
    key(id, "Ctrl+W")
    expect("alpha \ngamma delta\nepsilon\n", 6, "Ctrl+W")
    key(id, "Ctrl+U")
    expect("\ngamma delta\nepsilon\n", 0, "Ctrl+U")
    editor.replace(0, 0, "xyz", 3)
    editor.set_cursor(1)
    key(id, "Ctrl+K")
    expect("x\ngamma delta\nepsilon\n", 1, "Ctrl+K")
    key(id, "Ctrl+A")
    expect("x\ngamma delta\nepsilon\n", 0, "Ctrl+A line start (INSERT)")
    key(id, "Ctrl+E")
    expect("x\ngamma delta\nepsilon\n", 1, "Ctrl+E line end")
    key(id, "Ctrl+H")
    expect("\ngamma delta\nepsilon\n", 0, "Ctrl+H backspace")
    assert(km.mode == "INSERT", "readline keeps INSERT")
    key(id, "Escape")
    assert(km.mode == "NORMAL", "Escape -> NORMAL")

    -- (2) Registers <-> clipboard, P, Ctrl+A / Ctrl+C / Ctrl+V
    key(id, "Down")
    text(id, "yy")
    assert(km.register == "gamma delta" and km.linewise, "yy register")
    if clip_ok then
        assert(side2.clipboard.get() == "gamma delta\n", "yy writes clipboard linewise")
        text(id, "P")
        expect("\ngamma delta\ngamma delta\nepsilon\n", 1, "P pastes line above")
        text(id, "u")
        side2.clipboard.set("EXT")
        editor.set_cursor(1)
        text(id, "P")
        expect("\nEXTgamma delta\nepsilon\n", nil, "P pastes external clipboard charwise")
        text(id, "u")
        expect("\ngamma delta\nepsilon\n", nil, "undo external paste")
    end
    key(id, "Ctrl+A")
    assert(km.mode == "VISUAL" and km.anchor == 0, "Ctrl+A selects all (VISUAL)")
    key(id, "Ctrl+C")
    assert(km.mode == "NORMAL", "Ctrl+C leaves VISUAL")
    assert(km.register == "\ngamma delta\nepsilon\n", "Ctrl+C copies whole buffer")
    if clip_ok then
        assert(side2.clipboard.get() == "\ngamma delta\nepsilon\n", "Ctrl+C -> clipboard")
        side2.clipboard.set("NEW")
        editor.set_cursor(1)
        text(id, "viw")
        key(id, "Ctrl+V")
        expect("\nNEW delta\nepsilon\n", nil, "VISUAL Ctrl+V replaces selection")
        assert(km.mode == "NORMAL", "Ctrl+V leaves VISUAL")
        -- editor.cut API (Ctrl+X backend)
        editor.select(1, 4)
        assert(editor.cut() and side2.clipboard.get() == "NEW", "editor.cut copies selection")
        expect("\n delta\nepsilon\n", nil, "editor.cut removes selection")
    end

    -- (6) Line numbers API + command
    assert(editor.line_numbers() == true, "line numbers default ON")
    assert(editor.line_numbers(false) == false and editor.line_numbers() == false, "line_numbers(false)")
    assert(side2.commands.get("editor.line_numbers_toggle"), "toggle command registered")
    assert(side2.commands.run("editor.line_numbers_toggle") and editor.line_numbers() == true, "toggle command")

    -- (5) `:` opens the unified palette in ex mode
    text(id, ":")
    assert(pal.open and pal.input.text == ":" and km.mode == "NORMAL", "':' opens palette ex mode")
    assert(pal.items[1] and pal.items[1].ex, "ex aliases listed first")
    text(id, "set nonu")
    assert(pal.items[1].cmd.id == "ex:set", "set alias ranked first")
    key(id, "Return")
    assert(not pal.open and editor.line_numbers() == false, ":set nonu")
    text(id, ":"); text(id, "ln"); key(id, "Return")
    assert(editor.line_numbers() == true, ":ln toggles")
    text(id, ":"); text(id, "3"); key(id, "Return")
    local t3, p3 = editor.snapshot()
    assert(p3 == (t3:find("epsilon", 1, true) - 1), ":3 goes to line 3 (" .. p3 .. ")")
    text(id, ":"); text(id, "w " .. saved); key(id, "Return")
    local f = io.open(saved, "r")
    assert(f and f:read("*a") == t3, ":w <path> saved buffer")
    if f then f:close() end
    -- Same frontend: fuzzy commands under ':' and ex aliases for exact words
    local mod = side2.ui.load("panes/palette.lua")
    local items = mod.filter(":Save Active")
    assert(items[1] and items[1].cmd.id == "editor.save", "':Save Active' fuzzy-matches the command")
    items = mod.filter(":w")
    assert(items[1].cmd.id == "ex:w" and #items > 1, "':w' -> ex write first, commands after")
    items = mod.filter("Toggle Editor Line")
    assert(items[1] and items[1].cmd.id == "editor.line_numbers_toggle", "plain palette unchanged")
    mod.ex_run(pal, ":nosuchcmd", id)
    assert(km.message and km.message:find("E492", 1, true), "unknown ex command reports E492")
    km.message = nil
    editor.replace(0, 0, "z", 1) -- dirty again so :q must refuse (and not close the gate window)
    mod.ex_run(pal, ":q", id)
    assert(km.message and km.message:find("E37", 1, true), ":q refuses with unsaved changes")
    km.message = nil
end

return app
