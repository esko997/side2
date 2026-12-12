-- Semantic terminal overlays: clickable URLs and file:line links, keyboard
-- link hints, and (via command_blocks.lua) OSC-133 command blocks.
--
-- Mounted per terminal leaf by init.lua (ui.mount "terminal_links_<idx>").
-- Mounted panes receive key/text events before native terminal input, so
-- link-hint mode works without any init.lua hook.
--
-- Columns come from row.columns (byte offset -> cell column), so links stay
-- aligned on lines with multibyte UTF-8 text.
local M = {}

local function load_blocks()
    local path = SIDE2_UI_DIR .. "/overlays/command_blocks.lua"
    if side2.ui and side2.ui.load then
        local ok, mod = pcall(side2.ui.load, path)
        if ok and mod then return mod end
    end
    return dofile(path)
end
local CB = load_blocks()
M.blocks = CB
local SHARED = CB.shared

---------------------------------------------------------------------------
-- Detection (pure)
---------------------------------------------------------------------------

local URL_START = {"https://", "http://", "file://"}
local URL_STOP = "[%s<>\"`{}|\\^]"

local function count(s, ch)
    return select(2, s:gsub("%" .. ch, ""))
end

-- Trim trailing punctuation, keeping a closing bracket that balances one
-- inside the URL (Wikipedia-style "Foo_(bar)").
function M.trim_url(url)
    while #url > 0 do
        local last = url:sub(-1)
        if last:match("[%.,;:!%?'\"]") then
            url = url:sub(1, -2)
        elseif last == ")" and count(url, "(") < count(url, ")") then
            url = url:sub(1, -2)
        elseif last == "]" and count(url, "[") < count(url, "]") then
            url = url:sub(1, -2)
        else
            break
        end
    end
    return url
end

local function url_decode(s)
    return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- file:///abs/path#L12-L20, file://localhost/abs/path#L3C7
function M.parse_file_url(url)
    local rest = url:match("^file://(.*)$")
    if not rest then return nil end
    rest = rest:gsub("^localhost/", "/")
    if rest:sub(1, 1) ~= "/" then return nil end
    local path, frag = rest:match("^([^#]*)#?(.*)$")
    local line = tonumber(frag:match("^L(%d+)")) or 1
    local col = tonumber(frag:match("^L%d+C(%d+)")) or 1
    path = url_decode(path)
    if path == "" or path:sub(-1) == "/" then return nil end
    return path, line, col
end

local function find_urls(text)
    local out = {}
    local pos = 1
    while pos <= #text do
        local best, scheme
        for _, s in ipairs(URL_START) do
            local a = text:find(s, pos, true)
            if a and (not best or a < best) then best, scheme = a, s end
        end
        if not best then break end
        local stop = text:find(URL_STOP, best)
        local raw = text:sub(best, (stop or #text + 1) - 1)
        local url = M.trim_url(raw)
        if #url > #scheme then
            local item = {kind = "url", url = url, first = best, after = best + #url}
            if scheme == "file://" then
                local path, line, col = M.parse_file_url(url)
                if path then
                    item.kind, item.path, item.line, item.col = "file", path, line, col
                    out[#out + 1] = item
                end
            else
                out[#out + 1] = item
            end
        end
        pos = best + math.max(#raw, 1)
    end
    return out
end

local function looks_like_file(path)
    return path:find("/", 1, true) or path:match("%.[%w_+-]+$") or path == "Makefile"
end

-- Keep terminal cell coordinates separate from UTF-8 byte offsets.
-- visit(path, line, col, first, after) for plain path / path:line[:col] tokens.
local function scan_tokens(text, visit, from, to)
    local pos = from or 1
    local limit = to or #text
    while true do
        local a, b = text:find([=[[^%s%[%]()<>"'={},;]+]=], pos)
        if not a or a > limit then break end
        b = math.min(b, limit)
        pos = b + 1
        local token = text:sub(a, b):gsub("[.:!?]+$", "")
        local path, line, col = token:match("^([^:]+):(%d+):(%d+)$")
        if not path then path, line = token:match("^([^:]+):(%d+)$") end
        if not path and not token:find(":", 1, true) and looks_like_file(token) then
            path = token
        end
        if path and path:sub(-1) ~= "/" then
            visit(path, tonumber(line) or 1, tonumber(col) or 1, a, a + #token)
        end
    end
end

-- All links in one row of text: URLs, file:// URLs, compiler diagnostics and
-- plain paths. Each item: {kind, url?, path?, line, col, first, after}
-- (byte offsets, `after` exclusive), sorted by position.
function M.extract(text)
    local items = find_urls(text)
    local taken = {}
    for _, it in ipairs(items) do taken[#taken + 1] = {it.first, it.after} end
    local function free(a, b)
        for _, t in ipairs(taken) do
            if a < t[2] and b > t[1] then return false end
        end
        return true
    end
    local function add(path, line, col, a, b)
        if free(a, b) then
            items[#items + 1] = {kind = "file", path = path, line = line, col = col or 1, first = a, after = b}
            taken[#taken + 1] = {a, b}
        end
    end
    -- Python: File "path", line 42
    for a, path, b, line in text:gmatch('File "()([^"]+)()", line (%d+)') do
        add(path, tonumber(line), 1, a, b)
    end
    -- MSVC / CMake / some clang modes: path(42) or path(42,7) or path(42:7)
    local pos = 1
    while true do
        local a, b, path, line, col = text:find("([%w_%./~+%-]+)%((%d+)[,:]?(%d*)%)", pos)
        if not a then break end
        pos = b + 1
        if looks_like_file(path) and path:match("%.[%w_+-]+$") then
            add(path, tonumber(line), tonumber(col) or 1, a, b + 1)
        end
    end
    -- path:line:col, path:line, Rust "--> src/main.rs:12:5", bare paths
    scan_tokens(text, function(path, line, col, a, b)
        if free(a, b) and not path:find("://", 1, true) then add(path, line, col, a, b) end
    end)
    table.sort(items, function(x, y) return x.first < y.first end)
    return items
end

-- Back-compatible file-only scanner used by older callers and the gate.
function M.scan(text, visit)
    for _, it in ipairs(M.extract(text)) do
        if it.kind == "file" and not it.url then
            visit(it.path, it.line, it.col, it.first, it.after)
        end
    end
end

-- Candidate absolute paths for a (possibly relative) path, most likely first.
function M.candidates(path, cwd, space_cwd)
    if path:sub(1, 1) == "/" then return {path} end
    if path:sub(1, 2) == "~/" and os.getenv("HOME") then return {os.getenv("HOME") .. path:sub(2)} end
    local out, seen = {}, {}
    for _, base in ipairs({cwd or "", space_cwd or ""}) do
        if base ~= "" then
            local p = (base:gsub("/+$", "")) .. "/" .. path:gsub("^%./", "")
            if not seen[p] then seen[p] = true; out[#out + 1] = p end
        end
    end
    if #out == 0 then out[1] = path end
    return out
end

-- Resolve against OSC-7 cwd first, then the Space's cwd. is_file may be nil
-- (remote hosts are resolved on click instead of stat-ing every frame).
function M.resolve(path, cwd, space_cwd, is_file)
    local cands = M.candidates(path, cwd, space_cwd)
    if not is_file then return cands[1] end
    for _, p in ipairs(cands) do
        if is_file(p) then return p end
    end
    return nil
end

function M.space_cwd()
    local ok, cwd = pcall(function()
        local ws = side2.spaces.state()
        for _, sp in ipairs(ws.spaces or {}) do
            if sp.id == ws.active_space_id then return sp.cwd end
        end
    end)
    return ok and cwd or nil
end

---------------------------------------------------------------------------
-- Opening links
---------------------------------------------------------------------------

-- Commands run through the shell; tests replace M.spawn.
M.spawn = function(cmd) return os.execute(cmd) end

-- Strict whitelist, then single-quote. A quote inside the URL is
-- percent-encoded rather than escaped, so the shell word never closes early.
function M.shell_url(url)
    if not url:match("^https?://") then return nil end
    url = url:gsub("'", "%%27")
    if not url:match("^[%w%-%._~:/%?#%[%]@!&%(%)%*%+,;=%%]+$") then return nil end
    return "'" .. url .. "'"
end

function M.open_url(url)
    local quoted = M.shell_url(url)
    if not quoted then return false end
    -- Backgrounded with output discarded: drawing never waits on the browser.
    M.spawn("xdg-open " .. quoted .. " >/dev/null 2>&1 &")
    return true
end

-- Show the file in an editor leaf next to the terminal instead of leaving
-- focus on an editor nobody can see: reuse an editor leaf in the active tab,
-- else split one off the terminal's leaf. Any failure leaves the plain jump.
function M.place_editor(sid, bid)
    local nav = side2.ui.load("navigation.lua")
    local templates = side2.ui.load("templates.lua")
    local _, _, tab = nav.active()
    if not (tab and tab.nodes) then return false end
    local editor_idx, term_idx
    for i, n in ipairs(tab.nodes) do
        if not n.is_split then
            if n.kind == "editor" and not editor_idx then editor_idx = i end
            if n.kind == "terminal" and n.session_id == sid then term_idx = i end
        end
    end
    if not term_idx then return false end
    if editor_idx then
        local nodes = templates.copy_nodes(tab.nodes)
        nodes[editor_idx].buffer_id = bid
        side2.spaces.tab_update(tab.id, templates.layout(tab, nodes, editor_idx))
        return true
    end
    -- An entity descriptor reuses the jumped buffer instead of creating one.
    return templates.split_leaf(tab, term_idx, true, {is_split = false, kind = "editor", buffer_id = bid}) and true or false
end

function M.show_in_editor(path, line, col, sid)
    local bid = side2.editor.jump(path, line, col)
    if bid and sid and side2.ui and side2.ui.load then pcall(M.place_editor, sid, bid) end
    return bid
end

local function open_link(link, host, sid)
    if link.kind == "url" then return M.open_url(link.url) end
    if host ~= "local" then
        -- Search only on click: indexing directories on every terminal frame
        -- would stall drawing over SSH. Compare the direct child exactly.
        local dir, name = link.path:match("^(.*)/([^/]+)$")
        if dir == "" then dir = "/" end
        name = name or link.path
        for _, item in ipairs(side2.state.search("files", name, dir or ".") or {}) do
            if item.label == name then
                return M.show_in_editor(item.path, link.line, link.col, sid)
            end
        end
        return
    end
    if side2.editor.is_file(link.path) then
        return M.show_in_editor(link.path, link.line, link.col, sid)
    end
end
M.open_link = open_link

---------------------------------------------------------------------------
-- Collection
---------------------------------------------------------------------------

local function collect(s, sid, host, space_cwd)
    s.links = {}
    local ok_b, blocks, cwd = pcall(side2.terminal.blocks, sid)
    s.blocks = (ok_b and blocks) or {}
    s.cwd = (ok_b and cwd) or ""
    local ok_l, lines = pcall(side2.terminal.visible_lines, sid)
    s.lines = (ok_l and lines) or {}
    local is_file = host == "local" and side2.editor.is_file or nil
    for _, row in ipairs(s.lines) do
        for _, it in ipairs(M.extract(row.text)) do
            local link
            if it.kind == "url" then
                link = {kind = "url", url = it.url}
            else
                local path = M.resolve(it.path, s.cwd, space_cwd, is_file)
                if path then link = {kind = "file", path = path, line = it.line, col = it.col} end
            end
            if link then
                link.y, link.left, link.right = row.y, row.columns[it.first], row.columns[it.after]
                if link.left and link.right then s.links[#s.links + 1] = link end
            end
        end
    end
    return ok_b and ok_l
end
M.collect = collect

---------------------------------------------------------------------------
-- Keyboard link hints
---------------------------------------------------------------------------

M.alphabet = "asdfjklghqweruiop"

-- Prefix-free labels: as many single letters as fit, then two-letter labels.
function M.hint_labels(n)
    local A = #M.alphabet
    n = math.min(n, A * A)
    local singles = n <= A and n or math.max(0, math.floor((A * A - n) / (A - 1)))
    local out = {}
    for i = 1, singles do out[#out + 1] = M.alphabet:sub(i, i) end
    for p = singles + 1, A do
        for q = 1, A do
            if #out >= n then return out end
            out[#out + 1] = M.alphabet:sub(p, p) .. M.alphabet:sub(q, q)
        end
    end
    return out
end

function M.visible_links(s)
    local out = {}
    for _, link in ipairs(s.links or {}) do
        if (not s.rows or link.y < s.rows) and (not s.cols or link.left < s.cols) then
            out[#out + 1] = link
        end
    end
    return out
end

function M.activate_hint_mode(s)
    local links = M.visible_links(s)
    if #links == 0 then
        s.hint = nil
        if s.session then CB.notify(s.session, "No links on screen", 1500) end
        return false
    end
    local labels = M.hint_labels(#links)
    local targets = {}
    for i, label in ipairs(labels) do targets[i] = {label = label, link = links[i]} end
    s.hint = {prefix = "", targets = targets}
    return true
end

function M.cancel_hint_mode(s)
    s.hint = nil
end

local function activate(s, link)
    local ok, opened = pcall(open_link, link, s.host or "local", s.session)
    s.unavailable = (not ok or not opened) and link or nil
    return ok and opened
end
M.activate = activate

-- Returns true when the event was consumed.
function M.on_event(s, ev)
    if ev.kind ~= "key" and ev.kind ~= "text" then
        -- A click elsewhere cancels hint mode but still reaches its target.
        if ev.kind == "down" then s.hint = nil end
        return false
    end
    -- SDL sends a text event after the key that closed hint mode.
    if ev.kind == "text" and s.companion then s.companion = nil; return true end
    if ev.kind == "key" then s.companion = nil end
    local hint = s.hint
    if not hint then return false end
    if ev.kind == "text" then return true end
    local key = (ev.key or ""):lower()
    if key == "escape" then s.hint = nil; return true end
    if key == "backspace" then hint.prefix = hint.prefix:sub(1, -2); return true end
    if ev.ctrl or ev.alt or ev.super then return true end
    if #key == 1 then
        s.companion = key
        local prefix = hint.prefix .. key
        local partial = false
        for _, t in ipairs(hint.targets) do
            if t.label == prefix then
                s.hint = nil
                activate(s, t.link)
                return true
            end
            if t.label:sub(1, #prefix) == prefix then partial = true end
        end
        if partial then hint.prefix = prefix end
    end
    return true
end

function M.draw_hints(s, d, r, info)
    if not s.hint then return end
    local th = CB.theme()
    d.rect(r.x, r.y, r.w, r.h, CB.alpha(th.panel_bg, 0x40))
    for _, t in ipairs(s.hint.targets) do
        local prefix = s.hint.prefix
        if t.label:sub(1, #prefix) == prefix then
            local x, y = r.x + t.link.left * info.cell, r.y + t.link.y * info.line
            local w = d.measure_text(t.label) + 8
            d.rect(x - 1, y + 1, w, info.line - 2, th.accent, 3)
            d.text(x + 3, y, t.label, th.panel_bg)
            if #prefix > 0 then
                d.text(x + 3, y, prefix, CB.alpha(th.panel_bg, 0x80))
            end
        end
    end
end

---------------------------------------------------------------------------
-- Registration
---------------------------------------------------------------------------

function M.open_hint_for_focused()
    local info = side2.state.info()
    local s = SHARED.states[info.session]
    if not s then return false end
    for _, other in pairs(SHARED.states) do other.hint = nil end
    M.activate_hint_mode(s)
    return true
end

function M.register()
    local C = side2.commands
    if not (C and C.register) then return false end
    C.register("terminal.open_link_hint", {
        title = "Terminal: Open Link by Hint", category = "Terminal", when = "terminal",
        shortcut = "Space f l",
        run = function() return M.open_hint_for_focused() end,
    })
    CB.register()
    return true
end
pcall(M.register)

---------------------------------------------------------------------------
-- Pane
---------------------------------------------------------------------------

local function draw_links(s, d, r, sid, info)
    local th = CB.theme()
    for _, link in ipairs(s.links) do
        local x, y = r.x + link.left * info.cell, r.y + link.y * info.line
        local width = math.min(r.x + r.w - x, (link.right - link.left) * info.cell)
        local height = math.min(info.line, r.y + r.h - y)
        if width > 0 and height > 0 then
            local key = link.url or (link.path .. ":" .. link.line .. ":" .. link.col)
            local hit = side2.ui.hit(key .. ":" .. link.y .. ":" .. link.left .. ":" .. sid, x, y, width, height)
            local color = link.kind == "url" and th.unread or th.accent
            local uy = y + info.line - 2
            if hit.hovered then
                d.rect(x, y, width, height, CB.alpha(color, 0x22))
                if side2.ui.set_cursor then side2.ui.set_cursor("pointer") end
            end
            if uy < r.y + r.h then
                d.line(x, uy, x + width, uy, 1, hit.hovered and color or CB.alpha(color, 0x48))
            end
            if hit.clicked then activate(s, link) end
            if hit.hovered and s.unavailable == link then
                d.text(x, y, link.kind == "url" and "Cannot open URL" or "File unavailable", th.exited)
            end
        end
    end
end

local function draw_notice(s, d, r, sid)
    local n = SHARED.notice
    if not n or n.sid ~= sid then return end
    if CB.now() > n.until_ms then SHARED.notice = nil; return end
    local th = CB.theme()
    local w, lh = d.measure_text(n.text)
    lh = lh or 16
    local x, y = r.x + r.w - w - 20, r.y + r.h - lh - 14
    d.rect(x, y, w + 14, lh + 6, th.panel_bg, 5)
    d.text(x + 7, y + 3, n.text, th.text)
end

M.on_reload = function(s) s.gen = nil end

M.draw = function(s, d, r, sid, summary, info)
    if not summary then s.gen = nil; return end
    SHARED.states[sid] = s
    local scroll = sid == info.session and info.scroll or 0
    local retry_due = s.retry_at ~= nil and CB.now() >= s.retry_at
    if s.host ~= info.host or s.session ~= sid or s.gen ~= summary.generation or s.scroll ~= scroll or retry_due then
        local ok = collect(s, sid, info.host, M.space_cwd())
        s.host, s.session, s.gen, s.scroll = info.host, sid, summary.generation, scroll
        if ok then s.retry_at = nil else s.retry_at = CB.now() + 1000 end
        if s.hint then M.activate_hint_mode(s) end
    end
    s.rows = math.floor(r.h / info.line)
    s.cols = math.floor(r.w / info.cell)
    if CB.enabled() then
        draw_links(s, d, r, sid, info)
        CB.draw(s, d, r, sid, info, scroll)
    end
    M.draw_hints(s, d, r, info)
    draw_notice(s, d, r, sid)
end

return M
