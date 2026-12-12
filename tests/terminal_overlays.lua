-- Terminal semantic overlays: two modes in one file.
--
--  * Standalone (no `side2` global):
--      SIDE2_ROOT=$PWD luajit tests/terminal_overlays.lua
--    Unit tests for URL / diagnostic extraction, OSC-133 block geometry,
--    command jump targets, copy extraction and keyboard link hints, against a
--    mock side2 API.
--  * Desktop gate (`desktop_gate.py terminal_overlays`, real daemon + GPU):
--    the module returned at the end of this file.
if rawget(_G, "side2") == nil then
    local root = os.getenv("SIDE2_ROOT") or (arg and arg[0] or ""):match("^(.*)/tests/[^/]+$") or "."
    SIDE2_UI_DIR = root .. "/lua/ui"

    local passed, failed = 0, 0
    local function test(name, fn)
        local ok, err = xpcall(fn, debug.traceback)
        if ok then passed = passed + 1
        else failed = failed + 1; io.stderr:write("FAIL ", name, "\n", tostring(err), "\n") end
    end
    local function eq(a, b, msg)
        if a ~= b then error((msg or "") .. " expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
    end

    -- Mock side2 ---------------------------------------------------------
    local M_ = {}   -- mock state shared by tests
    local function reset_mock()
        M_.files = {}            -- path -> true for editor.is_file
        M_.jumps = {}
        M_.spawned = {}
        M_.clipboard = nil
        M_.now = 1000
        M_.mouse = {x = -1, y = -1}
        M_.click = nil           -- {x, y} consumed by the next matching ui.hit
        M_.cursor = nil
        M_.rows = {}             -- visible lines
        M_.blocks = {}
        M_.cwd = ""
        M_.info = {session = 7, scroll = 0, host = "local", cell = 10, line = 20, focus = "terminal"}
        M_.space = {id = 1, cwd = "/proj"}
        M_.tab = nil
        M_.tab_updates = {}
        M_.splits = {}
        M_.commands = {}
        M_.helpers = {}
        M_.history_total = 0
        M_.hits = {}
        M_.click_id = nil
    end
    reset_mock()

    -- Build a visible row the way push_row does: columns[byte] = cell column.
    local function row(y, text)
        local columns, col, i = {}, 0, 1
        while i <= #text do
            local c = text:byte(i)
            local len = c >= 0xf0 and 4 or c >= 0xe0 and 3 or c >= 0xc0 and 2 or 1
            for k = 0, len - 1 do columns[i + k] = col end
            col, i = col + 1, i + len
        end
        columns[#text + 1] = col
        return {y = y, text = text, columns = columns}
    end

    local function inside(x, y, rx, ry, rw, rh) return x >= rx and x < rx + rw and y >= ry and y < ry + rh end

    side2 = {
        terminal = {
            blocks = function() return M_.blocks, M_.cwd end,
            visible_lines = function() return M_.rows end,
            scrollback = function() return {}, M_.history_total end,
        },
        editor = {
            is_file = function(p) return M_.files[p] == true end,
            jump = function(p, l, c) M_.jumps[#M_.jumps + 1] = {p, l, c}; return 42 end,
        },
        clipboard = {set = function(t) M_.clipboard = t end},
        state = {
            info = function() return M_.info end,
            search = function() return {} end,
        },
        system = {now_ms = function() return M_.now end},
        spaces = {
            state = function() return {active_space_id = M_.space.id, spaces = {M_.space}} end,
            tab_update = function(id, spec) M_.tab_updates[#M_.tab_updates + 1] = {id = id, spec = spec} end,
        },
        commands = {
            register = function(id, spec) M_.commands[id] = spec; return spec end,
            get = function(id) return M_.commands[id] end,
            run = function(id) return M_.commands[id].run() end,
        },
        ui = {
            after = function() end,
            set_cursor = function(c) M_.cursor = c end,
            -- Like runtime.lua: a click belongs to the topmost (last
            -- registered) hit under the pointer in the previous frame.
            hit = function(id, x, y, w, h)
                M_.hits[#M_.hits + 1] = {id = id, x = x, y = y, w = w, h = h}
                local clicked = M_.click_id ~= nil and M_.click_id == id
                if clicked then M_.click_id = nil end
                return {hovered = inside(M_.mouse.x, M_.mouse.y, x, y, w, h), clicked = clicked}
            end,
        },
    }
    side2.ui.load = function(p)
        if M_.helpers[p] then return M_.helpers[p] end
        local full = p:sub(1, 1) == "/" and p or (SIDE2_UI_DIR .. "/" .. p)
        local mod = dofile(full)
        M_.helpers[p] = mod
        return mod
    end
    -- navigation/templates stand-ins for editor placement
    local function install_layout_mocks()
        M_.helpers["navigation.lua"] = {active = function() return {}, M_.space, M_.tab end}
        M_.helpers["templates.lua"] = {
            copy_nodes = function(nodes)
                local out = {}
                for i, n in ipairs(nodes) do local c = {}; for k, v in pairs(n) do c[k] = v end; out[i] = c end
                return out
            end,
            layout = function(_, nodes, idx) return {nodes = nodes, active_leaf = idx} end,
            split_leaf = function(tab, idx, vertical, desc)
                M_.splits[#M_.splits + 1] = {tab = tab.id, idx = idx, vertical = vertical, desc = desc}
                return true, #tab.nodes + 2
            end,
        }
    end

    local function recorder()
        local calls = {rect = {}, line = {}, text = {}}
        local d = {
            rect = function(x, y, w, h, c) calls.rect[#calls.rect + 1] = {x, y, w, h, c} end,
            line = function(x1, y1, x2, y2, t, c) calls.line[#calls.line + 1] = {x1, y1, x2, y2, t, c} end,
            text = function(x, y, t, c) calls.text[#calls.text + 1] = {x, y, t, c} end,
            measure_text = function(t) return #t * 7, 16 end,
        }
        return d, calls
    end

    local function fresh()
        reset_mock()
        side2._terminal_overlays = nil
        side2._settings = nil
        M_.helpers = {}
        install_layout_mocks()
        local L = dofile(SIDE2_UI_DIR .. "/overlays/terminal_links.lua")
        return L, L.blocks
    end

    local RECT = {x = 100, y = 50, w = 800, h = 400}  -- 80 cols x 20 rows
    local function mount(L, s, summary_gen)
        if M_.click then
            for i = #M_.hits, 1, -1 do
                local h = M_.hits[i]
                if inside(M_.click.x, M_.click.y, h.x, h.y, h.w, h.h) then M_.click_id = h.id; break end
            end
            M_.click = nil
        end
        M_.hits = {}
        local d, calls = recorder()
        L.draw(s, d, RECT, M_.info.session, {generation = summary_gen or 1}, M_.info)
        return calls
    end

    -- URL extraction --------------------------------------------------------
    local function urls(text)
        local L = fresh()
        local out = {}
        for _, it in ipairs(L.extract(text)) do out[#out + 1] = it end
        return out
    end

    test("url: trailing punctuation and unbalanced paren are stripped", function()
        local u = urls("see (https://example.com/path).")
        eq(#u, 1); eq(u[1].kind, "url"); eq(u[1].url, "https://example.com/path")
        u = urls("'http://x.io/a?b=1;' and \"https://y.dev/z\",")
        eq(#u, 2); eq(u[1].url, "http://x.io/a?b=1"); eq(u[2].url, "https://y.dev/z")
    end)

    test("url: balanced parens kept (Wikipedia style)", function()
        local u = urls("(https://en.wikipedia.org/wiki/Foo_(bar)).")
        eq(#u, 1); eq(u[1].url, "https://en.wikipedia.org/wiki/Foo_(bar)")
        eq(urls("https://a.b/c[1]")[1].url, "https://a.b/c[1]")
    end)

    test("url: byte offsets survive UTF-8 prefixes", function()
        local text = "δ→ https://x.y/p"
        local u = urls(text)[1]
        eq(text:sub(u.first, u.after - 1), "https://x.y/p")
    end)

    test("url: file:// with #L range and #LnCm parses to path + line", function()
        local u = urls("open file:///tmp/a%20b.lua#L10-L20 now")[1]
        eq(u.kind, "file"); eq(u.path, "/tmp/a b.lua"); eq(u.line, 10); eq(u.col, 1)
        u = urls("file://localhost/etc/hosts#L3C7")[1]
        eq(u.path, "/etc/hosts"); eq(u.line, 3); eq(u.col, 7)
        u = urls("file:///abs/path")[1]
        eq(u.path, "/abs/path"); eq(u.line, 1)
    end)

    test("url: path inside a URL is not also a file link", function()
        local u = urls("https://github.com/o/r/blob/main/src/x.lua:12")
        eq(#u, 1); eq(u[1].kind, "url")
    end)

    test("url: shell quoting whitelist", function()
        local L = fresh()
        eq(L.shell_url("https://a.b/c?d=1&e=(2)"), "'https://a.b/c?d=1&e=(2)'")
        eq(L.shell_url("https://a.b/it's"), "'https://a.b/it%27s'")
        eq(L.shell_url("https://a.b/`id`"), nil)
        eq(L.shell_url("https://a.b/$(id)"), nil)
        eq(L.shell_url("javascript:alert(1)"), nil)
        L.spawn = function(cmd) M_.spawned[#M_.spawned + 1] = cmd end
        assert(L.open_url("https://a.b/c"))
        eq(M_.spawned[1], "xdg-open 'https://a.b/c' >/dev/null 2>&1 &")
    end)

    -- Compiler diagnostics ------------------------------------------------
    local function files(text)
        local L = fresh()
        local out = {}
        L.scan(text, function(p, l, c, a, b) out[#out + 1] = {p, l, c, a, b} end)
        return out, text
    end

    test("diag: path:line:col and path:line", function()
        local f, t = files("foo.cpp:42:10: error: boom")
        eq(#f, 1); eq(f[1][1], "foo.cpp"); eq(f[1][2], 42); eq(f[1][3], 10)
        eq(t:sub(f[1][4], f[1][5] - 1), "foo.cpp:42:10")
        f = files("make: *** [Makefile:12] Error 1")
        eq(f[1][1], "Makefile"); eq(f[1][2], 12)
    end)

    test("diag: Python traceback", function()
        local f, t = files('  File "bar.py", line 99, in <module>')
        eq(#f, 1); eq(f[1][1], "bar.py"); eq(f[1][2], 99)
        eq(t:sub(f[1][4], f[1][5] - 1), "bar.py")
    end)

    test("diag: Rust/Cargo arrow", function()
        local f = files("   --> src/lib.rs:12:3")
        eq(#f, 1); eq(f[1][1], "src/lib.rs"); eq(f[1][2], 12); eq(f[1][3], 3)
    end)

    test("diag: MSVC/CMake path(line[,col])", function()
        local f, t = files("main.cpp(42,7): error C2065: 'x'")
        eq(f[1][1], "main.cpp"); eq(f[1][2], 42); eq(f[1][3], 7)
        eq(t:sub(f[1][4], f[1][5] - 1), "main.cpp(42,7)")
        f = files("CMake Error at CMakeLists.txt(15):")
        eq(f[1][1], "CMakeLists.txt"); eq(f[1][2], 15)
    end)

    test("diag: legacy sample keeps three links", function()
        local f = files("δ daemon/mcp.cpp, (/var/home/swatson/side2-notes.md) main.c:2:9")
        eq(#f, 3); eq(f[1][1], "daemon/mcp.cpp"); eq(f[2][1], "/var/home/swatson/side2-notes.md"); eq(f[3][3], 9)
    end)

    test("diag: relative paths resolve against OSC-7 cwd, then space cwd", function()
        local L = fresh()
        local is_file = function(p) return M_.files[p] end
        M_.files = {["/proj/src/lib.rs"] = true}
        eq(L.resolve("src/lib.rs", "", "/proj", is_file), "/proj/src/lib.rs")
        eq(L.resolve("src/lib.rs", "/elsewhere", "/proj", is_file), "/proj/src/lib.rs")
        M_.files["/osc/src/lib.rs"] = true
        eq(L.resolve("src/lib.rs", "/osc", "/proj", is_file), "/osc/src/lib.rs")
        eq(L.resolve("./src/lib.rs", "/osc/", nil, is_file), "/osc/src/lib.rs")
        eq(L.resolve("missing.rs", "/osc", "/proj", is_file), nil)
        eq(L.resolve("remote.rs", "/r", nil, nil), "/r/remote.rs")
    end)

    test("collect: links from visible rows use cell columns and space cwd", function()
        local L = fresh()
        M_.files = {["/proj/src/main.rs"] = true}
        M_.rows = {row(0, "é界 --> src/main.rs:3:4"), row(1, "docs: https://side2.dev/x.")}
        local s = {}
        mount(L, s)
        eq(#s.links, 2)
        local f, u = s.links[1], s.links[2]
        eq(f.path, "/proj/src/main.rs"); eq(f.line, 3); eq(f.col, 4)
        eq(f.left, 7); eq(f.right, 22); eq(f.y, 0)
        eq(u.url, "https://side2.dev/x"); eq(u.left, 6); eq(u.y, 1)
    end)

    -- Opening + editor placement ------------------------------------------
    test("open: file link reuses an existing editor leaf", function()
        local L = fresh()
        M_.files = {["/proj/a.lua"] = true}
        M_.tab = {id = 5, nodes = {{is_split = true}, {kind = "terminal", session_id = 7}, {kind = "editor", buffer_id = 3}}}
        local bid = L.open_link({kind = "file", path = "/proj/a.lua", line = 9, col = 2}, "local", 7)
        eq(bid, 42); eq(M_.jumps[1][1], "/proj/a.lua"); eq(M_.jumps[1][2], 9)
        eq(#M_.splits, 0); eq(M_.tab_updates[1].id, 5)
        eq(M_.tab_updates[1].spec.nodes[3].buffer_id, 42); eq(M_.tab_updates[1].spec.active_leaf, 3)
    end)

    test("open: file link splits an editor beside a lone terminal", function()
        local L = fresh()
        M_.files = {["/proj/a.lua"] = true}
        M_.tab = {id = 6, nodes = {{kind = "terminal", session_id = 7}}}
        L.open_link({kind = "file", path = "/proj/a.lua", line = 1, col = 1}, "local", 7)
        eq(#M_.splits, 1); eq(M_.splits[1].idx, 1); eq(M_.splits[1].vertical, true)
        eq(M_.splits[1].desc.kind, "editor"); eq(M_.splits[1].desc.buffer_id, 42)
    end)

    test("open: placement errors fall back to a plain jump", function()
        local L = fresh()
        M_.files = {["/proj/a.lua"] = true}
        M_.helpers["navigation.lua"] = {active = function() error("no layout") end}
        eq(L.open_link({kind = "file", path = "/proj/a.lua", line = 2, col = 1}, "local", 7), 42)
        eq(#M_.jumps, 1)
    end)

    test("open: clicking a link through draw opens it", function()
        local L = fresh()
        M_.files = {["/proj/x.lua"] = true}
        M_.rows = {row(0, "x.lua:5")}
        M_.tab = nil
        local s = {}
        mount(L, s)
        M_.mouse = {x = 100 + 2 * 10, y = 50 + 5}
        M_.click = {x = M_.mouse.x, y = M_.mouse.y}
        mount(L, s)
        eq(M_.jumps[1][1], "/proj/x.lua"); eq(M_.jumps[1][2], 5)
        eq(M_.cursor, "pointer")
    end)

    -- OSC-133 blocks -----------------------------------------------------
    local BLOCKS = {
        {command_row_hint = 0, complete = true, has_exit_code = true, exit_code = 0},
        {command_row_hint = 4, complete = true, has_exit_code = true, exit_code = 127, start_ms = 0, end_ms = 1500},
        {command_row_hint = -1, complete = true, has_exit_code = true, exit_code = 0},
        {command_row_hint = 7, complete = false, has_exit_code = false},
    }

    test("blocks: divider and badge geometry", function()
        local _, CB = fresh()
        local items = CB.layout(BLOCKS, {x = 100, y = 50, w = 800, h = 400, line = 20, scroll = 0,
            measure = function(t) return #t * 7 end})
        eq(#items, 3)
        eq(items[1].divider, nil, "no rule above the top row")
        eq(items[1].badge.text, "✓"); eq(items[1].badge.ok, true)
        eq(items[1].badge.x + items[1].badge.w, 900, "badge right-aligned")
        eq(items[2].divider.y, 50 + 4 * 20); eq(items[2].divider.x1, 100); eq(items[2].divider.x2, 900)
        eq(items[2].badge.text, "127 1.5s"); eq(items[2].badge.ok, false)
        eq(items[3].badge, nil, "running block has no exit badge")
        local shifted = CB.layout(BLOCKS, {x = 0, y = 0, w = 800, h = 100, line = 20, scroll = 2})
        eq(#shifted, 1, "rows pushed below the viewport are skipped"); eq(shifted[1].row, 2)
    end)

    test("blocks: draw uses theme divider and exit colours", function()
        local L, CB = fresh()
        side2._ui_theme = {divider = 0x11111111, running = 0x22222222, exited = 0x33333333, accent = 1, muted = 2,
            panel_bg = 3, chip_bg = 4, hover_bg = 5, text = 6, unread = 7}
        M_.blocks = BLOCKS
        M_.rows = {}
        local calls = mount(L, {})
        local found
        for _, l in ipairs(calls.line) do if l[6] == 0x11111111 and l[2] == 50 + 80 then found = true end end
        assert(found, "divider drawn with T.theme.divider")
        local texts = {}
        for _, t in ipairs(calls.text) do texts[t[3]] = t[4] end
        eq(texts["✓"], 0x22222222); eq(texts["127 1.5s"], 0x33333333)
        side2._ui_theme = nil
    end)

    test("blocks: copy buttons appear on gutter hover and copy text", function()
        local L = fresh()
        M_.blocks = {{command_row_hint = 1, complete = true, has_exit_code = true, exit_code = 0},
                     {command_row_hint = 4, complete = false, has_exit_code = false}}
        M_.rows = {row(0, "old"), row(1, "user@host:~/p$ make -j8"), row(2, "built a"), row(3, "built b"), row(4, "user@host:~/p$ ")}
        local s = {}
        local calls = mount(L, s)
        for _, t in ipairs(calls.text) do assert(t[3] ~= "Copy Cmd", "buttons hidden when idle") end
        M_.mouse = {x = 100 + 790, y = 50 + 25}
        calls = mount(L, s)
        local btn = {}
        for _, t in ipairs(calls.text) do btn[t[3]] = t end
        assert(btn["Copy Cmd"] and btn["Copy Out"], "buttons shown on hover")
        M_.click = {x = btn["Copy Out"][1] + 2, y = 50 + 25}
        mount(L, s)
        eq(M_.clipboard, "built a\nbuilt b")
        M_.click = {x = btn["Copy Cmd"][1] + 2, y = 50 + 25}
        mount(L, s)
        eq(M_.clipboard, "make -j8")
    end)

    test("blocks: command text strips common prompts", function()
        local _, CB = fresh()
        eq(CB.command_text("user@host:~/p$ make -j8  "), "make -j8")
        eq(CB.command_text("root@box:/# apt update"), "apt update")
        eq(CB.command_text("❯ git status"), "git status")
        eq(CB.command_text("~/src λ cargo test"), "cargo test")
        eq(CB.command_text("% ls -la"), "ls -la")
    end)

    test("blocks: output extraction and copy_last_output", function()
        local L, CB = fresh()
        local grid = {[0] = "$ ls", "a", "b  ", "", "$ false", "$ "}
        local blocks = {{command_row_hint = 0, complete = true}, {command_row_hint = 4, complete = true},
                        {command_row_hint = 5, complete = false}}
        eq(CB.output_text(grid, blocks, 1, 20), "a\nb")
        eq(CB.output_text(grid, blocks, 2, 20), "")
        eq(CB.last_completed(blocks), 2)
        -- copy_last_output reads the mounted state for the focused session
        M_.blocks = {{command_row_hint = 0, complete = true, has_exit_code = true, exit_code = 0},
                     {command_row_hint = 3, complete = false, has_exit_code = false}}
        M_.rows = {row(0, "$ seq 2"), row(1, "1"), row(2, "2"), row(3, "$ ")}
        mount(L, {})
        assert(M_.commands["terminal.copy_last_output"].run())
        eq(M_.clipboard, "1\n2")
        -- an empty output copies nothing and leaves a notice
        M_.clipboard = nil
        M_.blocks = {{command_row_hint = 0, complete = true, has_exit_code = true, exit_code = 1},
                     {command_row_hint = 1, complete = false, has_exit_code = false}}
        M_.rows = {row(0, "$ false"), row(1, "$ ")}
        mount(L, {}, 2)
        M_.commands["terminal.copy_last_output"].run()
        eq(M_.clipboard, nil); eq(CB.shared.notice.text, "Nothing to copy")
    end)

    test("blocks: prev/next scroll targets", function()
        local _, CB = fresh()
        local anchors = {10, 50, 90}
        eq(CB.scroll_target(anchors, 100, 30, -1), 50)   -- top 70 -> prompt at 50
        eq(CB.scroll_target(anchors, 100, 30, 1), 10)    -- -> prompt at 90
        eq(CB.scroll_target(anchors, 100, 95, -1), nil)  -- top 5: nothing earlier
        eq(CB.scroll_target({120}, 100, 0, 1), 0, "grid prompt clamps to bottom")
        eq(CB.scroll_target(anchors, 100, 0, 1), nil)
        local a = CB.anchors({{command_row_hint = 2}, {command_row_hint = -1}, {command_line = 40}}, 100)
        eq(#a, 2); eq(a[1], 40); eq(a[2], 102)
    end)

    test("blocks: jump uses a scroll binding when present, else notifies", function()
        local _, CB = fresh()
        M_.blocks = {{command_line = 30}, {command_line = 80}}
        M_.history_total = 100
        M_.info.scroll = 0
        assert(M_.commands["terminal.prev_command"].run())
        eq(CB.shared.notice.text:match("scroll binding") ~= nil, true)
        local got
        side2.terminal.scroll_to = function(sid, off) got = {sid, off} end
        assert(M_.commands["terminal.prev_command"].run())
        eq(got[1], 7); eq(got[2], 20)
        M_.info.scroll = 20
        assert(M_.commands["terminal.prev_command"].run())
        eq(got[2], 70)
        side2.terminal.scroll_to = nil
        local delta
        side2.terminal.scroll = function(_, d) delta = d end
        M_.info.scroll = 70
        assert(M_.commands["terminal.next_command"].run())
        eq(delta, 20 - 70)
        side2.terminal.scroll = nil
        M_.info.scroll = 0
    end)

    test("blocks: toggle hides overlays but keeps hints", function()
        local L = fresh()
        M_.files = {["/proj/x.lua"] = true}
        M_.rows = {row(0, "x.lua:1")}
        M_.blocks = BLOCKS
        local s = {}
        local on = mount(L, s)
        assert(#on.line > 0)
        M_.commands["terminal.toggle_overlays"].run()
        eq(side2._settings.terminal_overlays, false)
        local off = mount(L, s)
        eq(#off.line, 0)
        assert(M_.commands["terminal.open_link_hint"].run())
        assert(s.hint and #s.hint.targets == 1, "hints still available")
        M_.commands["terminal.toggle_overlays"].run()
        eq(side2._settings.terminal_overlays, true)
    end)

    -- Keyboard hints -------------------------------------------------------
    test("hints: labels are short, unique and prefix-free", function()
        local L = fresh()
        local l3 = L.hint_labels(3)
        eq(table.concat(l3, ","), "a,s,d")
        eq(#L.hint_labels(17), 17)
        for _, n in ipairs({18, 40, 289}) do
            local labels, seen = L.hint_labels(n), {}
            eq(#labels, n)
            for _, a in ipairs(labels) do
                assert(not seen[a], "duplicate " .. a); seen[a] = true
                for _, b in ipairs(labels) do
                    if a ~= b then assert(b:sub(1, #a) ~= a, a .. " prefixes " .. b) end
                end
            end
        end
        eq(#L.hint_labels(400), 289)
    end)

    local function hint_setup(n)
        local L = fresh()
        M_.rows = {}
        for i = 1, n do
            local p = "/proj/f" .. i .. ".lua"
            M_.files[p] = true
            M_.rows[#M_.rows + 1] = row(i - 1, "f" .. i .. ".lua:" .. i)
        end
        local s = {}
        mount(L, s)
        return L, s
    end

    test("hints: Space f l command opens the hinted link and exits", function()
        local L, s = hint_setup(3)
        local spec = M_.commands["terminal.open_link_hint"]
        eq(spec.shortcut, "Space f l"); eq(spec.when, "terminal")
        assert(spec.run())
        assert(s.hint, "hint mode on")
        local d, calls = recorder()
        L.draw_hints(s, d, RECT, M_.info)
        local labels = {}
        for _, t in ipairs(calls.text) do labels[t[3]] = {t[1], t[2]} end
        eq(labels["s"][2], 50 + 20, "badge on second row")
        assert(L.on_event(s, {kind = "key", key = "S"}))
        eq(s.hint, nil, "hint mode exits")
        eq(M_.jumps[1][1], "/proj/f2.lua"); eq(M_.jumps[1][2], 2)
        assert(L.on_event(s, {kind = "text", key = "s"}), "companion text swallowed")
        eq(L.on_event(s, {kind = "text", key = "x"}), false, "later typing reaches the terminal")
    end)

    test("hints: Escape cancels without opening", function()
        local L, s = hint_setup(2)
        assert(L.activate_hint_mode(s))
        assert(L.on_event(s, {kind = "text", key = "q"}), "stray text swallowed in hint mode")
        assert(L.on_event(s, {kind = "key", key = "Escape"}))
        eq(s.hint, nil); eq(#M_.jumps, 0)
        eq(L.on_event(s, {kind = "key", key = "A"}), false, "keys pass through after cancel")
        assert(L.activate_hint_mode(s))
        eq(L.on_event(s, {kind = "down", x = 1, y = 1}), false, "click is not swallowed")
        eq(s.hint, nil, "click cancels hint mode")
    end)

    test("hints: two-letter labels accumulate a prefix", function()
        local L, s = hint_setup(20)
        assert(L.activate_hint_mode(s))
        local target
        for _, t in ipairs(s.hint.targets) do if #t.label == 2 then target = t end end
        assert(target, "needs a two-letter label")
        L.on_event(s, {kind = "key", key = target.label:sub(1, 1)})
        assert(s.hint and s.hint.prefix == target.label:sub(1, 1))
        L.on_event(s, {kind = "key", key = "z"})  -- not in the alphabet: ignored
        eq(s.hint.prefix, target.label:sub(1, 1))
        L.on_event(s, {kind = "key", key = target.label:sub(2, 2)})
        eq(s.hint, nil)
        eq(M_.jumps[1][1], target.link.path)
    end)

    test("hints: URL target launches xdg-open in the background", function()
        local L = fresh()
        M_.rows = {row(0, "see https://side2.dev/docs")}
        local s = {}
        mount(L, s)
        L.spawn = function(cmd) M_.spawned[#M_.spawned + 1] = cmd end
        assert(L.activate_hint_mode(s))
        L.on_event(s, {kind = "key", key = "a"})
        eq(M_.spawned[1], "xdg-open 'https://side2.dev/docs' >/dev/null 2>&1 &")
    end)

    test("hints: no links shows a notice instead of a mode", function()
        local L, CB = fresh()
        M_.rows = {row(0, "nothing here")}
        local s = {}
        mount(L, s)
        eq(L.activate_hint_mode(s), false); eq(s.hint, nil)
        eq(CB.shared.notice.text, "No links on screen")
    end)

    test("overlay: blocks RPC failure does not throw and recovers after backoff", function()
        local L = fresh()
        M_.rows = {row(0, "see https://side2.dev/docs")}
        local orig_blocks = side2.terminal.blocks
        local failing = true
        side2.terminal.blocks = function()
            if failing then error("holder write failed") end
            return M_.blocks, M_.cwd
        end
        local s = {}
        mount(L, s, 1)
        eq(#s.blocks, 0)
        eq(#s.links, 1, "visible lines still scanned when blocks RPC fails")
        assert(s.retry_at ~= nil, "scheduled backoff retry")

        -- Once blocks RPC recovers and backoff elapses, blocks repopulate cleanly.
        failing = false
        M_.blocks = {{start_gen = 1, end_gen = 2, complete = true, has_exit_code = true, exit_code = 0, command_row_hint = 0}}
        M_.now = M_.now + 1000
        mount(L, s, 1)
        eq(#s.blocks, 1, "blocks recovered after transient holder error")
        eq(s.retry_at, nil)
        side2.terminal.blocks = orig_blocks
    end)

    print(("terminal_overlays: %d passed, %d failed"):format(passed, failed))
    os.exit(failed == 0 and 0 or 1)
end

local input=dofile(os.getenv("SIDE2_ROOT").."/tests/sdl_input.lua")
local api,term=side2.state,side2.terminal
-- Exercise the pane modules with disposable state and no real remote host.
local function check_modules()
    local links = dofile(SIDE2_UI_DIR.."/overlays/terminal_links.lua")
    local found = {}
    local sample = "δ daemon/mcp.cpp, (/var/home/swatson/side2-notes.md) main.c:2:9"
    links.scan(sample, function(path,line,col,first,after)
        found[#found+1]={path,line,col}
        assert(sample:sub(first,after-1):sub(1,#path)==path)
    end)
    assert(#found==3 and found[1][1]=="daemon/mcp.cpp" and found[1][2]==1)
    assert(found[2][1]=="/var/home/swatson/side2-notes.md" and found[3][3]==9)

    local search,jump,is_file=api.search,side2.editor.jump,side2.editor.is_file
    local called=false
    api.search=function(mode,name,dir)
        assert(mode=="files" and name=="remote.md" and dir=="/work")
        return {{label="older-remote.md",path="/work/older-remote.md"},
                {label="remote.md",path="/work/remote.md"}}
    end
    side2.editor.is_file=function() error("client stat of a remote path") end
    side2.editor.jump=function(path,line,col)
        called=true
        assert(path=="/work/remote.md" and line==4 and col==3)
    end
    links.open_link({path="/work/remote.md",line=4,col=3},"test-host")
    api.search,side2.editor.jump,side2.editor.is_file=search,jump,is_file
    assert(called)

    local gutter=dofile(SIDE2_UI_DIR.."/panes/diff_gutter.lua")
    local hs=gutter.diff("a\nb\nc\nd\ne\n","new\na\nB\nc\ne\n")
    assert(#hs==3 and hs[1].mark=="+" and hs[2].mark=="~" and hs[3].mark=="-")
    assert(hs[1].b==1 and hs[2].b==3 and hs[3].b==5)
    assert(#gutter.diff("a\n","a\n")==0 and gutter.diff("a","a\n")[1].mark=="~")

    local stub_info, snapshot, hit=api.info,side2.editor.snapshot,side2.ui.hit
    local info={buffer=17,path="",host="local",revision=1,dirty=false,line=16}
    api.info=function() return info end
    side2.editor.snapshot=function() return info.dirty and "second" or "first" end
    side2.ui.hit=function() return {clicked=true} end
    local labels={}
    local function noop() end
    local draw={rect=noop,push_clip=noop,pop_clip=noop,text=function(_,_,t) labels[t]=true end}
    local state,rect={},{x=0,y=0,w=128,h=64}
    gutter.draw(state,draw,rect,17,0)
    info.revision, info.dirty=2,true
    gutter.draw(state,draw,rect,17,0)
    assert(labels["~"] and labels["- first"] and labels["+ second"])
    gutter.draw(state,draw,rect,17,0)
    assert(state.open==nil,"click toggles preview closed")
    api.info,side2.editor.snapshot,side2.ui.hit=stub_info,snapshot,hit
end

return {
 init=function(s) check_modules(); s.ids=api.sessions(); table.sort(s.ids); s.id=api.terminal(s.ids[1]);api.buffer();api.focus("terminal") end,
 draw=function(s,w,h,id)
    local r={x=0,y=0,w=w,h=h}
    side2.draw.terminal(s.id,0,0,w,h)
    local summaries = {}
    for _, summary in ipairs(api.summaries()) do summaries[summary.id] = summary end
    local info = api.info()
    for i = 2, 3 do
        local sid = s.ids[i]
        local narrow = {x = w - 12, y = (i-2)*32, w = 12, h = 30}
        local pane, error = side2.ui.mount("links"..i,narrow,SIDE2_UI_DIR.."/overlays/terminal_links.lua",
                                            sid,summaries[sid],info)
        assert(not error,error)
        assert(pane.links[1].path == os.getenv("SIDE2_GATE_DIR").."/pane"..i..".lua")
        assert(pane.gen == summaries[sid].generation and pane.session == sid)
    end
    local p,err=side2.ui.mount("links",r,SIDE2_UI_DIR.."/overlays/terminal_links.lua",s.id,summaries[s.id],info)
    assert(not err,err)
    for _,cid in ipairs({"terminal.open_link_hint","terminal.prev_command","terminal.next_command",
                         "terminal.copy_last_output","terminal.toggle_overlays"}) do
        assert(side2.commands.get(cid),"missing command "..cid)
    end
    if not s.clicked then
        local seen={}
        for _,b in ipairs(term.blocks(s.id)) do
            if b.complete and b.has_exit_code then seen[b.exit_code]=b.command_row_hint end
        end
        assert(seen[0] and seen[0]>=0 and seen[2] and seen[2]>=0,"missing OSC anchors")
        local history,total=term.scrollback(s.id,0,2)
        assert(total>1 and #history==2,"bounded scrollback")
        local link=assert(p.links[1],"missing file link")
        assert(link.path==os.getenv("SIDE2_GATE_DIR").."/note.lua" and link.line==3 and link.col==5)
        local i=api.info()
        input.click(id,(link.left+1)*i.cell,(link.y+0.5)*i.line,w,h)
        s.clicked=true
    elseif not s.done then
        local i=api.info()
        assert(i.focus=="editor" and i.path==os.getenv("SIDE2_GATE_DIR").."/note.lua" and i.cursor==14,"UTF-8 jump")
        print("OSC exits 0/2, row anchors, bounded scrollback and clickable UTF-8 byte 14 verified")
        s.done=true
    end
 end
}
