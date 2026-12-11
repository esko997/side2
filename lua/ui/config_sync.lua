-- Lightweight Last-Writer-Wins Config Chatter across online SIDE2 hosts.
-- Syncs portable user configs (`keybinds.lua`, `preferences.lua`, `fleet.lua`,
-- `themes/*.lua`) over the existing authenticated side2d SSH connections.
-- Per-machine font config (`settings.lua`) and per-machine `hosts.lua` stay local.

local M = {}

local function now_ms()
    if side2.system and side2.system.now_ms then
        local ok, v = pcall(side2.system.now_ms)
        if ok and type(v) == "number" and v > 0 then return math.floor(v) end
    end
    return os.time() * 1000
end

function M.is_allowed(relpath)
    if type(relpath) ~= "string" then return false end
    if relpath == "keybinds.lua" or relpath == "preferences.lua" or relpath == "fleet.lua" then
        return true
    end
    local name = relpath:match("^themes/([A-Za-z0-9][A-Za-z0-9._-]*%.lua)$")
    if name and not name:find("..", 1, true) then return true end
    return false
end

function M.is_enabled()
    if os.getenv("SIDE2_NO_USER_CONFIG") and not M._allow_in_tests then return false end
    if side2._settings and side2._settings.sync_config_across_hosts == false then return false end
    local H = side2.hosts
    return H ~= nil and type(H.config_manifest) == "function"
        and type(H.config_get) == "function" and type(H.config_put) == "function"
end

function M.connected_hosts()
    local out, seen = {"local"}, {["local"] = true}
    local H = side2.hosts
    if not H then return out end
    local list = (type(H.list) == "function" and H.list())
        or (type(H.all_spaces) == "function" and H.all_spaces()) or {}
    for _, h in ipairs(list) do
        if type(h) == "table" and type(h.id) == "string" and h.id ~= "" and not seen[h.id] then
            if h.status == "connected" then
                seen[h.id] = true
                out[#out + 1] = h.id
            end
        end
    end
    table.sort(out)
    return out
end

function M.apply_relpath(s, relpath)
    if M._applying then return end
    M._applying = true
    pcall(function()
        if relpath == "keybinds.lua" then
            if side2.commands and side2.commands.load_user_keybinds then
                side2.commands.load_user_keybinds()
            end
        elseif relpath == "preferences.lua" then
            if side2.ui and side2.ui.load then
                local smod = side2.ui.load("panes/settings.lua")
                if smod and smod.load_preferences then
                    smod.load_preferences()
                elseif smod and smod.load_settings then
                    smod.load_settings()
                end
            end
        elseif relpath == "fleet.lua" then
            if side2.ui and side2.ui.load then
                local hmod = side2.ui.load("hosts.lua")
                if hmod and hmod.reload then hmod.reload(s) end
            end
        elseif relpath:match("^themes/.+%.lua$") then
            if side2.ui and side2.ui.load then
                local tmod = side2.ui.load("themes.lua")
                if tmod and tmod.reload then tmod.reload() end
            end
        end
    end)
    M._applying = false
end

local function is_newer_winner(a, b)
    if not b then return true end
    local ma, mb = tonumber(a.mtime_ms) or 0, tonumber(b.mtime_ms) or 0
    if ma ~= mb then return ma > mb end
    return tostring(a.sha256 or "") > tostring(b.sha256 or "")
end

-- Compare manifests across `local` + all connected hosts and propagate the newest
-- version of each allowed config file (loop-proof: identical sha256 is a no-op).
function M.sync_all(s)
    local stats = {pulled = 0, pushed = 0, applied = {}}
    if not M.is_enabled() then return stats end
    local hosts = M.connected_hosts()
    if #hosts < 2 then return stats end

    local H = side2.hosts
    local responding = {}
    local files = {} -- relpath -> { [host_id] = meta }
    for _, hid in ipairs(hosts) do
        local ok, manifest = pcall(H.config_manifest, hid)
        if ok and type(manifest) == "table" then
            responding[#responding + 1] = hid
            for _, meta in ipairs(manifest) do
                if type(meta) == "table" and M.is_allowed(meta.relpath) then
                    files[meta.relpath] = files[meta.relpath] or {}
                    files[meta.relpath][hid] = meta
                end
            end
        end
    end
    if #responding < 2 then return stats end

    local relpaths = {}
    for rp in pairs(files) do relpaths[#relpaths + 1] = rp end
    table.sort(relpaths)

    for _, rp in ipairs(relpaths) do
        local per_host = files[rp]
        local win_hid, win_meta
        for _, hid in ipairs(responding) do
            local m = per_host[hid]
            if m and is_newer_winner(m, win_meta) then
                win_hid, win_meta = hid, m
            end
        end
        if win_hid and win_meta then
            local targets = {}
            for _, hid in ipairs(responding) do
                if hid ~= win_hid then
                    local cur = per_host[hid]
                    if not cur or cur.sha256 ~= win_meta.sha256 then
                        targets[#targets + 1] = hid
                    end
                end
            end
            if #targets > 0 then
                local ok_get, data = pcall(H.config_get, win_hid, rp)
                if ok_get and type(data) == "table" and type(data.content) == "string" then
                    local ts = tonumber(data.mtime_ms) or tonumber(win_meta.mtime_ms) or now_ms()
                    for _, hid in ipairs(targets) do
                        local ok_put, res = pcall(H.config_put, hid, rp, ts, data.content)
                        if ok_put and res ~= false then
                            if hid == "local" then
                                stats.pulled = stats.pulled + 1
                                stats.applied[#stats.applied + 1] = rp
                            else
                                stats.pushed = stats.pushed + 1
                            end
                        end
                    end
                end
            end
        end
    end

    for _, rp in ipairs(stats.applied) do
        M.apply_relpath(s, rp)
    end
    return stats
end

-- Immediately fan out a freshly saved config file to every currently connected host.
function M.broadcast_file(relpath, content, mtime_ms)
    if M._applying or not M.is_allowed(relpath) or type(content) ~= "string" then return 0 end
    if not M.is_enabled() then return 0 end
    local ts = tonumber(mtime_ms) or now_ms()
    local H = side2.hosts
    local sent = 0
    for _, hid in ipairs(M.connected_hosts()) do
        if hid ~= "local" then
            local ok, res = pcall(H.config_put, hid, relpath, ts, content)
            if ok and res ~= false then sent = sent + 1 end
        end
    end
    return sent
end

-- Cheap per-frame hook: syncs when the set of connected hosts changes, and drains
-- live ConfigChanged push notifications from local or remote daemons.
function M.poll(s)
    if not M.is_enabled() then return end
    local hosts = M.connected_hosts()
    local sig = table.concat(hosts, ",")
    if sig ~= M._last_host_sig then
        M._last_host_sig = sig
        if #hosts >= 2 then
            M.sync_all(s)
        end
    end
    local H = side2.hosts
    if type(H.config_changes) == "function" then
        local ok, changes = pcall(H.config_changes)
        if ok and type(changes) == "table" and #changes > 0 then
            local need_sync = false
            local local_applied = {}
            for _, ch in ipairs(changes) do
                if type(ch) == "table" and M.is_allowed(ch.relpath) then
                    if ch.host == "local" then
                        local_applied[ch.relpath] = true
                    else
                        need_sync = true
                    end
                end
            end
            for rp in pairs(local_applied) do
                M.apply_relpath(s, rp)
            end
            if need_sync then
                M.sync_all(s)
            end
        end
    end
end

function M.register_commands(s, C)
    if not C or not C.register then return end
    C.register("config.sync_now", {
        title = "Fleet: Sync Config Across Hosts Now",
        category = "Hosts",
        run = function()
            M.sync_all(s)
        end,
    })
end

return M
