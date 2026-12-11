-- Unit tests for Last-Writer-Wins Config Chatter (lua/ui/config_sync.lua)
-- and per-machine font isolation in settings.lua / preferences.lua.
-- Run: SIDE2_ROOT=/path/to/side2 luajit tests/config_sync.lua
local root = assert(os.getenv("SIDE2_ROOT"), "set SIDE2_ROOT")

local function fake_hash(s)
    local h = 2166136261
    for i = 1, #s do
        h = (h * 16777619 + s:byte(i)) % 4294967296
    end
    return string.format("%08x_%d", h, #s)
end

-- Simulated 3-host config store
local stores = {
    ["local"] = {
        ["keybinds.lua"] = {mtime_ms = 1000, content = 'return { ["palette.open"] = "Space F X" }\n'},
        ["themes/amber.lua"] = {mtime_ms = 3000, content = 'return { name = "amber" }\n'},
    },
    ["steam-machine"] = {
        ["keybinds.lua"] = {mtime_ms = 2000, content = 'return { ["palette.open"] = "Space F P" }\n'},
    },
    ["chungus2"] = {
        ["preferences.lua"] = {mtime_ms = 2500, content = 'return { theme = "tokyo-night", focus_follows_mouse = true }\n'},
    },
}
local host_statuses = {
    {id = "steam-machine", status = "connected"},
    {id = "chungus2", status = "disconnected"},
}
local put_log, pending_changes = {}, {}
local applied_keybinds, applied_prefs, applied_themes = 0, 0, 0
local local_font = {family = "Envy Code R", size = 14, ui_family = "Envy Code R", ui_size = 12, ui_scale = 1.0}
local local_files = {
    ["settings.lua"] = 'return { family = "Envy Code R", size = 14, theme = "slate-cyan", focus_follows_mouse = false }\n',
}

local loaded_mods = {}
side2 = {
    _settings = {sync_config_across_hosts = true},
    system = {
        now_ms = function() return 5000 end,
        get_font = function() return local_font end,
        set_font = function(f) local_font = f end,
        config_read = function(name)
            if stores["local"][name] then return stores["local"][name].content end
            return local_files[name]
        end,
        config_write = function(name, content)
            local_files[name] = content
            if stores["local"][name] or name == "preferences.lua" or name == "keybinds.lua" or name == "fleet.lua" then
                stores["local"][name] = {mtime_ms = 5000, content = content}
            end
        end,
    },
    commands = {
        load_user_keybinds = function() applied_keybinds = applied_keybinds + 1 end,
        register = function() end,
        get = function() return nil end,
    },
    ui = {
        load = function(rel)
            if rel == "config_sync.lua" then return loaded_mods.cs end
            if rel == "panes/settings.lua" then return {load_preferences = function() applied_prefs = applied_prefs + 1 end} end
            if rel == "themes.lua" then return {reload = function() applied_themes = applied_themes + 1 end} end
            if rel == "hosts.lua" then return {reload = function() end} end
            error("unexpected load " .. tostring(rel))
        end,
    },
    hosts = {
        list = function() return host_statuses end,
        config_manifest = function(hid)
            local st = stores[hid]
            if not st then return nil, "offline" end
            local out = {}
            for rp, f in pairs(st) do
                out[#out + 1] = {relpath = rp, mtime_ms = f.mtime_ms, sha256 = fake_hash(f.content), size = #f.content}
            end
            return out
        end,
        config_get = function(hid, rp)
            local f = stores[hid] and stores[hid][rp]
            if not f then return nil, "missing" end
            return {relpath = rp, mtime_ms = f.mtime_ms, sha256 = fake_hash(f.content), content = f.content}
        end,
        config_put = function(hid, rp, mtime_ms, content)
            put_log[#put_log + 1] = {host = hid, relpath = rp, mtime_ms = mtime_ms}
            local cur = stores[hid][rp]
            if cur and (fake_hash(cur.content) == fake_hash(content) or cur.mtime_ms >= mtime_ms) then
                return true
            end
            stores[hid][rp] = {mtime_ms = mtime_ms, content = content}
            return true
        end,
        config_changes = function()
            local out = pending_changes
            pending_changes = {}
            return out
        end,
    },
}

local cs = dofile(root .. "/lua/ui/config_sync.lua")
loaded_mods.cs = cs
cs._allow_in_tests = true

-- 1. Strict allowlist (fonts in settings.lua and local hosts.lua must NEVER sync!)
assert(cs.is_allowed("keybinds.lua"))
assert(cs.is_allowed("preferences.lua"))
assert(cs.is_allowed("fleet.lua"))
assert(cs.is_allowed("themes/my_theme-1.lua"))
assert(not cs.is_allowed("settings.lua"), "settings.lua must stay per-machine for fonts!")
assert(not cs.is_allowed("hosts.lua"), "hosts.lua must stay per-machine!")
assert(not cs.is_allowed("../etc/passwd"))
assert(not cs.is_allowed("themes/../settings.lua"))
assert(not cs.is_allowed("themes/.hidden.lua"))

-- 2. Initial sync between local and steam-machine:
--    steam-machine has newer keybinds.lua (2000 > 1000) -> pulled to local & applied
--    local has themes/amber.lua (3000) -> pushed to steam-machine
local stats = cs.sync_all({})
assert(stats.pulled == 1 and stats.pushed == 1, ("pulled=%d pushed=%d"):format(stats.pulled, stats.pushed))
assert(stores["local"]["keybinds.lua"].mtime_ms == 2000)
assert(stores["local"]["keybinds.lua"].content:find("Space F P", 1, true))
assert(stores["steam-machine"]["themes/amber.lua"].mtime_ms == 3000)
assert(applied_keybinds == 1, "local keybinds hot-applied")

-- 3. Idempotent / loop-proof: second sync_all does ZERO puts!
local puts_before = #put_log
local stats2 = cs.sync_all({})
assert(stats2.pulled == 0 and stats2.pushed == 0 and #put_log == puts_before, "second sync must be a no-op")

-- 4. Offline host (chungus2) comes online -> poll() catches up all 3 hosts!
cs._last_host_sig = "local,steam-machine"
host_statuses[2].status = "connected"
cs.poll({})
assert(stores["local"]["preferences.lua"].mtime_ms == 2500, "local pulled preferences from chungus2")
assert(stores["steam-machine"]["preferences.lua"].mtime_ms == 2500, "steam-machine received preferences")
assert(stores["chungus2"]["keybinds.lua"].mtime_ms == 2000, "chungus2 received keybinds")
assert(stores["chungus2"]["themes/amber.lua"].mtime_ms == 3000, "chungus2 received custom theme")
assert(applied_prefs == 1, "preferences hot-applied without touching fonts")
assert(local_font.family == "Envy Code R" and local_font.size == 14, "local fonts untouched!")

-- 5. Immediate broadcast_file on save fans out to all connected remotes
local sent = cs.broadcast_file("keybinds.lua", 'return { ["palette.open"] = "Space F Z" }\n', 6000)
assert(sent == 2, "expected fanout to 2 remotes, got " .. sent)
assert(stores["steam-machine"]["keybinds.lua"].mtime_ms == 6000)
assert(stores["chungus2"]["keybinds.lua"].mtime_ms == 6000)

-- 6. Disabled toggle stops broadcast & sync
side2._settings.sync_config_across_hosts = false
assert(cs.broadcast_file("keybinds.lua", 'return {}\n', 7000) == 0)
side2._settings.sync_config_across_hosts = true

-- 7. Live ConfigChanged push notification triggers hot-apply
pending_changes = {{host = "local", relpath = "themes/amber.lua", mtime_ms = 8000}}
cs.poll({})
assert(applied_themes == 1, "live ConfigChanged hot-reloaded themes")

print("config_sync allowlist, LWW merge, loop immunity, catch-up, fanout, font isolation and live push verified")
