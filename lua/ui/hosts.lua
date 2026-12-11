-- Host-agnostic fleet loader for SIDE2.
-- Combines three composable layers (later overrides earlier by id):
--   1. Optional Switchyard auto-discovery (`switchyard hosts` JSON, auto_connect = false by default)
--   2. Shared fleet roster (`$SIDE2_FLEET_FILE` or `~/.config/side2/fleet.lua`, syncable across hosts)
--   3. Per-machine overrides (`~/.config/side2/hosts.lua`, edited by "+ Add Host" UI)
--
-- Self-host detection: any entry matching this machine's hostname is NOT added
-- as an SSH remote; instead its label is applied to the local host via
-- side2.hosts.set_local_label() so the sidebar looks identical on every host.

local M = {}

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function short_host(name)
    local h = trim(name):lower()
    if h == "" then return "" end
    local at = h:find("@", 1, true)
    if at then h = h:sub(at + 1) end
    local colon = h:find(":", 1, true)
    if colon then h = h:sub(1, colon - 1) end
    local dot = h:find(".", 1, true)
    if dot and not h:match("^%d+%.%d+%.%d+%.%d+$") then
        h = h:sub(1, dot - 1)
    end
    return h
end

function M.local_hostname()
    if M._hostname_override ~= nil then return short_host(M._hostname_override) end
    if side2.system and side2.system.hostname then
        local ok, h = pcall(side2.system.hostname)
        if ok and type(h) == "string" and trim(h) ~= "" then
            return short_host(h)
        end
    end
    local env = os.getenv("HOSTNAME")
    if env and trim(env) ~= "" then return short_host(env) end
    for _, path in ipairs({"/proc/sys/kernel/hostname", "/etc/hostname"}) do
        local f = io.open(path, "r")
        if f then
            local line = f:read("*l")
            f:close()
            if line and trim(line) ~= "" then return short_host(line) end
        end
    end
    return "local"
end

function M.is_self(spec, self_name)
    local me = short_host(self_name or M.local_hostname())
    if me == "" or me == "local" or type(spec) ~= "table" then return false end
    local candidates = {
        spec.id,
        spec.hostname,
        spec.expected_hostname,
        spec.label,
        spec.ssh,
    }
    for _, c in ipairs(candidates) do
        if type(c) == "string" and c ~= "" then
            local sc = short_host(c)
            if sc ~= "" and sc == me then return true end
        end
    end
    return false
end

local function read_lua_table(src, chunk_name)
    if type(src) ~= "string" or trim(src) == "" then return nil end
    local fn, lerr = loadstring(src, chunk_name or "@hosts.lua")
    if not fn then return nil, lerr end
    local ok, res = pcall(fn)
    if not ok then return nil, res end
    if type(res) ~= "table" then return nil, chunk_name .. " must return a table" end
    return res, nil
end

local function configured_local_hosts()
    if M._hosts_read_override then
        local src = M._hosts_read_override()
        if not src then return {} end
        return assert(read_lua_table(src, "@hosts.lua"))
    end
    if not (side2.system and side2.system.config_read) then return {} end
    local src = side2.system.config_read("hosts.lua")
    if not src then return {} end
    return assert(read_lua_table(src, "@hosts.lua"))
end

-- Read shared fleet.lua (either $SIDE2_FLEET_FILE or ~/.config/side2/fleet.lua).
-- Accepts either a plain list of host specs, or { hosts = {...}, switchyard = bool, switchyard_auto_connect = bool }.
function M.read_fleet()
    local src
    if M._fleet_read_override then
        src = M._fleet_read_override()
    else
        local env_path = os.getenv("SIDE2_FLEET_FILE")
        if env_path and env_path ~= "" then
            local f = io.open(env_path, "r")
            if f then src = f:read("*a"); f:close() end
        end
        if not src and side2.system and side2.system.config_read then
            src = side2.system.config_read("fleet.lua")
        end
    end
    if not src then return {hosts = {}, switchyard = true, switchyard_auto_connect = false} end
    local tbl, err = read_lua_table(src, "@fleet.lua")
    if not tbl then
        return {hosts = {}, switchyard = true, switchyard_auto_connect = false, error = tostring(err)}
    end
    if type(tbl.hosts) == "table" then
        return {
            hosts = tbl.hosts,
            switchyard = tbl.switchyard ~= false,
            switchyard_auto_connect = tbl.switchyard_auto_connect == true,
        }
    end
    return {hosts = tbl, switchyard = true, switchyard_auto_connect = false}
end

local function load_json_decoder()
    if side2.ui and side2.ui.load then
        local ok, h = pcall(side2.ui.load, "herdr.lua")
        if ok and h and h.json_decode then return h.json_decode end
    end
    local root = os.getenv("SIDE2_ROOT")
    if root then
        local ok, h = pcall(dofile, root .. "/lua/ui/herdr.lua")
        if ok and h and h.json_decode then return h.json_decode end
    end
    return nil
end

local function run_cmd(cmd)
    if M._exec then return M._exec(cmd) end
    local p = io.popen(cmd)
    if not p then return nil, "failed to run command" end
    local out = p:read("*a") or ""
    p:close()
    return out, nil
end

function M.parse_switchyard_hosts(raw, auto_connect)
    if type(raw) ~= "string" or trim(raw) == "" then return {} end
    local decode = load_json_decoder()
    if not decode then return {} end
    -- Strip any trailing SSH connection banner lines after the JSON object.
    local start_idx = raw:find("{", 1, true)
    if not start_idx then return {} end
    local data = decode(raw:sub(start_idx))
    if type(data) ~= "table" or type(data.hosts) ~= "table" then return {} end
    local out = {}
    for _, h in ipairs(data.hosts) do
        if type(h) == "table" and h.platform == "linux" and type(h.collector) == "table"
            and h.collector.transport == "ssh" and type(h.collector.target) == "string"
            and h.collector.target ~= "" and type(h.id) == "string" and h.id ~= "" then
            out[#out + 1] = {
                id = h.id,
                label = (type(h.id) == "string" and h.id ~= "") and h.id or h.name,
                ssh = h.collector.target,
                hostname = h.collector.expected_hostname or h.id,
                auto_connect = auto_connect == true,
                source = "switchyard",
            }
        end
    end
    return out
end

function M.discover_switchyard(force, auto_connect)
    if os.getenv("SIDE2_NO_SWITCHYARD") == "1" then return {} end
    local now = os.time()
    if not force and M._sy_cache and (now - (M._sy_cache_at or 0)) < 120 then
        return M._sy_cache
    end
    local cmd
    if M._exec then
        cmd = "switchyard hosts"
    else
        local check = io.popen("command -v switchyard 2>/dev/null")
        local bin = check and trim(check:read("*a") or "") or ""
        if check then check:close() end
        if bin == "" then
            M._sy_cache, M._sy_cache_at = {}, now
            return {}
        end
        cmd = "timeout 3 switchyard hosts 2>/dev/null"
    end
    local raw = run_cmd(cmd)
    local parsed = M.parse_switchyard_hosts(raw or "", auto_connect)
    M._sy_cache, M._sy_cache_at = parsed, now
    return parsed
end

-- Serialize one host entry for hosts.lua / fleet.lua.
local function entry(h)
    local fields = {"id = " .. string.format("%q", h.id)}
    for _, key in ipairs({"label", "ssh", "hostname"}) do
        if h[key] and h[key] ~= "" then
            fields[#fields + 1] = key .. " = " .. string.format("%q", h[key])
        end
    end
    if h.cmd then
        local args = {}
        for i, arg in ipairs(h.cmd) do args[i] = string.format("%q", arg) end
        fields[#fields + 1] = "cmd = {" .. table.concat(args, ", ") .. "}"
    end
    if h.auto_connect ~= nil then fields[#fields + 1] = "auto_connect = " .. tostring(h.auto_connect) end
    if h.disabled then fields[#fields + 1] = "disabled = true" end
    return "    {" .. table.concat(fields, ", ") .. "},"
end

function M.edit(id, spec)
    if id == "" or id == "local" then return end
    if not os.getenv("SIDE2_NO_USER_CONFIG") then
        local lines = {"return {"}
        for _, h in ipairs(configured_local_hosts()) do
            if h.id ~= id then lines[#lines + 1] = entry(h) end
        end
        if spec then lines[#lines + 1] = entry(spec) end
        lines[#lines + 1] = "}\n"
        if side2.system and side2.system.config_write then
            side2.system.config_write("hosts.lua", table.concat(lines, "\n"))
        end
    end
    if spec then
        if side2.hosts and side2.hosts.add then side2.hosts.add(spec) end
    else
        if side2.hosts and side2.hosts.remove then side2.hosts.remove(id) end
    end
end

-- Promote a host (e.g. Switchyard-discovered) into shared fleet.lua with auto_connect = true.
function M.save_to_fleet(spec)
    if type(spec) ~= "table" or type(spec.id) ~= "string" or spec.id == "" then return false end
    if os.getenv("SIDE2_NO_USER_CONFIG") then return false end
    local fleet = M.read_fleet()
    local next_hosts = {}
    local replaced = false
    for _, h in ipairs(fleet.hosts or {}) do
        if type(h) == "table" and h.id == spec.id then
            next_hosts[#next_hosts + 1] = spec
            replaced = true
        elseif type(h) == "table" then
            next_hosts[#next_hosts + 1] = h
        end
    end
    if not replaced then next_hosts[#next_hosts + 1] = spec end
    local lines = {"return {"}
    for _, h in ipairs(next_hosts) do lines[#lines + 1] = entry(h) end
    lines[#lines + 1] = "}\n"
    local content = table.concat(lines, "\n")
    local env_path = os.getenv("SIDE2_FLEET_FILE")
    if env_path and env_path ~= "" then
        local f = io.open(env_path, "wb")
        if f then f:write(content); f:close() end
    elseif side2.system and side2.system.config_write then
        side2.system.config_write("fleet.lua", content)
    end
    if side2.ui and side2.ui.load then
        local ok, cs = pcall(side2.ui.load, "config_sync.lua")
        if ok and cs and cs.broadcast_file then
            pcall(cs.broadcast_file, "fleet.lua", content)
        end
    end
    if not M.is_self(spec) and side2.hosts and side2.hosts.add then
        side2.hosts.add(spec)
    end
    return true
end

-- Resolve merged fleet view (pure helper, easy to test).
-- Returns: remotes (ordered list), self_label (string), meta_by_id (table)
function M.resolve_fleet(opts)
    opts = opts or {}
    local self_name = M.local_hostname()
    local by_id, order = {}, {}
    local function merge_list(list, source)
        for _, h in ipairs(list or {}) do
            if type(h) == "table" and type(h.id) == "string" and h.id ~= "" and h.id ~= "local" then
                local existing = by_id[h.id]
                if not existing then
                    order[#order + 1] = h.id
                    existing = {id = h.id}
                    by_id[h.id] = existing
                end
                for k, v in pairs(h) do existing[k] = v end
                if source then existing.source = h.source or source end
            end
        end
    end

    local fleet = opts.fleet or M.read_fleet()
    if opts.switchyard_hosts then
        merge_list(opts.switchyard_hosts, "switchyard")
    elseif fleet.switchyard ~= false and not opts.skip_switchyard then
        merge_list(M.discover_switchyard(opts.force_switchyard, fleet.switchyard_auto_connect), "switchyard")
    end
    merge_list(fleet.hosts, "fleet")

    local ok_local, local_list = true, opts.local_hosts
    if local_list == nil then
        ok_local, local_list = pcall(configured_local_hosts)
        if not ok_local then local_list = {} end
    end
    merge_list(local_list, "hosts")

    local self_label = self_name ~= "local" and self_name or "Local"
    local remotes = {}
    local meta = {}
    for _, id in ipairs(order) do
        local h = by_id[id]
        if h and not h.disabled then
            if M.is_self(h, self_name) then
                self_label = h.label or h.id or self_label
            else
                if h.auto_connect == nil then h.auto_connect = (h.source ~= "switchyard") end
                remotes[#remotes + 1] = h
                meta[h.id] = h
            end
        end
    end
    table.sort(remotes, function(a, b)
        return (a.label or a.id):lower() < (b.label or b.id):lower()
    end)
    return remotes, self_label, meta
end

function M.local_label()
    return M._local_label or (M.local_hostname() ~= "local" and M.local_hostname() or "Local")
end

function M.display_label(host)
    if not host then return "Local" end
    if host.id == "local" then
        if host.label and host.label ~= "" and host.label ~= "Local" then return host.label end
        return M.local_label()
    end
    return (host.label and host.label ~= "") and host.label or host.id
end

function M.meta_for(id)
    return M._meta and M._meta[id] or nil
end

function M.reload(s, opts)
    opts = opts or {}
    if not side2.hosts or os.getenv("SIDE2_NO_USER_CONFIG") then return end
    local remotes, self_label, meta = M.resolve_fleet(opts)
    M._local_label = self_label
    M._meta = meta
    if side2.hosts.set_local_label and self_label and self_label ~= "" then
        pcall(side2.hosts.set_local_label, self_label)
    end
    local ids = {}
    for _, h in ipairs(remotes) do
        ids[h.id] = true
        side2.hosts.add(h)
    end
    if s then
        for id in pairs(s.configured_hosts or {}) do
            if not ids[id] then side2.hosts.remove(id) end
        end
        s.configured_hosts = ids
    end
end

function M.register_commands(s, C)
    if not C or not C.register then return end
    C.register("hosts.sync_switchyard", {
        title = "Fleet: Refresh Switchyard Hosts",
        category = "Hosts",
        run = function()
            M.reload(s, {force_switchyard = true})
        end,
    })
end

return M
