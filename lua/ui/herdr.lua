-- Non-invasive Herdr Live Bridge via the official `hc` (`herdr-core`) CLI.
-- Read-only discovery (`hc ls --all`, `hc get <addr>`) and official TTY attach
-- (`hc attach <addr>`), so live Herdr sessions stay untouched when detaching.
local api = side2.state
local spaces = side2.spaces

local M = {}

-- Minimal RFC-8259 JSON decoder (pure LuaJIT, no external deps).
function M.json_decode(str)
    if type(str) ~= "string" then return nil, "expected string" end
    local pos, len = 1, #str
    local function skip_ws()
        local _, e = str:find("^[ \t\r\n]*", pos)
        if e then pos = e + 1 end
    end
    local parse_val
    local function parse_str()
        pos = pos + 1 -- skip opening "
        local out = {}
        while pos <= len do
            local ch = str:sub(pos, pos)
            if ch == '"' then
                pos = pos + 1
                return table.concat(out)
            elseif ch == "\\" then
                pos = pos + 1
                local esc = str:sub(pos, pos)
                pos = pos + 1
                if esc == '"' or esc == "\\" or esc == "/" then out[#out + 1] = esc
                elseif esc == "b" then out[#out + 1] = "\b"
                elseif esc == "f" then out[#out + 1] = "\f"
                elseif esc == "n" then out[#out + 1] = "\n"
                elseif esc == "r" then out[#out + 1] = "\r"
                elseif esc == "t" then out[#out + 1] = "\t"
                elseif esc == "u" then
                    local hex = str:sub(pos, pos + 3)
                    pos = pos + 4
                    local cp = tonumber(hex, 16) or 0x3F
                    if cp < 0x80 then
                        out[#out + 1] = string.char(cp)
                    elseif cp < 0x800 then
                        out[#out + 1] = string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
                    else
                        out[#out + 1] = string.char(
                            0xE0 + math.floor(cp / 4096),
                            0x80 + (math.floor(cp / 64) % 64),
                            0x80 + (cp % 64)
                        )
                    end
                else
                    out[#out + 1] = esc
                end
            else
                local nxt = str:find('["\\]', pos)
                if not nxt then return nil, "unterminated string" end
                out[#out + 1] = str:sub(pos, nxt - 1)
                pos = nxt
            end
        end
        return nil, "unterminated string"
    end
    local function parse_arr()
        pos = pos + 1
        local arr, idx = {}, 1
        skip_ws()
        if str:sub(pos, pos) == "]" then pos = pos + 1; return arr end
        while pos <= len do
            local v, err = parse_val()
            if err then return nil, err end
            arr[idx] = v
            idx = idx + 1
            skip_ws()
            local sep = str:sub(pos, pos)
            if sep == "]" then pos = pos + 1; return arr end
            if sep ~= "," then return nil, "expected ',' or ']' at " .. pos end
            pos = pos + 1
            skip_ws()
        end
        return nil, "unterminated array"
    end
    local function parse_obj()
        pos = pos + 1
        local obj = {}
        skip_ws()
        if str:sub(pos, pos) == "}" then pos = pos + 1; return obj end
        while pos <= len do
            if str:sub(pos, pos) ~= '"' then return nil, "expected string key at " .. pos end
            local k, err = parse_str()
            if err then return nil, err end
            skip_ws()
            if str:sub(pos, pos) ~= ":" then return nil, "expected ':' at " .. pos end
            pos = pos + 1
            skip_ws()
            local v, verr = parse_val()
            if verr then return nil, verr end
            obj[k] = v
            skip_ws()
            local sep = str:sub(pos, pos)
            if sep == "}" then pos = pos + 1; return obj end
            if sep ~= "," then return nil, "expected ',' or '}' at " .. pos end
            pos = pos + 1
            skip_ws()
        end
        return nil, "unterminated object"
    end
    parse_val = function()
        skip_ws()
        if pos > len then return nil, "unexpected EOF" end
        local ch = str:sub(pos, pos)
        if ch == '"' then return parse_str()
        elseif ch == "[" then return parse_arr()
        elseif ch == "{" then return parse_obj()
        elseif str:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
        elseif str:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
        elseif str:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
        else
            local s, e = str:find("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
            if s then
                local n = tonumber(str:sub(s, e))
                pos = e + 1
                return n
            end
            return nil, "unexpected token at " .. pos
        end
    end
    local val, err = parse_val()
    if err then return nil, err end
    return val, nil
end

local function shell_quote(s)
    return "'" .. tostring(s or ""):gsub("'", "'\\''") .. "'"
end

local cached_hc = false

function M.find_hc()
    if M._hc_bin ~= nil then return M._hc_bin end
    if cached_hc ~= false then return cached_hc end
    local env = os.getenv("SIDE2_HC_BIN")
    if env and env ~= "" then
        cached_hc = env
        return cached_hc
    end
    local home = os.getenv("HOME") or ""
    local candidates = {
        home ~= "" and (home .. "/.local/bin/hc") or nil,
        home ~= "" and (home .. "/.local/bin/herdr-core") or nil,
    }
    for _, p in ipairs(candidates) do
        if p then
            local f = io.open(p, "r")
            if f then f:close(); cached_hc = p; return cached_hc end
        end
    end
    local p = io.popen("command -v hc 2>/dev/null")
    if p then
        local out = (p:read("*a") or ""):gsub("%s+$", "")
        p:close()
        if out ~= "" then cached_hc = out; return cached_hc end
    end
    cached_hc = nil
    return nil
end

local function run_cmd(cmd)
    if M._exec then return M._exec(cmd) end
    local p = io.popen(cmd)
    if not p then return nil, "failed to launch hc" end
    local out = p:read("*a") or ""
    p:close()
    return out, nil
end

local function parse_where(where)
    if type(where) ~= "string" or where == "" then return "", "" end
    local sp, tb = where:match("^(.-)%s*/%s*(.+)$")
    if sp then return sp, tb end
    return where, ""
end

local function status_rank(item)
    if item.state ~= "live" then return 50 end
    if item.status == "working" then return 10 end
    if item.status == "done" then return 20 end
    if item.status == "idle" then return 30 end
    return 40
end

function M.list(include_finished)
    local hc = M.find_hc()
    if not hc then
        return {available = false, machines = {}, terminals = {}, error = "hc (herdr-core) not found"}
    end
    local ls_cmd = shell_quote(hc) .. " ls --all 2>/dev/null"
    if not M._exec then ls_cmd = "timeout 2 " .. ls_cmd .. " || " .. ls_cmd end
    local raw, err = run_cmd(ls_cmd)
    if not raw or raw == "" then
        return {available = true, machines = {}, terminals = {}, error = err or "hc ls returned no output (is herdr-core running?)"}
    end
    local data, jerr = M.json_decode(raw)
    if not data or type(data) ~= "table" then
        return {available = true, machines = {}, terminals = {}, error = "invalid hc JSON: " .. tostring(jerr)}
    end
    local machines = data.machines or {}
    local out = {}
    for _, t in ipairs(data.terminals or {}) do
        if include_finished or t.state == "live" then
            local addr = tostring(t.address or "")
            local machine, short_id = addr:match("^([^/]+)/(.+)$")
            if not machine then
                machine = "local"
                short_id = addr
            end
            local where = type(t.where) == "string" and t.where or ""
            local sp_name, tb_name = parse_where(where)
            local name = type(t.name) == "string" and t.name or ""
            local title = where ~= "" and where or (name ~= "" and name or addr)
            out[#out + 1] = {
                address = addr,
                machine = machine,
                short_id = short_id,
                agent = tostring(t.agent or "shell"),
                cwd = tostring(t.cwd or ""),
                where = where,
                space_name = sp_name,
                tab_name = tb_name,
                name = name,
                title = title,
                state = tostring(t.state or "live"),
                status = tostring(t.status or ""),
                turn = tonumber(t.turn) or 0,
            }
        end
    end
    table.sort(out, function(a, b)
        local ra, rb = status_rank(a), status_rank(b)
        if ra ~= rb then return ra < rb end
        if a.machine ~= b.machine then return a.machine < b.machine end
        if a.title ~= b.title then return a.title < b.title end
        return a.address < b.address
    end)
    return {available = true, machines = machines, terminals = out, error = nil}
end

local cached_snapshot = nil
local cached_at = 0

function M.invalidate_cache()
    cached_snapshot = nil
    cached_at = 0
end

function M.is_daemon_running()
    if M._exec then return true end
    local xdg = os.getenv("XDG_RUNTIME_DIR")
    if not xdg or xdg == "" then return false end
    local sock = xdg .. "/herdr-core/default.sock"
    local f, err = io.open(sock, "r")
    if f then f:close(); return true end
    return type(err) == "string" and err:find("No such file", 1, true) == nil
end

function M.cached_list(max_age_sec)
    if not M._exec and not M.is_daemon_running() then
        return {available = false, machines = {}, terminals = {}, error = "herdr-core not running"}
    end
    local ttl = max_age_sec or 12
    local now = os.time()
    if cached_snapshot and (now - cached_at) < ttl then
        return cached_snapshot
    end
    cached_snapshot = M.list(false)
    cached_at = now
    return cached_snapshot
end

local function herdr_dot_rank(dot)
    if dot == "attention" then return 1 end
    if dot == "running" then return 2 end
    if dot == "unread" then return 3 end
    if dot == "idle" then return 4 end
    return 5
end

function M.status_dot(item)
    if not item or item.state ~= "live" then return "exited" end
    if item.status == "blocked" or item.status == "attention" then return "attention" end
    if item.status == "working" then return "running" end
    if item.status == "done" then return "unread" end
    return "idle"
end

-- Group live herdr terminals by machine -> space_name (mirroring Herdr's sidebar breakdown).
function M.grouped_tree(snapshot)
    local snap = snapshot or M.cached_list()
    local machine_map, machine_order = {}, {}
    for _, item in ipairs(snap.terminals or {}) do
        if item.state == "live" then
            local mname = (item.machine and item.machine ~= "") and item.machine or "local"
            local m = machine_map[mname]
            if not m then
                m = {machine = mname, spaces = {}, space_map = {}, count = 0, dot = "idle"}
                machine_map[mname] = m
                machine_order[#machine_order + 1] = m
            end
            local sname = (item.space_name and item.space_name ~= "") and item.space_name or "General"
            local sp = m.space_map[sname]
            if not sp then
                sp = {name = sname, machine = mname, items = {}, dot = "idle"}
                m.space_map[sname] = sp
                m.spaces[#m.spaces + 1] = sp
            end
            sp.items[#sp.items + 1] = item
            m.count = m.count + 1
            local idot = M.status_dot(item)
            if herdr_dot_rank(idot) < herdr_dot_rank(sp.dot) then sp.dot = idot end
            if herdr_dot_rank(idot) < herdr_dot_rank(m.dot) then m.dot = idot end
        end
    end
    table.sort(machine_order, function(a, b) return a.machine:lower() < b.machine:lower() end)
    for _, m in ipairs(machine_order) do
        table.sort(m.spaces, function(a, b) return a.name:lower() < b.name:lower() end)
        m.space_map = nil
    end
    return machine_order, snap
end

function M.find_attached_tab(address, ws)
    if not address or address == "" then return nil end
    ws = ws or (spaces and spaces.state and spaces.state()) or nil
    if not ws or not ws.tabs then return nil end
    local alive_set = {}
    for _, sum in ipairs((api and api.summaries and api.summaries()) or {}) do
        if sum.alive then alive_set[sum.id] = true end
    end
    for _, tab in ipairs(ws.tabs) do
        if tab.labels and tab.labels.herdr_addr == address and tab.labels.source == "herdr" then
            for _, n in ipairs(tab.nodes or {}) do
                if not n.is_split and n.kind == "terminal" and n.session_id and alive_set[n.session_id] then
                    return tab, n.session_id
                end
            end
        end
    end
    return nil
end

function M.attach_or_focus(item, space)
    if not item or not item.address then return nil, "missing item" end
    local existing_tab, existing_sid = M.find_attached_tab(item.address)
    if existing_tab then
        spaces.select(existing_tab.space_id)
        spaces.tab_select(existing_tab.space_id, existing_tab.id)
        if existing_sid then api.terminal(existing_sid) end
        api.focus("terminal")
        return existing_tab.id, nil, true
    end
    local tid, err = M.attach_tab(item, space)
    return tid, err, false
end

function M.get(addr)
    local hc = M.find_hc()
    if not hc then return nil, "hc not found" end
    local raw, err = run_cmd(shell_quote(hc) .. " get " .. shell_quote(addr) .. " 2>/dev/null")
    if not raw or raw == "" then return nil, err or "no output from hc get" end
    return M.json_decode(raw)
end

local function ensure_space(space)
    if space and space.id then return space end
    local ws = spaces.state()
    for _, sp in ipairs(ws.spaces or {}) do
        if sp.id == ws.active_space_id then return sp end
    end
    if ws.spaces and #ws.spaces > 0 then return ws.spaces[1] end
    local sid = spaces.create("Workspace", "", {}, "")
    spaces.select(sid)
    ws = spaces.state()
    for _, sp in ipairs(ws.spaces or {}) do
        if sp.id == sid then return sp end
    end
    return nil
end

local function copy_nodes(nodes)
    local out = {}
    for i, n in ipairs(nodes or {}) do
        local keep = {}
        if n.keep then
            keep = {
                enabled = n.keep.enabled and true or false,
                template = n.keep.template or "",
                cwd = n.keep.cwd or "",
                harness = n.keep.harness or "",
                external_session_id = n.keep.external_session_id or "",
                argv = {},
            }
            for j, a in ipairs(n.keep.argv or {}) do keep.argv[j] = a end
        end
        out[i] = {
            is_split = n.is_split and true or false,
            vertical = n.vertical and true or false,
            ratio = n.ratio or 0.5,
            first = n.first or 1,
            second = n.second or 1,
            kind = n.kind or "terminal",
            session_id = n.session_id or 0,
            buffer_id = n.buffer_id or 0,
            pane_name = n.pane_name or "",
            keep = keep,
        }
    end
    return out
end

local function short_tab_title(item)
    local base = item.tab_name ~= "" and (item.space_name ~= "" and (item.space_name .. "/" .. item.tab_name) or item.tab_name)
        or (item.name ~= "" and item.name or item.address)
    if #base > 28 then base = base:sub(1, 27) .. "…" end
    return "hc: " .. base
end

function M.attach_tab(item, space)
    local hc = M.find_hc()
    if not hc or not item or not item.address or item.address == "" then
        return nil, "missing hc or terminal address"
    end
    local sp = ensure_space(space)
    if not sp then return nil, "no space available" end
    local argv = {hc, "attach", item.address}
    local sid = api.terminal_create("", argv)
    local leaf = {
        is_split = false,
        kind = "terminal",
        session_id = sid,
        keep = {
            enabled = true,
            template = "herdr",
            cwd = "",
            harness = "",
            external_session_id = "",
            argv = argv,
        },
    }
    local tid = spaces.tab_create(sp.id, {
        title = short_tab_title(item),
        pinned = false,
        nodes = {leaf},
        labels = {source = "herdr", herdr_addr = item.address, herdr_machine = item.machine},
        meta = "",
    })
    spaces.tab_select(sp.id, tid)
    api.terminal(sid)
    api.focus("terminal")
    return tid, nil
end

function M.attach_split(item, tab, leaf_idx, vertical)
    local hc = M.find_hc()
    if not hc or not item or not item.address or item.address == "" then
        return false, "missing hc or terminal address"
    end
    if not tab or not tab.nodes or #tab.nodes == 0 then
        local tid, err = M.attach_tab(item, nil)
        return tid ~= nil, err
    end
    local nodes = copy_nodes(tab.nodes)
    local idx = math.max(1, math.min(#nodes, leaf_idx or tab.active_leaf or 1))
    if nodes[idx].is_split then
        for i, n in ipairs(nodes) do
            if not n.is_split then idx = i; break end
        end
    end
    local argv = {hc, "attach", item.address}
    local sid = api.terminal_create("", argv)
    local old_leaf = nodes[idx]
    local new_leaf = {
        is_split = false,
        kind = "terminal",
        session_id = sid,
        keep = {
            enabled = true,
            template = "herdr",
            cwd = "",
            harness = "",
            external_session_id = "",
            argv = argv,
        },
    }
    local first_idx = #nodes + 1
    local second_idx = #nodes + 2
    nodes[first_idx] = old_leaf
    nodes[second_idx] = new_leaf
    nodes[idx] = {
        is_split = true,
        vertical = (vertical ~= false),
        ratio = 0.5,
        first = first_idx,
        second = second_idx,
    }
    spaces.tab_update(tab.id, {
        title = tab.title,
        pinned = tab.pinned,
        active_leaf = second_idx,
        nodes = nodes,
        labels = tab.labels,
        meta = tab.meta,
    })
    api.terminal(sid)
    api.focus("terminal")
    return true, nil
end

-- Extract official harness + resume session ID from `hc get` foreground metadata.
function M.extract_resume(detail, fallback_item)
    local fg = (type(detail) == "table" and type(detail.foreground) == "table") and detail.foreground or {}
    local argv = type(fg.argv) == "table" and fg.argv or {}
    local cwd = (type(fg.cwd) == "string" and fg.cwd ~= "") and fg.cwd
        or (type(detail) == "table" and type(detail.cwd) == "string" and detail.cwd ~= "" and detail.cwd)
        or (fallback_item and fallback_item.cwd) or ""
    local name = tostring(fg.name or (argv[1] and tostring(argv[1]):match("[^/]+$")) or (fallback_item and fallback_item.agent) or ""):lower()

    local harness, ext_id = "", ""
    if name:find("claude", 1, true) then
        harness = "claude"
        for i = 1, #argv - 1 do
            if argv[i] == "--resume" or argv[i] == "-r" then ext_id = tostring(argv[i + 1] or ""); break end
        end
    elseif name:find("codex", 1, true) then
        harness = "codex"
        for i = 1, #argv - 1 do
            if argv[i] == "resume" and argv[i + 1] ~= "--last" then ext_id = tostring(argv[i + 1] or ""); break end
        end
    elseif name == "agy" or name:find("antigravity", 1, true) then
        harness = "agy"
        for i = 1, #argv - 1 do
            if argv[i] == "--resume" then ext_id = tostring(argv[i + 1] or ""); break end
        end
    end

    local resume_argv = {}
    if harness == "claude" then
        resume_argv = ext_id ~= "" and {"claude", "--resume", ext_id} or {"claude"}
    elseif harness == "codex" then
        resume_argv = ext_id ~= "" and {"codex", "resume", ext_id} or {"codex"}
    elseif harness == "agy" then
        resume_argv = ext_id ~= "" and {"agy", "--resume", ext_id} or {"agy"}
    end
    return {
        harness = harness,
        external_session_id = ext_id,
        cwd = cwd,
        argv = resume_argv,
    }
end

-- Create a native SIDE2 Recoverable Card from a Herdr session without disturbing Herdr.
function M.graduate_to_native(item, space)
    if not item or not item.address then return nil, "missing item" end
    local sp = ensure_space(space)
    if not sp then return nil, "no space available" end
    local detail = M.get(item.address)
    local info = M.extract_resume(detail, item)
    local title = (item.tab_name ~= "" and item.tab_name) or (item.name ~= "" and item.name)
        or (info.harness ~= "" and info.harness or item.short_id)
    local leaf = {
        is_split = false,
        kind = "terminal",
        session_id = 0, -- Recoverable card: 1-click official resume when ready!
        keep = {
            enabled = true,
            template = info.harness ~= "" and info.harness or "shell",
            cwd = info.cwd,
            harness = info.harness,
            external_session_id = info.external_session_id,
            argv = info.argv,
        },
    }
    local tid = spaces.tab_create(sp.id, {
        title = title,
        pinned = false,
        nodes = {leaf},
        labels = {source = "herdr_graduated", herdr_addr = item.address, herdr_machine = item.machine},
        meta = "",
    })
    spaces.tab_select(sp.id, tid)
    return tid, info
end

function M.register_commands(s, C)
    if not C or not C.register then return end
    C.register("herdr.picker", {
        title = "Herdr: Attach Live Session…",
        category = "Herdr",
        shortcut = "Ctrl+Shift+H",
        chords = {"Alt+Space h"},
        run = function()
            local ui = side2.ui
            local st = ui and ui.state and ui.state("herdr_picker")
            if st then
                local mod = ui.load("panes/herdr_picker.lua")
                if mod and mod.toggle then mod.toggle(st, s) end
            end
        end,
    })
    C.register("herdr.refresh", {
        title = "Herdr: Refresh Sidebar Sessions",
        category = "Herdr",
        run = function()
            M.invalidate_cache()
            M.cached_list(0)
        end,
    })
end

return M
