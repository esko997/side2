-- Unit tests for the LAN -> Tailscale ssh fallback in lua/ui/hosts.lua:
-- classify_transport, fallbacks_for, Switchyard discovery, fleet merge and
-- hosts.lua serialization (derived fallbacks are never persisted).
-- Run: SIDE2_ROOT=/path/to/side2 luajit tests/hosts_fallback.lua
local root = assert(os.getenv("SIDE2_ROOT"), "set SIDE2_ROOT")

local added, written = {}, {}
side2 = {
    hosts = {
        add = function(spec) added[spec.id] = spec end,
        remove = function(id) added[id] = nil end,
        set_local_label = function() end,
    },
    system = {
        hostname = function() return "bazzite.watson.lan" end,
        config_read = function(name) return written[name] end,
        config_write = function(name, content) written[name] = content end,
    },
}

local hosts = dofile(root .. "/lua/ui/hosts.lua")

local function same(a, b, what)
    local ok = #a == #b
    for i = 1, math.max(#a, #b) do ok = ok and a[i] == b[i] end
    assert(ok, (what or "list") .. ": expected {" .. table.concat(b, ", ") .. "} got {" .. table.concat(a, ", ") .. "}")
end

-- 1. classify_transport (mirrors client/hosts.cpp)
local cases = {
    ["swatson@192.168.1.32"] = "lan", ["10.1.2.3"] = "lan", ["172.20.0.9"] = "lan", ["172.32.0.9"] = "custom",
    ["100.64.0.1"] = "tailscale", ["swatson@100.96.43.31"] = "tailscale", ["100.128.0.1"] = "custom",
    ["steam-machine1"] = "tailscale", ["swatson@steam-machine1"] = "tailscale",
    ["box.tail1234.ts.net"] = "tailscale", ["nas.lan"] = "lan", ["nas.local"] = "lan",
    ["example.com"] = "custom", ["localhost"] = "custom", ["8.8.8.8"] = "custom",
    ["fd7a:115c:a1e0::5"] = "tailscale", ["fe80::1"] = "lan", ["2001:db8::1"] = "custom", [""] = "custom",
}
for target, want in pairs(cases) do
    local got = hosts.classify_transport(target)
    assert(got == want, "classify_transport(" .. target .. ") = " .. got .. ", want " .. want)
end

-- 2. fallbacks_for
-- LAN primary + machine hostname -> synthesized <user>@<hostname> (MagicDNS)
local fb, derived = hosts.fallbacks_for({id = "steam-machine", ssh = "swatson@192.168.1.32", hostname = "steam-machine1"})
same(fb, {"swatson@steam-machine1"}, "synthesized from hostname")
assert(derived["swatson@steam-machine1"])
-- falls back to the short id when no hostname is known
same(hosts.fallbacks_for({id = "chungus2", ssh = "swatson@192.168.1.104"}), {"swatson@chungus2"}, "synthesized from id")
-- an FQDN hostname is not a MagicDNS name: use the id instead
same(hosts.fallbacks_for({id = "inspiron", ssh = "me@10.0.0.7", hostname = "inspiron.watson.lan"}), {"me@inspiron"}, "fqdn hostname")
-- no user in the primary target -> bare name
same(hosts.fallbacks_for({id = "pop-os", ssh = "192.168.1.9"}), {"pop-os"}, "no user")
-- opt out
same(hosts.fallbacks_for({id = "steam-machine", ssh = "swatson@192.168.1.32", no_tailscale_fallback = true}), {}, "opt-out")
same(hosts.fallbacks_for({id = "x", ssh = "u@192.168.1.2", tailscale_ip = "100.1.2.3", no_tailscale_fallback = true}), {},
    "opt-out drops discovered tailscale")
-- primary already on the tailnet / public -> nothing synthesized
same(hosts.fallbacks_for({id = "steam-machine", ssh = "swatson@steam-machine1"}), {}, "tailscale primary")
same(hosts.fallbacks_for({id = "vps", ssh = "root@203.0.113.4"}), {}, "public primary")
-- explicit forms keep order, are de-duplicated against the primary, and
-- suppress synthesis once any Tailscale target exists
fb, derived = hosts.fallbacks_for({
    id = "bazzite2", ssh = "swatson@192.168.1.187",
    ssh_fallbacks = {"swatson@192.168.1.187", "swatson@bazzite.lan"},
    ssh_fallback = "swatson@100.83.18.26",
    tailscale = "bazzite",
})
same(fb, {"swatson@bazzite.lan", "swatson@100.83.18.26", "swatson@bazzite"}, "explicit forms")
assert(not derived["swatson@bazzite.lan"], "explicit ssh_fallbacks entries are not derived")
-- string form of ssh_fallbacks
same(hosts.fallbacks_for({id = "a", ssh = "u@100.70.0.1", ssh_fallbacks = "u@a.lan"}), {"u@a.lan"}, "string ssh_fallbacks")
-- discovered Tailscale ip/host get the primary's user
same(hosts.fallbacks_for({id = "b", ssh = "u@192.168.1.5", tailscale_host = "b.tail9.ts.net", tailscale_ip = "100.90.0.5"}),
    {"u@b.tail9.ts.net", "u@100.90.0.5"}, "discovered")
-- recomputation is stable: feeding a resolved spec back yields the same list
local spec = hosts.host_spec({id = "steam-machine", ssh = "swatson@192.168.1.32", hostname = "steam-machine1",
    ssh_fallbacks = {"swatson@sm.lan"}})
same(spec.ssh_fallbacks, {"swatson@sm.lan", "swatson@steam-machine1"}, "host_spec")
same(hosts.host_spec(spec).ssh_fallbacks, spec.ssh_fallbacks, "idempotent")
-- a changed primary drops the stale derived target
spec.ssh = "swatson@100.96.43.31"
same(hosts.host_spec(spec).ssh_fallbacks, {"swatson@sm.lan"}, "stale derived dropped")

-- 3. Switchyard discovery: real shape (no Tailscale fields) + optional ones
local sy = hosts.parse_switchyard_hosts([[
{"hosts": [
  {"id":"steam-machine","name":"Steam Machine","platform":"linux","collector":{"transport":"ssh","target":"swatson@192.168.1.32","expected_hostname":"steam-machine1","host_id":"steam-machine"}},
  {"id":"chungus2","name":"Chungus2","platform":"linux","collector":{"transport":"ssh","target":"swatson@192.168.1.104","expected_hostname":"cachyos-chungus2"},"tailscale":{"ip":"100.108.2.5","dns_name":"cachyos-chungus2.tail1234.ts.net."}},
  {"id":"inspiron","name":"Inspiron","platform":"linux","collector":{"transport":"ssh","target":"swatson@192.168.1.50","tailscale_ip":"100.70.1.2"}},
  {"id":"vps","name":"VPS","platform":"linux","collector":{"transport":"ssh","target":"root@203.0.113.4"}},
  {"id":"zfold8","name":"Phone","platform":"android","collector":null}
]}]], false)
assert(#sy == 4, "expected 4 ssh hosts, got " .. #sy)
local by = {}
for _, h in ipairs(sy) do by[h.id] = h end
same(by["steam-machine"].ssh_fallbacks, {"swatson@steam-machine1"}, "switchyard expected_hostname")
same(by["chungus2"].ssh_fallbacks, {"swatson@cachyos-chungus2.tail1234.ts.net", "swatson@100.108.2.5"}, "switchyard tailscale object")
same(by["inspiron"].ssh_fallbacks, {"swatson@100.70.1.2"}, "switchyard collector tailscale_ip")
same(by["vps"].ssh_fallbacks, {}, "switchyard public host")

-- 4. Fleet merge: fleet.lua / hosts.lua overrides recompute the fallbacks
local remotes, _, meta = hosts.resolve_fleet({
    switchyard_hosts = sy,
    fleet = {hosts = {
        {id = "steam-machine", ssh = "swatson@192.168.1.32", auto_connect = true},
        {id = "chungus2", no_tailscale_fallback = true},
    }, switchyard = true},
    local_hosts = {
        {id = "inspiron", ssh = "swatson@100.70.1.2", ssh_fallback = "swatson@inspiron.lan"},
        {id = "nas", ssh = "admin@10.0.0.20", tailscale = "nas-box"},
    },
})
same(meta["steam-machine"].ssh_fallbacks, {"swatson@steam-machine1"}, "fleet keeps switchyard hostname")
same(meta["chungus2"].ssh_fallbacks, {}, "fleet opt-out")
same(meta["inspiron"].ssh_fallbacks, {"swatson@inspiron.lan"}, "tailscale primary keeps only explicit fallback")
same(meta["nas"].ssh_fallbacks, {"admin@nas-box"}, "tailscale key")
assert(#remotes == 5)

-- 5. hosts.lua serialization: explicit fields round-trip, derived ones do not
hosts.edit("steam-machine", meta["steam-machine"])
local src = assert(written["hosts.lua"], "hosts.lua written")
assert(not src:find("steam%-machine1\"}"), "derived fallback must not be persisted:\n" .. src)
assert(not src:find("ssh_fallbacks"), "no explicit fallbacks to persist:\n" .. src)
same(added["steam-machine"].ssh_fallbacks, {"swatson@steam-machine1"}, "side2.hosts.add gets resolved fallbacks")

hosts.edit("nas", {id = "nas", ssh = "admin@10.0.0.20", ssh_fallbacks = {"admin@nas.lan"}, tailscale = "nas-box",
    no_tailscale_fallback = true})
local saved = assert(loadstring(written["hosts.lua"]))()
local nas
for _, h in ipairs(saved) do if h.id == "nas" then nas = h end end
assert(nas and nas.tailscale == "nas-box" and nas.no_tailscale_fallback == true, written["hosts.lua"])
same(nas.ssh_fallbacks, {"admin@nas.lan"}, "persisted explicit list")
same(added["nas"].ssh_fallbacks, {"admin@nas.lan", "admin@nas-box"}, "explicit tailscale survives opt-out")
assert(#saved == 2, "edit keeps the other host entries")

print("hosts_fallback classify_transport, fallbacks_for, switchyard discovery, fleet merge and serialization verified")
