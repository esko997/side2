-- Unit tests for Fleet Transparency (hosts.lua) and Herdr sidebar grouping/dedup (herdr.lua).
-- Run: SIDE2_ROOT=/path/to/side2 luajit tests/fleet_and_herdr.lua
local root = assert(os.getenv("SIDE2_ROOT"), "set SIDE2_ROOT")

local fake_tabs, fake_spaces = {}, {{id = 1, name = "side2-hacking", cwd = "/tmp", active_tab_id = 0, tab_order = {}}}
local selected_space, selected_tab, focused_term, focused_kind
local created_terms, next_sid, next_tid = {}, 10, 100
local added_hosts, removed_hosts, local_label_set = {}, {}, nil

side2 = {
    state = {
        terminal_create = function(cwd, argv)
            next_sid = next_sid + 1
            created_terms[#created_terms + 1] = {sid = next_sid, cwd = cwd, argv = argv}
            return next_sid
        end,
        terminal = function(sid) focused_term = sid end,
        focus = function(k) focused_kind = k end,
        summaries = function()
            local out = {}
            for _, t in ipairs(created_terms) do out[#out + 1] = {id = t.sid, alive = true} end
            return out
        end,
    },
    spaces = {
        state = function()
            return {active_space_id = selected_space or 1, spaces = fake_spaces, tabs = fake_tabs}
        end,
        select = function(sid) selected_space = sid end,
        tab_create = function(sp_id, spec)
            next_tid = next_tid + 1
            spec.id = next_tid
            spec.space_id = sp_id
            fake_tabs[#fake_tabs + 1] = spec
            return next_tid
        end,
        tab_select = function(sp_id, tid) selected_space, selected_tab = sp_id, tid end,
    },
    hosts = {
        add = function(spec) added_hosts[spec.id] = spec end,
        remove = function(id) removed_hosts[id] = true; added_hosts[id] = nil end,
        set_local_label = function(lbl) local_label_set = lbl end,
    },
    system = {
        hostname = function() return "bazzite.watson.lan" end,
    },
}

local herdr = dofile(root .. "/lua/ui/herdr.lua")
local hosts = dofile(root .. "/lua/ui/hosts.lua")

-- 1. Self-hostname detection
assert(hosts.local_hostname() == "bazzite", "short hostname mismatch: " .. hosts.local_hostname())
assert(hosts.is_self({id = "bazzite", ssh = "swatson@192.168.1.187"}))
assert(hosts.is_self({id = "workstation", hostname = "bazzite.watson.lan"}))
assert(not hosts.is_self({id = "steam-machine", ssh = "swatson@192.168.1.32", hostname = "steam-machine1"}))

-- 2. Switchyard hosts JSON parsing (filters Linux SSH only, ignores Android/banners)
local sy_json = [[
{
  "hosts": [
    {"id":"bazzite","name":"Bazzite","platform":"linux","collector":{"transport":"ssh","target":"swatson@192.168.1.187","expected_hostname":"bazzite"}},
    {"id":"steam-machine","name":"Steam Machine","platform":"linux","collector":{"transport":"ssh","target":"swatson@192.168.1.32","expected_hostname":"steam-machine1"}},
    {"id":"chungus2","name":"Chungus2","platform":"linux","collector":{"transport":"ssh","target":"swatson@192.168.1.104","expected_hostname":"cachyos-chungus2"}},
    {"id":"zfold8","name":"Phone","platform":"android","collector":null}
  ]
}
Connection to 192.168.1.104 closed.
]]
local sy_hosts = hosts.parse_switchyard_hosts(sy_json, false)
assert(#sy_hosts == 3, "expected 3 linux ssh hosts, got " .. #sy_hosts)
assert(sy_hosts[1].auto_connect == false and sy_hosts[1].source == "switchyard")

-- 3. 3-layer merge: Switchyard -> fleet.lua -> hosts.lua + self-host exclusion
local remotes, self_lbl, meta = hosts.resolve_fleet({
    switchyard_hosts = sy_hosts,
    fleet = {
        hosts = {
            {id = "bazzite", label = "Bazzite-Main", ssh = "swatson@192.168.1.187", auto_connect = true},
            {id = "steam-machine", label = "steam-machine1", ssh = "swatson@192.168.1.32", auto_connect = true},
        },
        switchyard = true,
    },
    local_hosts = {
        {id = "inspiron", label = "inspiron", ssh = "swatson@192.168.1.50", auto_connect = true},
    },
})
assert(self_lbl == "Bazzite-Main", "self label should come from matching fleet entry, got " .. tostring(self_lbl))
assert(#remotes == 3, "expected 3 remotes (chungus2, inspiron, steam-machine), got " .. #remotes)
assert(remotes[1].id == "chungus2" and remotes[1].auto_connect == false)
assert(remotes[2].id == "inspiron" and remotes[2].auto_connect == true)
assert(remotes[3].id == "steam-machine" and remotes[3].auto_connect == true and remotes[3].label == "steam-machine1")
assert(meta["bazzite"] == nil, "self host must not appear in remotes")

-- Verify identical view from steam-machine1's perspective!
hosts._hostname_override = "steam-machine1"
local remotes2, self_lbl2 = hosts.resolve_fleet({
    switchyard_hosts = sy_hosts,
    fleet = {
        hosts = {
            {id = "bazzite", label = "bazzite", ssh = "swatson@192.168.1.187", auto_connect = true},
            {id = "steam-machine", label = "steam-machine1", ssh = "swatson@192.168.1.32", hostname = "steam-machine1", auto_connect = true},
        },
        switchyard = true,
    },
    local_hosts = {},
})
assert(self_lbl2 == "steam-machine1", "expected steam-machine1 self label, got " .. tostring(self_lbl2))
assert(#remotes2 == 2 and remotes2[1].id == "bazzite" and remotes2[2].id == "chungus2")
hosts._hostname_override = nil

-- 4. Herdr grouped_tree (machine -> space breakdown + status priority)
herdr._hc_bin = "/usr/bin/hc"
herdr._exec = function()
    return [[{
      "machines": ["bazzite", "steam-machine1"],
      "terminals": [
        {"address":"steam-machine1/a1","agent":"claude","cwd":"/home/swatson/a","where":"LBLM / kernel","name":"k","state":"live","status":"working"},
        {"address":"steam-machine1/a2","agent":"shell","cwd":"/home/swatson/a","where":"LBLM / main","name":"m","state":"live","status":"idle"},
        {"address":"bazzite/b1","agent":"codex","cwd":"/home/swatson/b","where":"Side2 / dev","name":"d","state":"live","status":"blocked"},
        {"address":"bazzite/b2","agent":"shell","cwd":"/home/swatson/b","where":"","name":"loose","state":"live","status":"done"},
        {"address":"bazzite/old","agent":"shell","cwd":"/home/swatson/b","where":"Old / x","name":"x","state":"finished","status":"done"}
      ]
    }]]
end
herdr.invalidate_cache()
local tree, snap = herdr.grouped_tree()
assert(snap.available and #tree == 2, "expected 2 machines")
assert(tree[1].machine == "bazzite" and tree[1].count == 2 and tree[1].dot == "attention")
assert(tree[1].spaces[1].name == "General" and tree[1].spaces[1].dot == "unread")
assert(tree[1].spaces[2].name == "Side2" and tree[1].spaces[2].dot == "attention")
assert(tree[2].machine == "steam-machine1" and tree[2].count == 2 and tree[2].dot == "running")
assert(tree[2].spaces[1].name == "LBLM" and #tree[2].spaces[1].items == 2 and tree[2].spaces[1].dot == "running")

-- 5. Herdr attach_or_focus dedup (attaches once, focuses on 2nd click)
local item = tree[2].spaces[1].items[1]
local tid1, err1, reused1 = herdr.attach_or_focus(item)
assert(tid1 and not err1 and reused1 == false, "first attach should create new tab")
assert(#created_terms == 1)
local tid2, err2, reused2 = herdr.attach_or_focus(item)
assert(tid2 == tid1 and not err2 and reused2 == true, "second attach should reuse live tab")
assert(#created_terms == 1, "must not spawn duplicate hc attach terminal")

print("fleet_and_herdr fleet merge, self-hostname, switchyard parser, herdr tree and attach dedup verified")
