-- Unified theming gate (no FFI input): built-in presets, in-place T.theme
-- updates, the flat set_theme payload for client/theme.hpp, user theme
-- discovery (extends / hex strings / broken files / cycles), theme commands,
-- a real click on a Settings theme card and theme = "..." persistence.
-- Config I/O is stubbed in memory: nothing touches ~/.config/side2.
local root = os.getenv("SIDE2_ROOT")
local gate_dir = os.getenv("SIDE2_GATE_DIR")
local app = dofile(root .. "/lua/ui/init.lua")
local base_init, base_draw = app.init, app.draw
local ui = side2.ui

local function write_file(p, s)
    local f = assert(io.open(p, "w")); f:write(s); f:close()
end

-- Payloads pushed to C++ (wraps the real binding once it exists).
local pushed = {}
local real_set_theme = side2.system.set_theme
side2.system.set_theme = function(flat)
    pushed[#pushed + 1] = flat
    if real_set_theme then return real_set_theme(flat) end
end

local function non_ui_checks()
    local T = ui.load("toolkit.lua")
    local themes = ui.load("themes.lua")
    local expected = {"slate-cyan", "tokyo-night", "gruvbox-dark", "catppuccin-mocha", "crt-amber", "paper-light"}
    for i, n in ipairs(expected) do
        assert(themes.builtin_order[i] == n, "preset order " .. i .. " = " .. tostring(themes.builtin_order[i]))
    end

    -- Every preset is complete: no light theme silently inherits dark chrome.
    for _, n in ipairs(expected) do
        local b = themes.builtin[n]
        for k in pairs(T.default_theme) do
            assert(type(b.ui[k]) == "number", n .. ": ui." .. k .. " missing")
        end
        for _, k in ipairs(themes.SYNTAX_KEYS) do assert(type(b.syntax[k]) == "number", n .. ": syntax." .. k) end
        for _, k in ipairs(themes.TERMINAL_KEYS) do assert(type(b.terminal[k]) == "number", n .. ": terminal." .. k) end
        for _, k in ipairs(themes.EDITOR_KEYS) do assert(type(b.editor[k]) == "number", n .. ": editor." .. k) end
        assert(#b.terminal.ansi == 16, n .. ": 16 ANSI colors")
    end
    assert(themes.builtin["paper-light"].dark == false, "paper-light is light")

    -- slate-cyan is exactly the pre-theming look (toolkit + panes.cpp tints).
    local slate = themes.builtin["slate-cyan"]
    for k, v in pairs(T.default_theme) do assert(slate.ui[k] == v, "slate ui." .. k) end
    assert(slate.syntax.keyword == 0xc792eaff and slate.syntax.constant == 0xf7768eff, "slate syntax tints")
    assert(slate.terminal.ansi[1] == 0x171a20ff and slate.terminal.ansi[16] == 0xe6eaf1ff, "slate ANSI tints")
    assert(slate.terminal.bg == 0x11161bff and slate.terminal.fg == 0xdde4eaff, "slate terminal defaults")
    assert(slate.editor.gutter_current == 0xc8d3dcff and slate.editor.selection == 0x39546bff, "slate editor tints")

    -- Colors: numbers and #hex strings.
    assert(themes.color("#ff8000") == 0xff8000ff and themes.color("#f80") == 0xff8800ff, "hex colors")
    assert(themes.color("#11223344") == 0x11223344 and themes.color("zz") == nil, "hex alpha / invalid")

    -- Applying rewrites T.theme in place: cached references repaint live.
    local cached = T.theme
    local before = #pushed
    local t = assert(themes.apply("tokyo-night"))
    assert(T.theme == cached and ui.load("toolkit.lua").theme == cached, "T.theme identity preserved")
    assert(cached.accent == 0x7aa2f7ff and cached.editor_bg == 0x1a1b26ff and cached.text == cached.ink, "tokyo applied")
    assert(themes.current() == "tokyo-night" and t.label == "Tokyo Night", "current theme")
    local flat = pushed[#pushed]
    assert(#pushed == before + 1 and flat.name == "tokyo-night", "set_theme pushed")
    local n = 0
    for k, v in pairs(flat) do
        if k ~= "name" and k ~= "dark" then
            n = n + 1
            assert(type(v) == "number", "payload " .. k)
        end
    end
    assert(n == 9 + 4 + 16 + 8, "payload has 37 tints, got " .. n)
    assert(flat["syntax.keyword"] == 0xbb9af7ff and flat["terminal.ansi.0"] == 0x15161eff
        and flat["terminal.ansi.15"] == 0xc0caf5ff and flat["editor.gutter_fg"] == 0x3b4261ff, "payload keys")
    assert(themes.apply("no-such-theme") == nil and themes.current() == "tokyo-night", "unknown theme rejected")

    -- User themes: discovery, extends, partial overrides, errors, cycles.
    local dir = gate_dir .. "/themes"
    os.execute("mkdir -p '" .. dir .. "'")
    write_file(dir .. "/neon.lua", [[return {
        label = "Neon Night", extends = "tokyo-night",
        ui = {accent = "#ff00aa", editor_bg = "#050510"},
        syntax = {keyword = 0x00ff00ff},
        terminal = {ansi = {[2] = "#ff0000"}},
    }]])
    write_file(dir .. "/broken.lua", "return {ui = {accent = ")
    write_file(dir .. "/loop_a.lua", [[return {name = "loop-a", extends = "loop-b"}]])
    write_file(dir .. "/loop_b.lua", [[return {name = "loop-b", extends = "loop-a", ui = {accent = "#123456"}}]])
    write_file(dir .. "/not-a-theme.txt", "ignored")
    themes.set_user_dir(dir)
    assert(themes.rescan() == 3, "3 user themes loaded")
    assert(#themes.errors() == 1 and themes.errors()[1].path:find("broken.lua", 1, true), "broken theme reported")
    local neon = assert(themes.get("neon"), "neon discovered by file name")
    assert(neon.source == "user" and neon.label == "Neon Night", "user label")
    assert(neon.ui.accent == 0xff00aaff and neon.ui.hover_bg == 0x292e42ff, "extends + override")
    assert(neon.editor.bg == 0x050510ff, "ui.editor_bg carries to editor.bg")
    assert(neon.syntax.keyword == 0x00ff00ff and neon.syntax.func == 0x7aa2f7ff, "partial syntax")
    assert(neon.terminal.ansi[2] == 0xff0000ff and neon.terminal.ansi[3] == 0x9ece6aff, "partial ANSI")
    local loop = assert(themes.get("loop-b"), "extends cycle terminates")
    assert(loop.ui.accent == 0x123456ff, "cycle keeps own overrides")
    local names = {}
    for _, it in ipairs(themes.list()) do names[#names + 1] = it.name end
    assert(names[1] == "slate-cyan" and names[7] == "loop-a" and names[9] == "neon", "list order: " .. table.concat(names, ","))
    themes.apply("neon")
    assert(T.theme.accent == 0xff00aaff, "user theme applied")
    -- Hot reload: edit the file, reload re-reads it and re-applies the current theme.
    write_file(dir .. "/neon.lua", [[return {label = "Neon Night", extends = "tokyo-night", ui = {accent = "#00ccff"}}]])
    themes.reload()
    assert(themes.current() == "neon" and T.theme.accent == 0x00ccffff, "reload re-applies edited theme")

    -- Commands.
    themes.register_commands(side2.commands)
    themes.apply("slate-cyan")
    assert(side2.commands.run("theme.cycle"), "theme.cycle runs")
    assert(themes.current() == "tokyo-night", "cycle forward")
    side2.commands.run("theme.cycle_back")
    assert(themes.current() == "slate-cyan", "cycle back")
    side2.commands.run("theme.cycle_back")
    assert(themes.current() == "neon", "cycle wraps to last theme")
    side2.commands.run("theme.select", "gruvbox-dark")
    assert(themes.current() == "gruvbox-dark" and T.theme.editor_bg == 0x282828ff, "theme.select <name>")
    side2.commands.run("theme.use.crt-amber")
    assert(themes.current() == "crt-amber", "theme.use.<name>")
    assert(side2.commands.get("theme.use.neon"), "user themes get commands")
    local pal = ui.load("panes/palette.lua")
    local items = pal.filter("theme paper")
    assert(items[1] and items[1].cmd.id == "theme.use.paper-light", "palette finds 'theme paper'")
    return themes, T
end

-- In-memory settings.lua for the persistence checks.
local stored = {}
local function with_fake_config(fn)
    local getenv, read, write = os.getenv, side2.system.config_read, side2.system.config_write
    os.getenv = function(k) if k == "SIDE2_NO_USER_CONFIG" then return nil end return getenv(k) end
    side2.system.config_read = function(name) return stored[name] end
    side2.system.config_write = function(name, src) stored[name] = src; return true end
    local ok, err = pcall(fn)
    os.getenv, side2.system.config_read, side2.system.config_write = getenv, read, write
    assert(ok, err)
end

app.init = function(s)
    base_init(s)
    app._root_state = s
    s._gate = 0
end

-- Clicks must arrive between frames (the runtime clears `clicked` after each
-- draw), so the card click is sent from a 1 ms timer and later frames wait for it.
app.draw = function(s, w, h, id)
    base_draw(s, w, h, id)
    s._gate = s._gate + 1
    local st = ui.state("settings")
    if s._gate == 2 then
        assert(st, "settings mounted")
        local themes = non_ui_checks()
        themes.apply("slate-cyan")
        ui.load("panes/settings.lua").toggle(st, "fonts")
        assert(st.open and st.tab == "fonts", "settings open on Appearance & Fonts")
    elseif s._gate == 3 then
        local r = st.theme_rects and st.theme_rects["catppuccin-mocha"]
        assert(r, "theme card drawn for catppuccin-mocha")
        assert(st.theme_rects["neon"] or st.theme_content_h > st.theme_grid_r.h, "user theme card drawn or scrollable")
        local x, y = r.x + r.w / 2, r.y + r.h / 2
        side2.system.after(1, function()
            app.on_event(s, {kind = "move", window = id, x = x, y = y})
            app.on_event(s, {kind = "down", window = id, x = x, y = y, button = 1, clicks = 1})
            app.on_event(s, {kind = "up", window = id, x = x, y = y, button = 1, clicks = 1})
            s._click_sent = s._gate
        end)
    elseif s._click_sent and not s._done and s._gate > s._click_sent then
        -- The draw after the click consumed it (ui.hit -> clicked) and applied the theme.
        s._done = true
        local themes = ui.load("themes.lua")
        local T = ui.load("toolkit.lua")
        local settings = ui.load("panes/settings.lua")
        assert(themes.current() == "catppuccin-mocha", "card click applied " .. tostring(themes.current()))
        assert(T.theme.accent == 0xcba6f7ff, "catppuccin chrome live")
        assert(st.notice == "Theme: Catppuccin Mocha", "notice: " .. tostring(st.notice))
        with_fake_config(function() settings.save_settings() end)
        local src = stored["settings.lua"]
        assert(src and src:find('theme = "catppuccin%-mocha"'), "settings.lua persists theme: " .. tostring(src))
        assert(loadstring(src)().family, "settings.lua still has fonts")
        -- Startup path: load_settings applies the persisted theme.
        stored["settings.lua"] = src:gsub("catppuccin%-mocha", "paper-light")
        with_fake_config(function() settings.load_settings() end)
        assert(themes.current() == "paper-light" and T.theme.editor_bg == 0xfbf8f1ff, "load_settings applies theme")
        -- An unknown persisted theme falls back to slate-cyan.
        stored["settings.lua"] = src:gsub("catppuccin%-mocha", "gone-theme")
        with_fake_config(function() settings.load_settings() end)
        assert(themes.current() == "slate-cyan" and T.theme.accent == T.default_theme.accent, "fallback to slate-cyan")
        -- Settings pane on_reload (Ctrl+Shift+R) rescans user themes.
        settings.on_reload(st)
        assert(themes.get("neon"), "on_reload rescans user themes")
        themes.set_user_dir(nil)
        st.open = false
        print(("theme_playtest presets, live apply, user themes, commands, settings picker and persistence verified (%s)")
            :format(real_set_theme and "C++ set_theme" or "set_theme stubbed"))
    end
end

return app
