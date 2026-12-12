-- Polished chat view for native agent harnesses (Claude Code, Codex, Antigravity).
--
-- Renders a transcript-backed conversation over a harness terminal leaf instead
-- of the raw PTY. The agent keeps running in its terminal; this view only reads
-- the transcript the CLI writes (lua/ui/harness_transcript.lua) and types into
-- the PTY when you submit from the composer. Alt+V (harness.toggle_view, chords
-- `Space f v` / `Alt+Space v`) or the Chat / Terminal pill switch views.
--
-- Integration (lua/ui/init.lua, terminal branch of draw_split_tree):
--
--     local HV = ui.load("panes/harness_view.lua")
--     if HV.is_active(sid, node, summaries[sid]) then
--         HV.draw_leaf(s, d, r, sid, node, summaries[sid], info)   -- chat view, returns true
--     else
--         d.terminal(...); ui.mount("terminal_links_" .. node_idx, ...)
--         HV.draw_leaf(s, d, r, sid, node, summaries[sid], info)   -- "Chat" pill, returns false
--     end
--
-- and once at startup / reload: HV.register(s). M.on_event(s, ev) is an optional
-- root-level hook (Alt+V fallback when no command registry exists).
--
-- Remote hosts and shell-launched agents: when the daemon offers
-- side2.state.transcript_find / transcript_tail, transcripts are located and
-- streamed through it (local or over SSH), so the view works on remote hosts
-- too; agents typed into a plain shell are recognized from agent status /
-- title cues or found on demand when you press Alt+V. The toggle never does
-- nothing silently: undetected panes get an inline notice with an agent picker.
--
-- This file is both a helper module (ui.load) and the mounted pane (ui.mount):
-- mounted pane states carry `_hv = true`, and everything shared lives in
-- side2._harness_ui so both instances (and reloads) see the same views.

local d = side2.draw
local ui = side2.ui
local T = ui.load("toolkit.lua")
local HT = ui.load("harness_transcript.lua")

local M = {}

local SELF_PATH = (SIDE2_UI_DIR or "lua/ui") .. "/panes/harness_view.lua"
local POLL_MS = 300          -- local transcript polls
local REMOTE_IDLE_MS = 350   -- daemon (transcript_tail) polls while the agent is idle
local REMOTE_BUSY_MS = 150   -- ... while it is working or catching up
local RERESOLVE_S = 5
local REMOTE_RERESOLVE_S = 10

local shared = side2._harness_ui or {}
side2._harness_ui = shared
shared.views = shared.views or {}       -- sid -> {mode = "chat" | "raw"}
shared.readers = shared.readers or {}   -- sid -> {key, harness, path, how, reader, tried}
shared.overrides = shared.overrides or {} -- sid -> transcript path (tests / manual)
shared.seen = shared.seen or {}         -- sids drawn since the last poll tick
shared.pill_rects = shared.pill_rects or {} -- sid -> raw-mode Chat/Terminal pill rect
shared.nodes = shared.nodes or {}       -- sid -> last drawn leaf node (toggle fallback)
shared.picked = shared.picked or {}     -- sid -> harness chosen in the inline picker
shared.found = shared.found or {}       -- sid -> last transcript_find result
shared.forced = shared.forced or {}     -- sid -> chat requested on an undetected pane
shared.titles = shared.titles or {}     -- sid -> tab title (cached once a second)
shared.clock = shared.clock or 0        -- virtual ms clock advanced by the poll loop
shared.gen = (shared.gen or 0) + 1      -- poll loops from older module loads stop
local GEN = shared.gen
shared.loop = false

---------------------------------------------------------------------------
-- small helpers
---------------------------------------------------------------------------
local function settings() return side2._settings or {} end

local function after(ms, fn)
    local a = (ui and ui.after) or (side2.system and side2.system.after)
    if a then a(ms, fn) else fn() end
end

local function now() return os.time() end

local function with_alpha(c, a)
    return math.floor(c / 256) * 256 + a
end

local function color(c)
    if type(c) == "string" then return T.theme[c] or T.theme.ink end
    return c
end

local function api_info()
    local ok, info = pcall(function() return side2.state.info() end)
    return ok and info or {}
end

local function status_of(sid)
    if side2.spaces and side2.spaces.status then
        local ok, st = pcall(side2.spaces.status, sid)
        if ok and type(st) == "table" then return st end
    end
    return {}
end

local function send_fn()
    if side2.spaces and side2.spaces.send then return side2.spaces.send end
    if side2.terminal and side2.terminal.send then return side2.terminal.send end
end

local function clipboard_get()
    local fns = {
        side2.editor and side2.editor.clipboard_get,
        side2.clipboard and side2.clipboard.get,
    }
    for _, fn in pairs(fns) do
        if type(fn) == "function" then
            local ok, v = pcall(fn)
            if ok and type(v) == "string" then return v end
        end
    end
    return ""
end

local function state_fn(name)
    local st = side2.state
    local f = st and st[name]
    return type(f) == "function" and f or nil
end

local function has_remote_tail() return state_fn("transcript_tail") ~= nil end

-- Status line feedback (keymap bar) + remembered for tests.
local function notify(msg)
    shared.last_notice = msg
    local km = ui.state and ui.state("keymap")
    if km then km.message = msg end
end
M.notify = notify

local function clipboard_set(text)
    if side2.clipboard and side2.clipboard.set then pcall(side2.clipboard.set, text) end
end

local function harness_color(h)
    if h == "claude" then return T.theme.attention
    elseif h == "codex" then return T.theme.unread
    elseif h == "agy" then return T.theme.recoverable end
    return T.theme.accent
end

local function short_id(id)
    if type(id) ~= "string" or id == "" then return "" end
    return #id > 8 and id:sub(1, 8) or id
end

---------------------------------------------------------------------------
-- view state / offer rules
---------------------------------------------------------------------------
local function host_name()
    local h = api_info().host
    return (type(h) == "string" and h ~= "") and h or "local"
end

local function view(sid, host)
    host = host or host_name()
    local key = host == "local" and sid or (host .. ":" .. sid)
    local v = shared.views[key]
    if not v then
        v = {mode = settings().harness_ui_default and "chat" or "raw"}
        shared.views[key] = v
    end
    return v
end

local function is_remote() return host_name() ~= "local" end
M.is_remote = is_remote

-- Tab titles by session id, refreshed at most once a second.
local function tab_title(sid)
    if not sid then return nil end
    local t = os.time()
    if shared.titles_at ~= t then
        shared.titles_at = t
        local titles = {}
        local ok, ws = pcall(function() return side2.spaces.state() end)
        if ok and type(ws) == "table" then
            for _, tab in ipairs(ws.tabs or {}) do
                for _, n in ipairs(tab.nodes or {}) do
                    if n.session_id and n.session_id ~= 0 and not titles[n.session_id] then
                        titles[n.session_id] = tab.title
                    end
                end
            end
        end
        shared.titles = titles
    end
    return shared.titles[sid]
end

local function term_title(sid)
    local f = side2.terminal and side2.terminal.title
    if type(f) ~= "function" or not sid then return nil end
    local ok, t = pcall(f, sid)
    return ok and type(t) == "string" and t or nil
end

-- Harness without the transcript_find fallback (stable cache key).
local function detect(node, summary, status, sid)
    sid = sid or (type(node) == "table" and node.session_id) or nil
    if sid and shared.picked[sid] then return shared.picked[sid] end
    local h = HT.detect_harness(node, summary)
    if h then return h end
    status = status or {}
    h = HT.canonical(status.agent_harness) or HT.canonical(status.harness)
    if h then return h end
    -- shell-launched agents: status detail / source and titles
    return HT.harness_from_text(status.agent_detail, status.detail, status.agent_source, status.source)
        or HT.harness_from_title(type(node) == "table" and node.title or nil, tab_title(sid), term_title(sid))
end

-- node.keep → picker choice → agent status → status / title cues → last
-- transcript_find result.
function M.harness_of(node, summary, status, sid)
    sid = sid or (type(node) == "table" and node.session_id) or nil
    local h = detect(node, summary, status, sid)
    if h then return h end
    local f = sid and shared.found[sid]
    return f and f.harness or nil
end

-- A live, plain terminal leaf (not an editor, tool pane or dead session).
local function eligible(node, summary)
    if type(node) ~= "table" or node.is_split or node.kind == "editor" then return false end
    if node.pane_name and node.pane_name ~= "" then return false end
    if summary and summary.alive == false then return false end
    return true
end

function M.should_offer(node, summary)
    if not eligible(node, summary) then return false end
    -- remote transcripts are only reachable through the daemon's transcript_tail
    if is_remote() and not has_remote_tail() then return false end
    local sid = node.session_id
    local st = (sid and sid ~= 0) and status_of(sid) or {}
    return M.harness_of(node, summary, st, sid) ~= nil
end

function M.is_active(sid, node, summary)
    if view(sid).mode ~= "chat" or not eligible(node, summary) then return false end
    return shared.forced[sid] == true or M.should_offer(node, summary)
end

-- Inline picker / manual choice.
function M.pick(sid, harness)
    harness = HT.canonical(harness)
    shared.picked[sid] = harness
    shared.readers[sid] = nil
    if harness then
        shared.forced[sid] = nil
        view(sid).mode = "chat"
    end
    return harness
end

function M.set_mode(sid, mode)
    view(sid).mode = mode == "chat" and "chat" or "raw"
    return view(sid).mode
end

function M.mode(sid) return view(sid).mode end

function M.toggle(sid)
    local v = view(sid)
    v.mode = v.mode == "chat" and "raw" or "chat"
    return v.mode
end

-- Test / manual hooks.
function M.set_override(sid, path) shared.overrides[sid] = path; shared.readers[sid] = nil end
function M.set_home(path) shared.home = path; shared.readers = {} end
M.shared = shared

---------------------------------------------------------------------------
-- transcript readers
---------------------------------------------------------------------------
local function ext_session_id(node, summary, status)
    local keep = node and node.keep or {}
    for _, v in ipairs({keep.external_session_id, summary and summary.external_session_id,
        status.external_session_id, status.agent_external_session_id}) do
        if type(v) == "string" and v ~= "" then return v end
    end
    return ""
end

local function leaf_cwd(node, summary)
    local keep = node and node.keep or {}
    if type(keep.cwd) == "string" and keep.cwd ~= "" then return keep.cwd end
    if summary and type(summary.cwd) == "string" and summary.cwd ~= "" then return summary.cwd end
    local ok, ws = pcall(function() return side2.spaces.state() end)
    if ok and ws then
        for _, sp in ipairs(ws.spaces or {}) do
            if sp.id == ws.active_space_id and sp.cwd and sp.cwd ~= "" then return sp.cwd end
        end
    end
    return (ui.cwd and ui.cwd()) or ""
end

-- side2.state.transcript_find(sid, harness, cwd, ext_id), remembered per sid.
local function find_transcript(sid, h, cwd, ext)
    local find = state_fn("transcript_find")
    if not find then return nil end
    local ok, res = pcall(find, sid, h or "", cwd or "", ext or "")
    if not ok or type(res) ~= "table" or type(res.path) ~= "string" or res.path == "" then return nil end
    local f = {
        path = res.path, harness = HT.canonical(res.harness) or HT.canonical(h),
        external_session_id = type(res.external_session_id) == "string" and res.external_session_id or "",
    }
    shared.found[sid] = f
    return f
end
M._find_transcript = find_transcript

local function remote_reader(h, path)
    return HT.new_reader(h, path, {
        transport = HT.remote_transport(state_fn("transcript_tail")),
        poll_bytes = HT.REMOTE_POLL_BYTES, remote = true,
    })
end

-- Returns the reader slot for a leaf, resolving / re-resolving its path.
-- Local host: the CLI's files on disk (HT.resolve_path), else transcript_find.
-- Remote host: transcript_find + transcript_tail through the daemon.
function M.reader_for(sid, node, summary)
    local status = status_of(sid)
    local hq = detect(node, summary, status, sid)
    local remote = is_remote()
    local can_find = state_fn("transcript_find") ~= nil
    if not hq and not can_find and not shared.found[sid] then return nil end
    if remote and not has_remote_tail() then return nil end
    local ext = ext_session_id(node, summary, status)
    local cwd = leaf_cwd(node, summary)
    local override = shared.overrides[sid]
    local key = table.concat({hq or "?", ext, cwd, override or "", host_name()}, "|")
    local rs = shared.readers[sid]
    if rs and rs.key == key then
        local every = remote and REMOTE_RERESOLVE_S or RERESOLVE_S
        local stale = (not rs.reader and now() - rs.tried >= 3)
            or ((rs.how == "cwd" or (rs.how == "find" and ext == "")) and now() - rs.tried >= every)
        if not stale then return rs end
    end
    local h, path, how, ext_found = hq, nil, nil, nil
    if override and override ~= "" then
        path, how = override, "override"
    elseif not remote and hq then
        path, how = HT.resolve_path(hq, {external_session_id = ext, cwd = cwd, home = shared.home})
    end
    if not path and can_find then
        local f = find_transcript(sid, hq, cwd, ext)
        if f then
            path, how, ext_found = f.path, "find", f.external_session_id
            h = h or f.harness
        end
    end
    if not h then
        local f = shared.found[sid]
        h = f and f.harness
    end
    if not h then
        rs = {key = key, tried = now(), cwd = cwd, ext = ext, remote = remote}
        shared.readers[sid] = rs
        return rs
    end
    if rs and rs.key == key and rs.path == path and rs.reader then
        rs.tried = now()
        return rs
    end
    rs = {key = key, harness = h, path = path, how = how, tried = now(), cwd = cwd, remote = remote,
        ext = (ext ~= "" and ext) or ext_found or ""}
    if path then
        if remote and how ~= "override" then
            rs.reader = remote_reader(h, path)
        else
            rs.reader = HT.new_reader(h, path)
        end
        rs.reader:poll()
        -- local file unreadable from this process (other user / sandbox): stream
        -- it through the daemon instead
        if rs.reader.missing and not rs.reader.remote and has_remote_tail() and how ~= "override" then
            rs.reader = remote_reader(h, path)
            rs.reader:poll()
        end
    end
    shared.readers[sid] = rs
    return rs
end

-- Poll cadence per reader: local files every POLL_MS; daemon streams gently,
-- faster while the agent works or the backfill is still catching up.
local function interval(rs, sid)
    local r = rs.reader
    if not r.remote then return POLL_MS end
    local busy = status_of(sid).agent_state == "working" or r.meta.status_hint == "working" or not r:caught_up()
    return busy and REMOTE_BUSY_MS or REMOTE_IDLE_MS
end
M._interval = interval

-- One loop tick: advance the virtual clock by dt, poll readers that are due,
-- and return the delay until the next tick.
local function poll_all(dt)
    shared.clock = shared.clock + (dt or POLL_MS)
    local delay
    for sid, args in pairs(shared.seen) do
        local rs = M.reader_for(sid, args[1], args[2])
        if rs and rs.reader then
            local iv = interval(rs, sid)
            if shared.clock >= (rs.next_at or 0) then
                rs.reader:poll()
                rs.next_at = shared.clock + iv - 20
                iv = interval(rs, sid)
            end
            delay = math.min(delay or iv, iv)
        end
    end
    shared.seen = {}
    return delay or POLL_MS
end
M.poll_all = poll_all

local function ensure_loop()
    if shared.loop then return end
    shared.loop = true
    local function tick(dt)
        if shared.gen ~= GEN then return end
        if next(shared.seen) == nil then shared.loop = false; return end
        local delay = poll_all(dt)
        after(delay, function() tick(delay) end)
    end
    after(POLL_MS, function() tick(POLL_MS) end)
end

---------------------------------------------------------------------------
-- text measurement + wrapping (cached; proportional UI font and mono font)
---------------------------------------------------------------------------
local wcache, wcache_n, font_key = {}, 0, nil

local function check_font()
    local mw, lh = d.measure_text("Mg")
    local cw, mlh = 7, lh
    if d.measure_mono then cw, mlh = d.measure_mono("M") end
    local key = ("%g/%g/%g/%g"):format(mw, lh, cw, mlh or lh)
    if key ~= font_key then
        font_key = key
        wcache, wcache_n = {}, 0
    end
    return lh, cw, (mlh or lh), key
end

local function tw(s)
    local w = wcache[s]
    if w then return w end
    w = d.measure_text(s)
    if wcache_n > 20000 then wcache, wcache_n = {}, 0 end
    wcache[s] = w
    wcache_n = wcache_n + 1
    return w
end

local function utf8_len(s)
    local _, n = s:gsub("[^\128-\191]", "")
    return n
end

local function utf8_next(s, i) -- byte index of the char after the one starting at i
    i = i + 1
    while i <= #s do
        local b = s:byte(i)
        if b < 128 or b >= 192 then break end
        i = i + 1
    end
    return i
end

-- Bytes of tok that fit into avail pixels (at least one character).
local function fit_bytes(tok, avail)
    local first = utf8_next(tok, 1) - 1
    if tw(tok:sub(1, first)) > avail then return first end
    local lo, hi = first, #tok
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        while mid > lo and (tok:byte(mid + 1) or 0) >= 128 and (tok:byte(mid + 1) or 0) < 192 do mid = mid - 1 end
        if mid <= lo then break end
        if d.measure_text(tok:sub(1, mid)) <= avail then lo = mid else hi = mid - 1 end
    end
    return math.max(first, lo)
end

-- Greedy word wrap of one line; returns {{a, b}, ...} 1-based inclusive byte
-- ranges (trailing spaces stay on the row they follow).
local function wrap_ranges(str, maxw)
    local n = #str
    if n == 0 then return {{1, 0}} end
    maxw = math.max(8, maxw)
    local rows = {}
    local row_s, row_w, pos, last_break = 1, 0, 1, nil
    while pos <= n do
        local s, e = str:find("^%s+", pos)
        local space = s ~= nil
        if not s then s, e = str:find("^%S+", pos) end
        local tok = str:sub(s, e)
        local w = tw(tok)
        if space then
            row_w = row_w + w
            last_break = e
            pos = e + 1
        elseif row_w + w <= maxw then
            row_w = row_w + w
            pos = e + 1
        elseif row_s < s and last_break and last_break >= row_s then
            rows[#rows + 1] = {row_s, last_break}
            row_s, row_w, last_break = s, 0, nil
        else
            local fit = fit_bytes(tok, maxw - row_w)
            rows[#rows + 1] = {row_s, s + fit - 1}
            row_s, row_w, last_break = s + fit, 0, nil
            pos = row_s
        end
    end
    rows[#rows + 1] = {row_s, n}
    return rows
end
M._wrap_ranges = wrap_ranges

local function wrap(text, maxw)
    local out = {}
    for line in ((text or "") .. "\n"):gmatch("(.-)\r?\n") do
        line = line:gsub("\t", "    ")
        if line == "" or tw(line) <= maxw then
            out[#out + 1] = line
        else
            for _, r in ipairs(wrap_ranges(line, maxw)) do
                out[#out + 1] = (line:sub(r[1], r[2]):gsub("%s+$", ""))
            end
        end
    end
    return out
end
M._wrap = wrap

-- markdown-lite → blocks
---------------------------------------------------------------------------
local function file_ref(token, explicit)
    local uri = token:match("^file://(/.*)")
    if token:match("^%a[%w+.-]*://") and not uri then return end
    token = uri or token
    local path, line, col = token:match("^(.-):(%d+):(%d+)$")
    if not path then path, line = token:match("^(.-)#L(%d+)%-L%d+$") end
    if not path then path, line = token:match("^(.-)#L(%d+)$") end
    if not path then path, line = token:match("^(.-):(%d+)$") end
    path = path or token
    if path == "" or path:match("[:%c]") or path:sub(-1) == "/" then return end
    if not (explicit or line or path:find("/", 1, true) or path:match("%.[%a][%w_-]*$")
            or path == "Makefile") then return end
    if uri then path = path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end) end
    if not path:find("%c") then return {path = path, line = tonumber(line) or 1, col = tonumber(col) or 1} end
end

-- Byte spans refer to displayed text, so a Markdown label keeps its destination
-- even when it wraps across visual rows.
local function inline(s, markdown)
    if markdown ~= false then
        s = s:gsub("%*%*(.-)%*%*", "%1"):gsub("__(.-)__", "%1")
    end
    local parts, links, size = {}, {}, 0
    local function append(text, ref)
        if ref then
            ref.first, ref.last = size + 1, size + #text
            links[#links + 1] = ref
        end
        parts[#parts + 1], size = text, size + #text
    end
    local function plain(text)
        local pos = 1
        while true do
            local a, b = text:find("[^%s%[%]()<>{}\"'`=,;]+", pos)
            if not a then append(text:sub(pos)); break end
            append(text:sub(pos, a - 1))
            local token = text:sub(a, b):gsub("[.!?:]+$", "")
            append(token, file_ref(token))
            append(text:sub(a + #token, b))
            pos = b + 1
        end
    end
    local pos = 1
    while markdown ~= false do
        local a = s:find("[`%[]", pos)
        if not a then break end
        plain(s:sub(pos, a - 1))
        local _, b, label, dest = s:find("^%[([^%]]+)%]%(([^%)]+)%)", a)
        if b then
            append(label, file_ref(dest, true))
        else
            _, b, label = s:find("^`([^`]+)`", a)
            if b then
                if not label:find("%s") then append(label, file_ref(label)) else plain(label) end
            else
                b = a
                append(s:sub(a, a))
            end
        end
        pos = b + 1
    end
    plain(s:sub(pos))
    return table.concat(parts), links
end
M.file_links = inline

local function open_ref(ref, st)
    local path = ref.path
    if path:sub(1, 1) ~= "/" and st.cwd and st.cwd ~= "" then
        path = st.cwd:gsub("/$", "") .. "/" .. path
    end
    if is_remote() then
        local dir, name = path:match("^(.*)/([^/]+)$")
        local found
        for _, item in ipairs(side2.state.search("files", name or path, dir == "" and "/" or dir or ".") or {}) do
            if item.label == (name or path) then found = item.path; break end
        end
        if not found then return end
        path = found
    elseif not side2.editor.is_file(path) then return end
    local bid = side2.editor.jump(path, ref.line, ref.col)
    if not bid then return end
    local _, _, tab = ui.load("navigation.lua").active()
    if not tab then return end
    local templates = ui.load("templates.lua")
    local source = tab.active_leaf
    local editor
    for i, n in ipairs(tab.nodes) do
        if not n.is_split and n.kind == "editor" and (not editor or n.buffer_id == bid) then editor = i end
        if not n.is_split and n.session_id == st.sid then source = i end
    end
    if editor then
        local nodes = templates.copy_nodes(tab.nodes)
        nodes[editor].buffer_id = bid
        side2.spaces.tab_update(tab.id, templates.layout(tab, nodes, editor))
    else
        templates.split_leaf(tab, source, true, {kind = "editor", buffer_id = bid})
    end
end

M.open_ref = open_ref

local function md_blocks(text)
    local blocks = {}
    local code
    for line in ((text or "") .. "\n"):gmatch("(.-)\r?\n") do
        if code then
            if line:match("^%s*```") then
                blocks[#blocks + 1] = code
                code = nil
            else
                code.lines[#code.lines + 1] = line
            end
        else
            local lang = line:match("^%s*```%s*([%w_+%-%.]*)")
            if lang then
                code = {kind = "code", lang = lang, lines = {}}
            elseif line:match("^%s*|") then
                local last = blocks[#blocks]
                if last and last.kind == "table" then last.lines[#last.lines + 1] = line
                else blocks[#blocks + 1] = {kind = "table", lines = {line}} end
            else
                local hashes, head = line:match("^(#+)%s+(.*)$")
                if hashes then
                    blocks[#blocks + 1] = {kind = "heading", text = head, level = #hashes}
                else
                    local bullet, rest = line:match("^(%s*[-*+]%s+)(.*)$")
                    if not bullet then bullet, rest = line:match("^(%s*%d+[.)]%s+)(.*)$") end
                    if bullet then
                        local mark = bullet:match("^%s*[-*+]") and (bullet:match("^(%s*)") .. "•  ") or bullet
                        blocks[#blocks + 1] = {kind = "bullet", mark = mark, text = rest}
                    else
                        local last = blocks[#blocks]
                        if line:match("^%s*$") then
                            blocks[#blocks + 1] = {kind = "gap"}
                        elseif last and last.kind == "para" then
                            last.text = last.text .. "\n" .. line
                        else
                            blocks[#blocks + 1] = {kind = "para", text = line}
                        end
                    end
                end
            end
        end
    end
    if code then blocks[#blocks + 1] = code end
    for _, block in ipairs(blocks) do
        if block.text then block.source, block.text = block.text, inline(block.text) end
    end
    return blocks
end
M._md_blocks = md_blocks

---------------------------------------------------------------------------
-- entry layout → cached draw ops (positions relative to the entry origin)
---------------------------------------------------------------------------
-- ops: {k = "rect"|"border"|"text"|"mono"|"hit"|"circle", ...}; colors are theme
-- keys (strings) or numbers, resolved at draw time so themes repaint live.

local function diff_color(line)
    if line:match("^@@") or line:match("^%*%*%* ") then return "accent" end
    if line:sub(1, 1) == "+" then return "running" end
    if line:sub(1, 1) == "-" then return "exited" end
end

local function linked_lines(ops, text, x, y, width, ctx, uid, style)
    local height = style.mono and ctx.mlh or ctx.lh
    local function measure(str)
        return style.mono and utf8_len(str) * ctx.cw or tw(str)
    end
    local rows = 0
    for source in (text .. "\n"):gmatch("(.-)\r?\n") do
        source = source:gsub("\t", "    "):gsub("\27%[[%d;]*%a", "")
        local line, refs = inline(source, not style.mono)
        local ranges
        if style.mono and #line <= math.max(1, math.floor(width / ctx.cw)) then
            ranges = {{1, #line}}
        elseif style.mono then
            ranges = {}
            local cols, i = math.max(1, math.floor(width / ctx.cw)), 1
            repeat
                local first = i
                for _ = 1, cols do
                    if i > #line then break end
                    i = utf8_next(line, i)
                end
                ranges[#ranges + 1] = {first, i - 1}
            until i > #line
        else
            ranges = wrap_ranges(line, width)
        end
        local tint = style.diff and diff_color(line)
        local first_ref = 1
        for _, span in ipairs(ranges) do
            if style.max_rows and rows >= style.max_rows then return y, true end
            rows = rows + 1
            local a, b = span[1], span[2]
            if tint then
                ops[#ops + 1] = {k = "tint", x = x - 4, y = y, w = width + 8, h = height, c = tint}
            end
            ops[#ops + 1] = {k = style.mono and "mono" or "text", x = x, y = y, s = line:sub(a, b),
                c=tint or style.color, bold = style.bold}
            while refs[first_ref] and refs[first_ref].last < a do first_ref = first_ref + 1 end
            for i = first_ref, #refs do
                local ref = refs[i]
                if ref.first > b then break end
                local l, r = math.max(a, ref.first), math.min(b, ref.last)
                if l <= r then
                    ops[#ops + 1] = {k = "link", ref = ref, id = "ref_" .. uid .. "_" .. #ops .. "_" .. y,
                        x = x + measure(line:sub(a, l - 1)), y = y, w = measure(line:sub(l, r)), h = height}
                end
            end
            y = y + height
        end
    end
    return y
end

local function layout_code(ops, lines, y, w, ctx, uid, n)
    local pad = 10
    local box = {k = "border", x = 0, y = y, w = w, bg = "input_bg", r = 6, bc = "divider"}
    ops[#ops + 1] = box
    local text = table.concat(lines, "\n")
    local bottom, truncated = linked_lines(ops, text, pad, y + pad - 2, w - pad * 2, ctx, uid,
        {mono = true, color = "ink", max_rows = 60})
    if truncated then
        ops[#ops + 1] = {k = "text", x = pad, y = bottom, s = "…", c = "dim"}
        bottom = bottom + ctx.mlh
    end
    local h = bottom - y + pad - 2
    box.h = h
    ops[#ops + 1] = {k = "copy", id = ("copy_%d_%d"):format(uid, n), x = w - 58, y = y + 4, w = 52, h = ctx.lh + 4,
        text = text}
    return h
end

local function layout_markdown(ops, text, y, w, ctx, uid, fg)
    local start = y
    local n = 0
    for _, b in ipairs(md_blocks(text)) do
        if b.kind == "gap" then
            y = y + math.floor(ctx.lh * 0.5)
        elseif b.text then
            local x = b.mark and tw(b.mark) or 0
            if b.mark then ops[#ops + 1] = {k = "text", x = 0, y = y, s = b.mark, c = "accent"} end
            if b.kind == "heading" then y = y + 4 end
            y = linked_lines(ops, b.source, x, y, w - x, ctx, uid, {color = fg, bold = b.kind == "heading"})
            y = y + (b.kind == "heading" and 4 or b.kind == "para" and 2 or 0)
        elseif b.kind == "code" or b.kind == "table" then
            n = n + 1
            y = y + 4
            y = y + layout_code(ops, b.lines, y, w, ctx, uid, n) + 6
        end
    end
    return y - start
end

local function layout_entry(e, w, ctx, st, prev)
    local ops = {}
    local h = 0
    local lh = ctx.lh
    if e.role == "user" then
        local maxw = math.max(120, math.floor(w * 0.82))
        local rows = wrap(inline(e.text), maxw - 28)
        local bw = 0
        for _, row in ipairs(rows) do bw = math.max(bw, tw(row)) end
        bw = math.min(maxw, bw + 28)
        local bx = w - bw
        local bubble = {k = "border", x = bx, y = 0, w = bw, bg = "active_bg", r = 10, bc = "accent_dim"}
        ops[#ops + 1] = bubble
        h = linked_lines(ops, e.text, bx + 14, 8, bw - 28, ctx, e.uid, {color = "ink"}) + 8
        bubble.h = h
    elseif e.role == "assistant" then
        h = layout_markdown(ops, e.text, 0, w, ctx, e.uid, "ink")
    elseif e.role == "thinking" then
        local open = st.expanded[e.uid]
        local has = e.text ~= ""
        local label = "Thinking"
        if e.duration_ms and e.duration_ms > 0 then label = label .. ("  %.1fs"):format(e.duration_ms / 1000) end
        if has then
            local _, breaks = e.text:gsub("\n", "")
            label = (open and "▾ " or "▸ ") .. label .. " · " .. (breaks + 1) .. (breaks == 0 and " line" or " lines")
        end
        ops[#ops + 1] = {k = "text", x = 0, y = 0, s = label, c = "dim"}
        if has then ops[#ops + 1] = {k = "hit", id = "think_" .. e.uid, x = 0, y = 0, w = math.min(w, tw(label) + 12), h = lh, act = "expand", uid = e.uid} end
        h = lh
        if open and has then
            local rows = wrap(e.text, w - 14)
            ops[#ops + 1] = {k = "rect", x = 2, y = lh + 4, w = 2, h = #rows * lh, c = "divider"}
            for i, row in ipairs(rows) do
                ops[#ops + 1] = {k = "text", x = 12, y = lh + 4 + (i - 1) * lh, s = row, c = "muted"}
            end
            h = lh + 8 + #rows * lh
        end
    elseif e.role == "tool" then
        local open = st.expanded[e.uid]
        local hh = lh + 12
        local glyph, gcol = "⋯", "attention"
        if e.done then
            if e.is_error then glyph, gcol = "✗", "exited" else glyph, gcol = "✓", "running" end
        end
        local body = {}
        local bh = 0
        if open then
            local function section(title, text, diff)
                if not text or text == "" then return end
                body[#body + 1] = {k = "text", x = 12, y = hh + bh + 4, s = title, c = "dim"}
                bh = bh + lh + 6
                local box = {k = "rect", x = 10, y = hh + bh, w = w - 20, c = "input_bg", r = 5}
                body[#body + 1] = box
                local bottom = linked_lines(body, text, 18, box.y + 6, w - 36, ctx, e.uid, {
                    mono=true, diff = diff or text:match("^@@") or text:find("\n@@", 1, true),
                    color=title == "Output" and e.is_error and "exited" or "ink"})
                box.h = bottom - box.y + 6
                bh = bh + box.h + 4
            end
            section("Changes", e.diff, true)
            local patch = (e.name or ""):match("apply_patch$") ~= nil
            section("Input", e.input, patch)
            section("Output", e.output or (e.done and "" or "(running…)"), patch or e.diff ~= nil)
            bh = bh + 6
        end
        h = hh + bh
        ops[#ops + 1] = {k = "border", x = 0, y = 0, w = w, h = h, bg = "panel_bg", r = 7, bc = open and "border_hi" or "divider"}
        ops[#ops + 1] = {k = "hit", id = "tool_" .. e.uid, x = 0, y = 0, w = w, h = hh, act = "expand", uid = e.uid, hover = true}
        ops[#ops + 1] = {k = "text", x = 10, y = 6, s = glyph, c = gcol}
        local name = e.name or "tool"
        local nx = 10 + tw(glyph) + 8
        ops[#ops + 1] = {k = "text", x = nx, y = 6, s = name, c = "accent", bold = true}
        local sx = nx + tw(name) + 10
        local chev = open and "▾" or "▸"
        local count = 0
        for _, v in ipairs({e.input or "", e.output or ""}) do
            if v ~= "" then local _, n = v:gsub("\n", ""); count = count + n + 1 end
        end
        local count_label = count .. (count == 1 and " line" or " lines")
        local end_x = w - tw(chev) - 18
        if end_x - sx > tw(count_label) + 30 then
            end_x = end_x - tw(count_label) - 6
            ops[#ops + 1] = {k = "text", x = end_x, y = 6, s = count_label, c = "dim"}
        end
        local summary, room = e.target or e.summary, end_x - sx - 6
        if summary and summary ~= "" and room > 12 then
            local label = T.truncate(summary, room)
            ops[#ops + 1] = {k = "text", x = sx, y = 6, s = label, c = "muted"}
            local ref = e.target and file_ref(e.target, true)
            if ref then ops[#ops + 1] = {k = "link", id = "target_" .. e.uid, ref = ref, x = sx, y = 6, w = tw(label), h = lh} end
        end
        ops[#ops + 1] = {k = "text", x = w - tw(chev) - 10, y = 6, s = chev, c = "dim"}
        for _, op in ipairs(body) do ops[#ops + 1] = op end
    elseif e.role == "system" then
        local rows = wrap(e.text, w - 16)
        local more = #rows - 4
        ops[#ops + 1] = {k = "rect", x = 0, y = 0, w = 2, h = math.min(#rows, 4) * lh, c = "panel_border"}
        for i = 1, math.min(#rows, 4) do
            ops[#ops + 1] = {k = "text", x = 10, y = (i - 1) * lh, s = rows[i], c = "dim"}
        end
        h = math.min(#rows, 4) * lh
        if more > 0 then
            ops[#ops + 1] = {k = "text", x = 10, y = h, s = ("… %d more lines"):format(more), c = "dim"}
            h = h + lh
        end
    else -- meta
        local s = "— " .. (e.text or "") .. " —"
        ops[#ops + 1] = {k = "text", x = math.floor((w - tw(s)) / 2), y = 0, s = s, c = "dim"}
        h = lh
    end
    return {h = h, ops = ops}
end

local function gap_before(e, prev)
    if not prev then return 0 end
    if prev.role == "header" then return 6 end
    if e.role == "tool" and prev.role == "tool" then return 4 end
    if e.role == "user" or prev.role == "user" then return 16 end
    if e.role == "assistant" and prev.role == "assistant" then return 8 end
    return 10
end

local function visible(e, entries, i)
    -- Empty reasoning stubs are noise, except as the live "thinking" tail.
    if e.role == "thinking" and e.text == "" then return i == #entries end
    return true
end

---------------------------------------------------------------------------
-- draw helpers
---------------------------------------------------------------------------
local function run_ops(st, ops, ox, oy, clip)
    for _, op in ipairs(ops) do
        local k = op.k
        local y = oy + op.y
        if k == "text" then
            if y + 40 >= clip.y and y <= clip.y + clip.h then d.text(ox + op.x, y, op.s, color(op.c), op.bold) end
        elseif k == "mono" then
            if y + 40 >= clip.y and y <= clip.y + clip.h then
                if d.mono_text then d.mono_text(ox + op.x, y, op.s, color(op.c)) else d.text(ox + op.x, y, op.s, color(op.c)) end
            end
        elseif k == "tint" then
            if y + op.h > clip.y and y < clip.y + clip.h then
                d.rect(ox + op.x, y, op.w, op.h, with_alpha(color(op.c), 0x20))
            end
        elseif k == "link" then
            local x, hy = ox + op.x, math.max(y, clip.y)
            local h = math.min(y + op.h, clip.y + clip.h) - hy
            if h > 0 then
                st.hit_rects[op.id] = {x = x, y = hy, w = op.w, h = h}
                local hit = ui.hit(op.id, x, hy, op.w, h)
                if hit.hovered then
                    if ui.set_cursor then ui.set_cursor("pointer") end
                    d.rect(x, hy, op.w, h, with_alpha(T.theme.accent, 0x25))
                end
                d.rect(x, y + op.h - 1, op.w, 1, with_alpha(T.theme.accent, hit.hovered and 0xff or 0x88))
                if hit.clicked then open_ref(op.ref, st) end
            end
        elseif k == "rect" then
            d.rect(ox + op.x, y, op.w, op.h, color(op.c), op.r or 0)
        elseif k == "border" then
            d.border(ox + op.x, y, op.w, op.h, color(op.bg), op.r or 6, 1, color(op.bc))
        elseif k == "circle" then
            d.circle(ox + op.x, y, op.r, color(op.c))
        elseif k == "hit" then
            local hy = math.max(y, clip.y)
            local hh = math.min(y + op.h, clip.y + clip.h) - hy
            if hh > 0 then
                st.hit_rects[op.id] = {x = ox + op.x, y = hy, w = op.w, h = hh}
                local hit = ui.hit(op.id, ox + op.x, hy, op.w, hh)
                if hit.hovered then
                    if ui.set_cursor then ui.set_cursor("pointer") end
                    if op.hover then d.rect(ox + op.x + 1, y + 1, op.w - 2, op.h - 2, with_alpha(T.theme.hover_bg, 0x99), 6) end
                end
                if hit.clicked and op.act == "expand" then
                    st.expanded[op.uid] = not st.expanded[op.uid]
                    -- Keep the header in place when opening a large result at the live edge.
                    st.follow, st.to_bottom, st.check_follow = false, false, true
                    d.request_animation_frame()
                end
            end
        elseif k == "copy" then
            if y >= clip.y and y + op.h <= clip.y + clip.h then
                local hit = ui.hit(op.id, ox + op.x, y, op.w, op.h)
                local copied = st.copied == op.id
                if hit.hovered or copied then
                    if hit.hovered and ui.set_cursor then ui.set_cursor("pointer") end
                    d.rect(ox + op.x, y, op.w, op.h, T.theme.hover_bg, 4)
                    local lbl = copied and "Copied" or "Copy"
                    d.text(ox + op.x + math.floor((op.w - tw(lbl)) / 2), y + 2, lbl, copied and T.theme.running or T.theme.muted)
                end
                if hit.clicked then
                    clipboard_set(op.text)
                    st.copied = op.id
                end
            end
        end
    end
end

local function pill(id, x, y, label, fg, bg, border)
    local w = tw(label) + 18
    local _, lh = d.measure_text("M")
    local h = lh + 6
    local hit = ui.hit(id, x, y, w, h)
    d.border(x, y, w, h, hit.hovered and T.theme.hover_bg or bg, math.floor(h / 2), 1, border or bg)
    d.text(x + 9, y + 3, label, fg)
    if hit.hovered and ui.set_cursor then ui.set_cursor("pointer") end
    return hit, w, h
end

local function toggle_shortcut()
    local c = side2.commands and side2.commands.get and side2.commands.get("harness.toggle_view")
    local sc = c and c.shortcut or ""
    return sc ~= "" and sc or "Alt+V"
end

local function focus_leaf(sid)
    pcall(function()
        if side2.state.terminal then side2.state.terminal(sid) end
        side2.state.focus("terminal")
        local ws = side2.spaces.state()
        local sp
        for _, x in ipairs(ws.spaces or {}) do if x.id == ws.active_space_id then sp = x end end
        for _, tab in ipairs(ws.tabs or {}) do
            if sp and tab.id == sp.active_tab_id then
                for i, n in ipairs(tab.nodes or {}) do
                    if not n.is_split and n.session_id == sid and tab.active_leaf ~= i then
                        local templates = ui.load("templates.lua")
                        side2.spaces.tab_update(tab.id, templates.layout(tab, tab.nodes, i))
                    end
                end
            end
        end
    end)
end

---------------------------------------------------------------------------
-- composer
---------------------------------------------------------------------------
local function comp_insert(c, s)
    c.text = c.text:sub(1, c.cursor) .. s .. c.text:sub(c.cursor + 1)
    c.cursor = c.cursor + #s
end

local function comp_delete(c, a, b) -- delete bytes (a, b], 0-based exclusive/inclusive
    if b <= a then return end
    c.text = c.text:sub(1, a) .. c.text:sub(b + 1)
    c.cursor = a
end

local function prev_char(s, i)
    if i <= 0 then return 0 end
    i = i - 1
    while i > 0 do
        local b = s:byte(i + 1)
        if b < 128 or b >= 192 then break end
        i = i - 1
    end
    return i
end

local function next_char(s, i)
    if i >= #s then return #s end
    return utf8_next(s, i + 1) - 1
end

local function word_back(s, i)
    while i > 0 and s:sub(i, i):match("%s") do i = i - 1 end
    while i > 0 and not s:sub(i, i):match("%s") do i = i - 1 end
    return i
end

local function word_fwd(s, i)
    while i < #s and s:sub(i + 1, i + 1):match("%s") do i = i + 1 end
    while i < #s and not s:sub(i + 1, i + 1):match("%s") do i = i + 1 end
    return i
end

local function line_bounds(s, i) -- 0-based start (bytes before line) and end of the line containing cursor i
    local a = i
    while a > 0 and s:sub(a, a) ~= "\n" do a = a - 1 end
    local b = i
    while b < #s and s:sub(b + 1, b + 1) ~= "\n" do b = b + 1 end
    return a, b
end

-- The view is keyed by (host, sid). Keep a submission at the front until
-- Enter has been sent so another body cannot join the same line.
local function send_next(v, host, sid)
    local function write(data)
        -- The native send binding resolves the active workspace on every call.
        if api_info().host ~= host then
            v.submissions = nil
            notify("Host changed. Submission stopped. Check the original terminal before retrying.")
            return false
        end
        local ok, result, err = pcall(send_fn(), sid, data)
        if not ok or result == false or err or api_info().host ~= host then
            v.submissions = nil
            notify("Could not send to terminal #" .. sid .. " — " .. tostring(err or result or "disconnected"))
            return false
        end
        return true
    end

    local body = v.submissions[1]
    if body:find("\n", 1, true) then body = "\27[200~" .. body .. "\27[201~" end
    if not write(body) then return false end
    -- Ink/TUI harnesses can treat a CR sent with the body as part of a paste.
    after(60, function()
        if not write("\r") then return end
        table.remove(v.submissions, 1)
        if #v.submissions > 0 then send_next(v, host, sid) end
    end)
    return true
end

function M.submit(sid, text)
    local host = api_info().host
    if not host or not send_fn() or not text or text:match("^%s*$") then return false end
    local v = view(sid, host)
    v.submissions = v.submissions or {}
    table.insert(v.submissions, text)
    if #v.submissions == 1 and not send_next(v, host, sid) then return false end
    local hist = v.history or {}
    v.history = hist
    if hist[#hist] ~= text then hist[#hist + 1] = text end
    while #hist > 100 do table.remove(hist, 1) end
    return true
end

local function history_step(st, sid, dir)
    local hist = view(sid).history or {}
    if #hist == 0 then return false end
    local c = st.comp
    if not st.hist_idx then
        if dir > 0 then return false end
        st.hist_draft = c.text
        st.hist_idx = #hist + 1
    end
    local idx = st.hist_idx + dir
    if idx < 1 then return true end
    if idx > #hist then
        st.hist_idx = nil
        c.text = st.hist_draft or ""
    else
        st.hist_idx = idx
        c.text = hist[idx]
    end
    c.cursor = #c.text
    return true
end

local function composer_key(st, sid, ev)
    local c = st.comp
    local k = ev.key
    local ctrl = ev.ctrl and not ev.alt and not ev.super
    if ev.alt or ev.super then return false end
    if k == "Return" or k == "Keypad Enter" or (ctrl and k == "J") then
        if ev.shift or k == "J" then
            comp_insert(c, "\n")
        elseif not c.text:match("^%s*$") then
            local text = c.text
            if M.submit(sid, text) then
                st.pending = {text = text, users = st.user_count or 0}
                c.text, c.cursor = "", 0
                st.hist_idx = nil
                st.follow = true
            end
        end
        return true
    elseif k == "Escape" then
        if c.text ~= "" then c.text, c.cursor = "", 0; st.hist_idx = nil; return true end
        return false -- reaches the agent (interrupt)
    elseif k == "Backspace" then
        if ctrl then comp_delete(c, word_back(c.text, c.cursor), c.cursor)
        else comp_delete(c, prev_char(c.text, c.cursor), c.cursor) end
        return true
    elseif k == "Delete" then
        comp_delete(c, c.cursor, next_char(c.text, c.cursor))
        return true
    elseif k == "Left" then
        c.cursor = ctrl and word_back(c.text, c.cursor) or prev_char(c.text, c.cursor)
        return true
    elseif k == "Right" then
        c.cursor = ctrl and word_fwd(c.text, c.cursor) or next_char(c.text, c.cursor)
        return true
    elseif k == "Home" then
        c.cursor = (line_bounds(c.text, c.cursor))
        return true
    elseif k == "End" then
        local _, b = line_bounds(c.text, c.cursor)
        c.cursor = b
        return true
    elseif k == "Up" or k == "Down" then
        local a, b = line_bounds(c.text, c.cursor)
        if k == "Up" then
            if a == 0 then return history_step(st, sid, -1) or true end
            local pa = line_bounds(c.text, a - 1)
            c.cursor = math.min(a - 1, pa + (c.cursor - a))
        else
            if b >= #c.text then return history_step(st, sid, 1) or true end
            local _, nb = line_bounds(c.text, b + 1)
            c.cursor = math.min(nb, b + 1 + (c.cursor - a))
        end
        return true
    elseif k == "PageUp" or k == "PageDown" then
        local step = math.max(40, (st.stream_r and st.stream_r.h or 200) - 40)
        st.scroll = (st.scroll or 0) + (k == "PageUp" and -step or step)
        st.follow = false
        st.check_follow = true
        return true
    elseif (ctrl and k == "V") or (ev.shift and k == "Insert") then
        local clip = clipboard_get():gsub("\r\n", "\n")
        if clip ~= "" then comp_insert(c, clip) end
        return true
    elseif ctrl and k == "W" then
        comp_delete(c, word_back(c.text, c.cursor), c.cursor)
        return true
    elseif ctrl and k == "U" then
        local a = line_bounds(c.text, c.cursor)
        comp_delete(c, a, c.cursor)
        return true
    elseif ctrl and k == "K" then
        local _, b = line_bounds(c.text, c.cursor)
        comp_delete(c, c.cursor, math.max(b, c.cursor + (b == c.cursor and 1 or 0)))
        return true
    elseif ctrl and k == "A" then
        c.cursor = (line_bounds(c.text, c.cursor))
        return true
    elseif ctrl and k == "E" then
        local _, b = line_bounds(c.text, c.cursor)
        c.cursor = b
        return true
    elseif k == "Tab" or ev.ctrl then
        return false -- Shift+Tab mode switches, Ctrl+C interrupts, global Ctrl chords
    end
    return true -- swallow plain keys (their text arrives as a "text" event)
end

-- Visual rows of the composer: {{a, b, s}} with 0-based byte offsets a..b.
local function composer_rows(text, maxw)
    local rows = {}
    local base = 0
    for line in (text .. "\n"):gmatch("(.-)\n") do
        if line == "" then
            rows[#rows + 1] = {a = base, b = base, s = ""}
        else
            for _, r in ipairs(wrap_ranges(line, maxw)) do
                rows[#rows + 1] = {a = base + r[1] - 1, b = base + r[2], s = line:sub(r[1], r[2])}
            end
        end
        base = base + #line + 1
    end
    return rows
end

local function draw_composer(st, sid, r, focused, ctx, rows)
    local th = T.theme
    local c = st.comp
    local lh = ctx.lh
    local hit = ui.hit("composer", r.x, r.y, r.w, r.h)
    if hit.hovered and ui.set_cursor then ui.set_cursor("text") end
    d.border(r.x, r.y, r.w, r.h, th.input_bg, 10, 1, focused and th.accent or th.panel_border)
    local tx, ty = r.x + 12, r.y + 9
    local max_rows = math.max(1, math.floor((r.h - 18) / lh))
    -- cursor row
    -- cursor row: last row starting at or before the cursor (a cursor on a
    -- soft-wrap boundary belongs to the following row)
    local crow = 1
    for i, row in ipairs(rows) do
        if row.a <= c.cursor then crow = i else break end
    end
    st.comp_top = st.comp_top or 1
    if crow < st.comp_top then st.comp_top = crow end
    if crow > st.comp_top + max_rows - 1 then st.comp_top = crow - max_rows + 1 end
    st.comp_top = math.max(1, math.min(st.comp_top, math.max(1, #rows - max_rows + 1)))
    d.push_clip(r.x + 2, r.y + 2, r.w - 76, r.h - 4)
    if c.text == "" then
        d.text(tx, ty, ("Message %s…   Enter send · Shift+Enter newline · %s terminal"):format(ctx.label, toggle_shortcut()), th.dim)
    end
    for i = st.comp_top, math.min(#rows, st.comp_top + max_rows - 1) do
        local row = rows[i]
        local y = ty + (i - st.comp_top) * lh
        if row.s ~= "" then d.text(tx, y, (row.s:gsub("%s+$", "")), th.ink) end
        if focused and i == crow then
            local cx = tx + d.measure_text(c.text:sub(row.a + 1, c.cursor))
            d.rect(cx, y, 2, lh, th.accent, 1)
        end
    end
    d.pop_clip()
    local can_send = not c.text:match("^%s*$")
    local b = T.button("composer_send", {x = r.x + r.w - 66, y = r.y + r.h - lh - 16, w = 56, h = lh + 8}, "Send", {
        bg = can_send and th.accent_dim or th.hover_bg, fg = can_send and th.accent or th.dim, radius = 6,
    })
    if b.clicked and can_send then
        local text = c.text
        if M.submit(sid, text) then
            st.pending = {text = text, users = st.user_count or 0}
            c.text, c.cursor = "", 0
            st.follow = true
        end
    end
    if hit.clicked then focus_leaf(sid) end
    return #rows
end

---------------------------------------------------------------------------
-- pane: init / draw / on_event
---------------------------------------------------------------------------
function M.init(st)
    st._hv = true
    st.scroll = 0
    st.follow = true
    st.expanded = {}
    st.comp = {text = "", cursor = 0}
    st.cache = {}
end

local STATUS = {
    working = {"Working", "running"}, blocked = {"Needs input", "attention"},
    idle = {"Idle", "muted"}, exited = {"Exited", "exited"}, unknown = {"Idle", "muted"},
}

local function draw_header(st, sid, r, ctx, rs, status_key)
    local th = T.theme
    local lh = ctx.lh
    d.rect(r.x, r.y, r.w, r.h, th.header_bg)
    d.rect(r.x, r.y + r.h - 1, r.w, 1, th.divider)
    local y = r.y + math.floor((r.h - lh) / 2)
    -- harness badge
    local bw = tw(ctx.label) + 26
    d.border(r.x + 10, y - 3, bw, lh + 6, with_alpha(ctx.hcolor, 0x22), math.floor((lh + 6) / 2), 1, with_alpha(ctx.hcolor, 0x88))
    d.circle(r.x + 21, y + math.floor(lh / 2), 4, ctx.hcolor)
    d.text(r.x + 30, y, ctx.label, th.ink, true)
    local x = r.x + 10 + bw + 10
    -- right side: Raw PTY button, status pill
    local raw_label = "Raw PTY (" .. toggle_shortcut() .. ")"
    local rw = tw(raw_label) + 20
    local rb = T.button("hv_raw", {x = r.x + r.w - rw - 8, y = y - 4, w = rw, h = lh + 8}, raw_label, {
        bg = th.hover_bg, fg = th.muted, radius = 6,
    })
    if rb.clicked then
        M.set_mode(sid, "raw")
        focus_leaf(sid)
    end
    local sdef = STATUS[status_key] or STATUS.unknown
    local slabel = sdef[1]
    local scol = th[sdef[2]] or th.muted
    local sw = tw(slabel) + 28
    local sx = r.x + r.w - rw - 16 - sw
    d.border(sx, y - 3, sw, lh + 6, with_alpha(scol, 0x1c), math.floor((lh + 6) / 2), 1, with_alpha(scol, 0x66))
    d.circle(sx + 12, y + math.floor(lh / 2), 4, scol)
    d.text(sx + 21, y, slabel, scol)
    -- model · session
    local meta = rs and rs.reader and rs.reader.meta or {}
    local bits = {}
    if meta.model then bits[#bits + 1] = meta.model end
    local id = (rs and rs.ext ~= "" and rs.ext) or meta.session_id
    if id then bits[#bits + 1] = short_id(id) end
    if rs and rs.how == "cwd" then bits[#bits + 1] = "latest in " .. T.short_path(rs.cwd) end
    local info = table.concat(bits, "  ·  ")
    local room = sx - x - 10
    if info ~= "" and room > 40 then d.text(x, y, T.truncate(info, room), th.dim) end
end

-- Why there is nothing to show yet. Returns title, subtitle.
function M.notice_text(sid, harness, rs)
    local host = host_name()
    local remote = host ~= "local"
    if remote and not has_remote_tail() then
        return "Chat view is not available on " .. host,
            "This side2 daemon cannot stream transcripts (needs transcript_tail). Use the raw terminal."
    end
    if not harness then
        return "No Claude / Codex / Antigravity session detected in this pane",
            "Pick the agent running here, or go back to the raw terminal."
    end
    local label = HT.LABELS[harness] or harness
    local sub
    if rs and rs.ext and rs.ext ~= "" then sub = "session " .. short_id(rs.ext)
    elseif rs and rs.cwd and rs.cwd ~= "" then sub = "newest session in " .. T.short_path(rs.cwd) end
    if remote then
        return ("Waiting for %s transcript on %s…"):format(label, host), sub
    end
    return ("Waiting for %s transcript…"):format(label), sub
end

local PICK = {{"claude", "Claude Code"}, {"codex", "Codex"}, {"agy", "Antigravity"}}

local function draw_notice(st, sid, area, ctx, msg, sub, harness)
    local th = T.theme
    local lh = ctx.lh
    local bh, gap = lh + 10, 8
    -- buttons: one per agent (the current one highlighted) + Raw PTY
    local buttons = {}
    if not (is_remote() and not has_remote_tail()) then
        for _, p in ipairs(PICK) do buttons[#buttons + 1] = {id = p[1], label = p[2]} end
    end
    buttons[#buttons + 1] = {id = "raw", label = "Raw PTY (" .. toggle_shortcut() .. ")"}
    local max_w = math.max(120, area.w - 32)
    -- greedy rows of buttons that fit inside the card
    local rows, row, row_w = {}, {}, 0
    for _, b in ipairs(buttons) do
        b.w = tw(b.label) + 24
        local need = (#row > 0 and gap or 0) + b.w
        if #row > 0 and row_w + need > max_w - 32 then
            rows[#rows + 1] = {items = row, w = row_w}
            row, row_w, need = {}, 0, b.w
        end
        row[#row + 1] = b
        row_w = row_w + need
    end
    rows[#rows + 1] = {items = row, w = row_w}
    local widest = 0
    for _, r in ipairs(rows) do widest = math.max(widest, r.w) end
    local card_w = math.max(tw(msg), sub and tw(sub) or 0, widest) + 48
    card_w = math.min(max_w, math.max(math.min(max_w, 360), card_w))
    local card_h = 16 + lh + (sub and (lh + 6) or 0) + 18 + #rows * (bh + gap) - gap + 16
    local cx = area.x + math.floor((area.w - card_w) / 2)
    local cy = area.y + math.max(8, math.floor((area.h - card_h) / 2))
    d.shadow(cx, cy, card_w, card_h, 10, 12, th.shadow)
    d.border(cx, cy, card_w, card_h, th.panel_bg, 10, 1, th.panel_border)
    local y = cy + 16
    local m = T.truncate(msg, card_w - 24)
    d.text(cx + math.max(12, math.floor((card_w - tw(m)) / 2)), y, m, th.ink, true)
    y = y + lh + 6
    if sub then
        local sb = T.truncate(sub, card_w - 24)
        d.text(cx + math.max(12, math.floor((card_w - tw(sb)) / 2)), y, sb, th.dim)
        y = y + lh
    end
    y = y + 18
    st.notice_buttons = {}
    for _, r in ipairs(rows) do
        local bx = cx + math.max(12, math.floor((card_w - r.w) / 2))
        for _, b in ipairs(r.items) do
            local cur = b.id == harness
            local col = b.id == "raw" and th.muted or harness_color(b.id)
            local rect = {x = bx, y = y, w = math.min(b.w, card_w - 24), h = bh}
            local hit = T.button("hv_pick_" .. b.id, rect, b.label, {
                bg = cur and with_alpha(col, 0x33) or th.hover_bg, fg = b.id == "raw" and th.muted or th.ink,
                border = with_alpha(col, cur and 0xcc or 0x66), radius = 6,
            })
            st.notice_buttons[b.id] = rect
            if hit.clicked then
                if b.id == "raw" then
                    M.set_mode(sid, "raw")
                    shared.forced[sid] = nil
                else
                    M.pick(sid, b.id)
                end
                focus_leaf(sid)
            end
            bx = bx + b.w + gap
        end
        y = y + bh + gap
    end
end

-- Pane draw: mounted by M.draw_leaf via ui.mount.
function M.draw(st, dd, r, sid, node, summary, info)
    if not st._hv then M.init(st) end
    local th = T.theme
    local lh, cw, mlh = check_font()
    local v = view(sid)
    if st.session_view ~= v then
        M.init(st)
        v.comp = v.comp or {text = "", cursor = 0}
        v.expanded = v.expanded or {}
        st.comp, st.expanded, st.session_view = v.comp, v.expanded, v
        st.hist_idx, st.pending, st.last_reader, st.unseen, st.to_bottom = nil, nil, nil, false, false
    end
    st.sid, st.rect = sid, r
    shared.seen[sid] = {node, summary}
    local rs = M.reader_for(sid, node, summary)
    ensure_loop()
    local reader = rs and rs.reader
    st.cwd = reader and reader.meta.cwd or rs and rs.cwd
    local harness = rs and rs.harness or M.harness_of(node, summary, status_of(sid), sid)
    local ctx = {lh = lh, cw = cw, mlh = mlh, label = harness and (HT.LABELS[harness] or harness) or "Agent",
        hcolor = harness_color(harness), harness = harness}
    info = info or api_info()
    local focused = info.focus == "terminal" and info.session == sid
    st.focused = focused

    -- status
    local status = status_of(sid)
    local skey = status.agent_state
    if not skey or skey == "unknown" then skey = reader and reader.meta.status_hint or "idle" end
    if summary and summary.alive == false then skey = "exited" end

    d.rect(r.x, r.y, r.w, r.h, th.editor_bg)
    if focused then d.rect(r.x, r.y, r.w, 2, th.accent) end

    local hh = lh + 18
    local pad = 14
    local rows = composer_rows(st.comp.text, r.w - pad * 2 - 94)
    local comp_h = math.min(6, math.max(1, #rows)) * lh + 18
    local header_r = {x = r.x, y = r.y, w = r.w, h = hh}
    local comp_r = {x = r.x + pad, y = r.y + r.h - comp_h - pad, w = r.w - pad * 2, h = comp_h}
    local banner_h = skey == "blocked" and (lh + 16) or 0
    local stream_r = {x = r.x, y = r.y + hh, w = r.w, h = math.max(10, comp_r.y - (r.y + hh) - 8 - banner_h)}
    st.stream_r = stream_r

    draw_header(st, sid, header_r, ctx, rs, skey)

    -- stream layout
    local content_w = math.max(80, stream_r.w - pad * 2 - 8)
    local entries = reader and reader.entries or {}
    local cache = st.cache
    if cache.w ~= content_w or cache.font ~= font_key or cache.reader ~= reader then
        st.cache = {w = content_w, font = font_key, reader = reader, items = {}}
        cache = st.cache
    end
    local items = cache.items
    if reader and reader.dropped ~= cache.dropped then
        local first_uid = entries[1] and entries[1].uid or 0
        for uid in pairs(items) do
            if uid < first_uid then items[uid], st.expanded[uid] = nil, nil end
        end
        cache.dropped = reader.dropped
    end
    local y = 12
    local laid = {}
    if reader and (reader.dropped > 0 or reader.truncated_head) then
        laid[#laid + 1] = {y = y, l = {h = lh, ops = {{k = "text", x = math.floor((content_w - tw("Earlier history not shown")) / 2), y = 0,
            s = "Earlier history not shown", c = "dim"}}}}
        y = y + lh + 12
    end
    local prev
    local users = 0
    local turn_header = {h = lh, ops = {
        {k = "circle", x = 5, y = math.floor(lh / 2), r = 4, c = ctx.hcolor},
        {k = "text", x = 16, y = 0, s = ctx.label, c = "muted", bold = true},
    }}
    for i, e in ipairs(entries) do
        if e.role == "user" then users = users + 1 end
        if visible(e, entries, i) then
            -- agent turn header before the first reply item after a prompt
            if e.role ~= "user" and e.role ~= "meta" and e.role ~= "system" and (not prev or prev.role == "user") then
                y = y + (prev and 16 or 0)
                laid[#laid + 1] = {y = y, l = turn_header}
                y = y + lh
                prev = {role = "header"}
            end
            local ex = st.expanded[e.uid] and true or false
            local c = items[e.uid]
            if not c or c.v ~= e.v or c.ex ~= ex or c.prev_role ~= (prev and prev.role) then
                c = layout_entry(e, content_w, ctx, st, prev)
                c.v, c.ex, c.prev_role = e.v, ex, prev and prev.role
                items[e.uid] = c
            end
            y = y + gap_before(e, prev)
            laid[#laid + 1] = {y = y, l = c, uid = e.uid}
            y = y + c.h
            prev = e
        end
    end
    st.user_count = users
    -- optimistic bubble for a just-sent prompt until the transcript shows it
    if st.pending and users > st.pending.users then st.pending = nil end
    if st.pending then
        local pl = layout_entry({role = "user", text = st.pending.text, uid = -1}, content_w, ctx, st, prev)
        y = y + 16
        laid[#laid + 1] = {y = y, l = pl, faded = true}
        y = y + pl.h
    end
    -- live working indicator
    if skey == "working" and (not prev or prev.role ~= "thinking" or prev.text ~= "") then
        y = y + 10
        local dots = ("●"):rep(1 + (math.floor(os.clock() * 3) % 3))
        laid[#laid + 1] = {y = y, l = {h = lh, ops = {{k = "text", x = 0, y = 0, s = ctx.label .. " is working " .. dots, c = "dim"}}}}
        y = y + lh
    end
    local content_h = y + 16

    -- empty state: explain why, offer the agent picker and the way back
    st.notice = nil
    if not reader then
        local msg, sub = M.notice_text(sid, harness, rs)
        st.notice = msg
        draw_notice(st, sid, stream_r, ctx, msg, sub, harness)
    end

    -- scrolling
    local max_scroll = math.max(0, content_h - stream_r.h)
    if not st.follow and st.last_reader == reader and reader and st.last_rev ~= reader.rev then
        for _, item in ipairs(laid) do
            if item.uid and item.uid == st.anchor_uid then
                st.scroll = st.scroll + item.y - st.anchor_y
                break
            end
        end
    end
    if st.follow then
        if st.to_bottom and max_scroll - st.scroll > 2 then
            st.scroll = st.scroll + math.ceil((max_scroll - st.scroll) * 0.45)
            d.request_animation_frame()
        else
            st.scroll, st.to_bottom = max_scroll, false
        end
    else
        st.to_bottom = false
    end
    st.scroll = math.max(0, math.min(max_scroll, st.scroll or 0))
    if st.check_follow then
        st.check_follow = false
        st.follow = st.scroll >= max_scroll - 2
    end
    st.max_scroll, st.content_h = max_scroll, content_h
    if st.follow or st.last_reader ~= reader then st.unseen = false
    elseif reader and reader.rev ~= st.last_rev then st.unseen = true end
    st.last_reader, st.last_rev = reader, reader and reader.rev

    st.hit_rects = {}
    d.push_clip(stream_r.x, stream_r.y, stream_r.w, stream_r.h)
    local ox = stream_r.x + pad
    local oy = stream_r.y - st.scroll
    st.anchor_uid = nil
    for _, it in ipairs(laid) do
        local top = oy + it.y
        if top + it.l.h >= stream_r.y and top <= stream_r.y + stream_r.h then
            if not st.anchor_uid and it.uid then st.anchor_uid, st.anchor_y = it.uid, it.y end
            run_ops(st, it.l.ops, ox, top, stream_r)
            if it.faded then d.rect(ox, top, content_w, it.l.h, with_alpha(th.editor_bg, 0x77)) end
        end
    end
    -- scrollbar
    if max_scroll > 0 then
        local th_h = math.max(24, math.floor(stream_r.h * stream_r.h / content_h))
        local ty = stream_r.y + math.floor((stream_r.h - th_h) * st.scroll / max_scroll)
        d.rect(stream_r.x + stream_r.w - 6, ty, 4, th_h, th.scrollbar, 2)
    end
    d.pop_clip()

    -- jump to latest
    st.jump_r = nil
    if not st.follow and max_scroll - st.scroll > 4 then
        local lbl = st.unseen and "↓ New messages" or "↓ Jump to latest"
        local w = tw(lbl) + 24
        local jx = stream_r.x + math.max(0, stream_r.w - w - pad)
        local jy = stream_r.y + stream_r.h - lh - 18
        d.shadow(jx, jy, w, lh + 10, 8, 8, th.shadow)
        local hit = pill("hv_jump", jx, jy, lbl, st.unseen and th.accent or th.ink, th.panel_bg, th.border_hi)
        st.jump_r = {x = jx, y = jy, w = w, h = lh + 10}
        if hit.clicked then
            st.follow, st.to_bottom, st.unseen = true, true, false
            d.request_animation_frame()
        end
    end

    -- blocked banner
    if banner_h > 0 then
        local br = {x = comp_r.x, y = comp_r.y - banner_h - 4, w = comp_r.w, h = banner_h}
        d.border(br.x, br.y, br.w, br.h, with_alpha(th.attention, 0x1e), 8, 1, with_alpha(th.attention, 0x88))
        local msg = "Waiting for approval in the terminal"
        d.text(br.x + 12, br.y + 8, T.truncate(msg, br.w - 150), th.attention)
        local bl = "Open terminal"
        local b = T.button("hv_blocked_raw", {x = br.x + br.w - tw(bl) - 30, y = br.y + 4, w = tw(bl) + 22, h = lh + 8}, bl, {
            bg = th.hover_bg, fg = th.ink, radius = 6,
        })
        if b.clicked then M.set_mode(sid, "raw"); focus_leaf(sid) end
    end

    st.comp_rows = draw_composer(st, sid, comp_r, focused, ctx, rows)
    st.comp_r = comp_r
end

function M.on_event(st, ev)
    if not st or not st._hv then
        -- Root-level hook: Alt+V fallback when there is no command registry.
        if not (side2.commands and side2.commands.get and side2.commands.get("harness.toggle_view"))
            and ev.kind == "key" and ev.alt and not ev.ctrl and (ev.key == "V" or ev.key == "v") then
            return M.toggle_focused() ~= nil
        end
        return false
    end
    local r = st.rect
    if not r then return false end
    local sid = st.sid
    if ev.kind == "wheel" then
        if not T.inside(r, ev.x, ev.y) then return false end
        if st.stream_r and T.inside(st.stream_r, ev.x, ev.y) then
            local max_scroll = st.max_scroll or 0
            if max_scroll > 0 then
                st.scroll = math.max(0, math.min(max_scroll, (st.scroll or 0) - math.floor((ev.delta or 0) * 48)))
                st.follow = st.scroll >= max_scroll - 2
            end
        end
        return true -- never scroll the hidden PTY underneath
    elseif ev.kind == "down" then
        if T.menu_open and T.menu_open() then return false end
        if (ev.button or 1) == 1 and T.inside(r, ev.x, ev.y) then
            focus_leaf(sid)
            return true
        end
        return false
    elseif ev.kind == "key" or ev.kind == "text" then
        local info = api_info()
        if not (info.focus == "terminal" and info.session == sid) then return false end
        if M.mode(sid) ~= "chat" then return false end
        if ev.kind == "text" then
            local s = ev.key or ev.text or ""
            if s == "" then return true end
            comp_insert(st.comp, s)
            st.hist_idx = nil
            return true
        end
        return composer_key(st, sid, ev)
    end
    return false
end

---------------------------------------------------------------------------
-- leaf entrypoint + raw-mode pill
---------------------------------------------------------------------------
function M.draw_pill(dd, r, sid)
    local th = T.theme
    local _, lh = d.measure_text("M")
    local seg = {"Chat", "Terminal"}
    local w1, w2 = tw(seg[1]) + 16, tw(seg[2]) + 16
    local w, h = w1 + w2 + 4, lh + 6
    local x, y = r.x + r.w - w - 12, r.y + 8
    if r.w < w + 40 or r.h < h + 20 then return nil end
    local hit = ui.hit("hv_pill_" .. sid, x, y, w, h)
    local hot = hit.hovered
    if hot and ui.set_cursor then ui.set_cursor("pointer") end
    local a = hot and 0xf0 or 0xa0
    d.border(x, y, w, h, with_alpha(th.panel_bg, a), math.floor(h / 2), 1, with_alpha(hot and th.accent or th.panel_border, a))
    d.text(x + 10, y + 3, seg[1], hot and th.accent or with_alpha(th.muted, a))
    d.rect(x + w1 + 1, y + 2, w2 + 1, h - 4, with_alpha(th.active_bg, a), math.floor((h - 4) / 2))
    d.text(x + w1 + 9, y + 3, seg[2], with_alpha(th.ink, a))
    if hit.clicked then
        M.set_mode(sid, "chat")
        focus_leaf(sid)
    end
    local rect = {x = x, y = y, w = w, h = h}
    shared.pill_rects = shared.pill_rects or {}
    shared.pill_rects[sid] = rect
    return rect
end

function M.draw_leaf(s, dd, r, sid, node, summary, info)
    if M.is_active(sid, node, summary) then
        shared.nodes[sid] = node
        if side2.commands and side2.commands.get and not side2.commands.get("harness.toggle_view") then M.register(s) end
        ui.mount("harness_view_" .. tostring(sid), r, SELF_PATH, sid, node, summary, info)
        return true
    end
    if not M.should_offer(node, summary) then
        if eligible(node, summary) then shared.nodes[sid] = node end
        return false
    end
    shared.nodes[sid] = node
    -- self-heal if init.lua has not registered the toggle (or commands reloaded)
    if side2.commands and side2.commands.get and not side2.commands.get("harness.toggle_view") then M.register(s) end
    M.draw_pill(dd, r, sid)
    return false
end

---------------------------------------------------------------------------
-- commands
---------------------------------------------------------------------------
local function focused_leaf()
    local info = api_info()
    local sid = info.focus == "terminal" and info.session or nil
    local node
    local ok, ws = pcall(function() return side2.spaces.state() end)
    if ok and ws then
        local sp
        for _, x in ipairs(ws.spaces or {}) do if x.id == ws.active_space_id then sp = x end end
        for _, tab in ipairs(ws.tabs or {}) do
            if sp and tab.id == sp.active_tab_id then
                for _, n in ipairs(tab.nodes or {}) do
                    if not n.is_split and sid and n.session_id == sid then node = n end
                end
                if not node and not sid then
                    local n = tab.nodes and tab.nodes[tab.active_leaf or 0]
                    if n and not n.is_split and n.kind ~= "editor" then node = n; sid = n.session_id end
                end
            end
        end
    end
    if not sid or sid == 0 then return nil end
    return sid, node or shared.nodes[sid] or {kind = "terminal", session_id = sid}
end

-- Toggle the focused terminal between chat and raw PTY. Never silent: returns
-- the new mode, or "notice" after telling the user why nothing could toggle.
function M.toggle_focused()
    local sid, node = focused_leaf()
    if not sid then
        notify("Chat view: focus an agent terminal first (Claude Code, Codex or Antigravity)")
        return "notice"
    end
    if view(sid).mode == "chat" then
        local mode = M.toggle(sid)
        shared.forced[sid] = nil
        focus_leaf(sid)
        return mode
    end
    if not eligible(node, nil) then
        notify("Chat view: this pane is not a live terminal")
        return "notice"
    end
    if is_remote() and not has_remote_tail() then
        -- still switch: the view explains that this daemon cannot stream
        shared.forced[sid] = true
        notify("Chat view needs transcript support from the daemon on " .. host_name())
    elseif not M.should_offer(node, nil) then
        -- not detected yet: ask the daemon on demand, else show the picker
        local f = find_transcript(sid, nil, leaf_cwd(node, nil), ext_session_id(node, nil, status_of(sid)))
        if f and f.harness then
            shared.readers[sid] = nil
            notify("Chat view: found " .. (HT.LABELS[f.harness] or f.harness) .. " session")
        else
            shared.forced[sid] = true
            notify("No Claude / Codex / Antigravity session detected in this pane: pick one or press "
                .. toggle_shortcut() .. " to go back")
        end
    end
    local mode = M.set_mode(sid, "chat")
    focus_leaf(sid)
    return mode
end

function M.register(s)
    local C = side2.commands
    if not C or not C.register then return end
    C.register("harness.toggle_view", {
        title = "Toggle Agent Chat View / Raw Terminal",
        category = "Agents",
        shortcut = "Alt+V",
        chords = {"Space f v", "Alt+Space v"},
        run = function() return M.toggle_focused() ~= nil end,
    })
end

return M
