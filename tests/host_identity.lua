-- Run from the checkout with luajit tests/host_identity.lua.
local root = os.getenv("SIDE2_ROOT") or "."
local roster = {
    {id = "local", label = "bazzite", status = "connected"},
    {id = "steam-machine1", label = "steam-machine1", status = "connected", transport = "tailscale"},
    {id = "chungus2", status = "reconnecting", transport = "lan"},
}
local calls, modules = {}, {}
local d = {
    measure_text = function(s)
        local _, chars = s:gsub("[^\128-\191]", "")
        return chars * 7, 14
    end,
}
for _, op in ipairs({"rect", "text", "circle"}) do
    d[op] = function(...) calls[#calls + 1] = {op, ...} end
end
side2 = {draw = d, ui = {}, _settings = {}, spaces = {},
    hosts = {list = function() return roster end},
    system = {hostname = function() return "bazzite" end}}
function side2.ui.load(name)
    if not modules[name] then modules[name] = dofile(root .. "/lua/ui/" .. name) end
    return modules[name]
end
local M = side2.ui.load("identity.lua")
local th = side2.ui.load("toolkit.lua").theme
local hosts = side2.ui.load("hosts.lua")
local machine, server = "steam-machine1", "chungus2"
local function color(id) return M.host_info(id).color end
local machine_color, server_color = color(machine), color(server)
assert(color("local") == th.accent and not M.host_info("local").is_remote)
assert(M.host_info(machine).is_remote and M.host_info(machine).label == machine)
assert(machine_color ~= server_color and machine_color ~= th.accent and server_color ~= th.accent)
roster[2], roster[3] = roster[3], roster[2]
assert(color(machine) == machine_color and color(server) == server_color, "roster order changed identity")

local saved = roster
roster = {}
for i = 1, 8 do roster[i] = {id = "test-host-" .. i * 8} end
local distinct = {}
for _, row in ipairs(roster) do
    local c = color(row.id)
    assert(not distinct[c], "reused a palette color with fewer than nine remotes")
    distinct[c] = true
end
roster = saved

-- Exercise the actual fleet / per-machine merge, including override precedence.
local _, _, meta = hosts.resolve_fleet({
    fleet = {hosts = {{id = machine, color = "sky"}, {id = server, color = "amber"}}},
    local_hosts = {{id = machine, color = "#012aBC"}}, switchyard_hosts = {},
})
hosts._meta = meta
assert(color(machine) == 0x012abcff)
local amber = color(server)
assert(M.space_color(machine, {labels = {color = "Amber"}}) == amber)
assert(M.space_color(server, {labels = {color = "#437da1"}}) == 0x437da1ff)
assert(M.space_color(machine, {labels = {color = "#bogus!"}}) == color(machine))
local dark_panel = th.panel_bg
th.panel_bg = 0xf9f8f6ff
assert(color(server) ~= amber and color(machine) == 0x012abcff, "theme change or exact override lost")
th.panel_bg = dark_panel

local sp = {id = 4, name = "work", cwd = "/work", active_tab_id = 3, meta = "{}", labels = {project = "ui"}}
side2.spaces.update = function(id, edit)
    assert(id == sp.id and edit.name == sp.name and edit.cwd == sp.cwd)
    assert(edit.active_tab_id == sp.active_tab_id and edit.meta == sp.meta)
    assert(edit.labels ~= sp.labels and edit.labels.project == "ui")
    sp.labels = edit.labels
end
local palette = M.palette_names()
assert(#palette == 8)
for _, name in ipairs(palette) do assert(M.cycle_space_color(sp) == name and sp.labels.color == name) end
assert(M.cycle_space_color(sp) == nil and M.space_color(machine, sp) == color(machine))
palette[1] = "changed"
assert(M.palette_names()[1] == "teal")

local r = {x = 10, y = 20, w = 390, h = 200}
local function draws(id, focused, terminal, strength)
    side2._settings.host_tint_strength = strength
    calls = {}
    local opts = {host_id = id, space = sp, focused = focused, is_terminal = terminal}
    M.draw_pane_identity(d, r, opts)
    return M.pane_content_rect(d, r, opts)
end
local function find(op, field, value)
    for _, call in ipairs(calls) do if call[1] == op and call[field] == value then return call end end
end
local function wash()
    for _, c in ipairs(calls) do if c[1] == "rect" and c[4] == r.w and c[5] == r.h then return c[6] end end
end
local content = draws("local", false, true, "medium")
assert(find("text", 4, "● local") and not wash() and not find("rect", 5, 1))
assert(content.y > r.y and content.y + content.h == r.y + r.h)
draws("local", true, false)
assert(find("rect", 5, 2)[6] == th.accent and #calls == 1)
sp.labels.color = "#345678"
for _, v in ipairs({"subtle", 1, "medium", 2}) do
    content = draws(machine, true, true, v)
    local label = assert(find("text", 4, "⇄ steam-machine1 · TS"))
    assert(label[2] > r.x + r.w / 2 and label[3] + 14 <= content.y)
    assert(find("circle", 5, th.running))
    assert(find("rect", 5, 2)[6] == 0x345678ff)
    assert(wash() == ((v == 2 or v == "medium") and 0x34567812 or 0x34567808))
end
calls = {}
M.draw_host_pill(d, {x = 0, y = 0, w = 108, h = 20}, M.host_info(machine))
assert(calls[#calls][4]:match("… · TS$"), "narrow pill lost its transport")
draws(server, false, true)
assert(find("text", 4, "⇄ chungus2 · LAN") and find("circle", 5, th.attention))
assert(find("rect", 5, 1)[6] == 0x34567890 and not wash())
side2.hosts.list = function() error("host API unavailable") end
draws(server, true, true)
assert(find("text", 4, "⇄ chungus2") and M.host_info(server).transport == nil)
side2.hosts = nil
assert(draws("local", false, false) == r and #calls == 0)
side2._settings.show_host_identity = false
assert(draws(machine, true, true, "medium") == r and #calls == 0)
print("host identity palette, overrides, persistence, pane geometry and transport badges verified")
