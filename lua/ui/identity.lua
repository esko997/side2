-- Host colors follow the live theme. The two columns are accents for dark
-- and light surfaces respectively. Explicit RGB overrides preserve the RGB.
local T = side2.ui.load("toolkit.lua")
local hosts = side2.ui.load("hosts.lua")
local M = {}
local names = {"teal", "amber", "coral", "indigo", "emerald", "sky", "terracotta", "plum"}
local colors = {
    teal = {0x62cecaff, 0x006c70ff}, amber = {0xeac36cff, 0x805800ff},
    coral = {0xf598a6ff, 0xab344fff}, indigo = {0xaba9ffff, 0x5348acff},
    emerald = {0x87d59cff, 0x236c43ff}, sky = {0x86c6f6ff, 0x24638eff},
    terracotta = {0xefaa85ff, 0x944523ff}, plum = {0xdba2e0ff, 0x823b86ff},
}
local transport_tag = {lan = "LAN", tailscale = "TS"}

local function alpha(c, a) return c - c % 256 + a end

local function light(c)
    local r, g, b = math.floor(c / 2^24), math.floor(c / 2^16) % 256, math.floor(c / 256) % 256
    return 0.2126 * r + 0.7152 * g + 0.0722 * b > 145
end

local function resolve(value)
    if type(value) ~= "string" then return end
    local pair = colors[value:lower()]
    if pair then return pair[light(T.theme.panel_bg) and 2 or 1] end
    if value:match("^#%x%x%x%x%x%x$") then return tonumber(value:sub(2), 16) * 256 + 255 end
end

function M.enabled()
    return not side2._settings or side2._settings.show_host_identity ~= false
end

function M.palette_names() return {unpack(names)} end

local function slot_for(id)
    local hash = 5381
    for i = 1, #id do hash = (hash * 33 + id:byte(i)) % 2^32 end
    return (hash + math.floor(hash / 256)) % #names + 1
end

local function live_hosts()
    if side2.hosts and side2.hosts.list then
        local ok, rows = pcall(side2.hosts.list)
        if ok and type(rows) == "table" then return rows end
    end
    return {}
end

-- Resolve a roster once per chrome draw. Stable ordering breaks hash ties
-- between configured remotes; after eight colors the text still identifies each host.
function M.host_infos(rows, wanted)
    local by_id, live, ids, infos, used = {}, {}, {}, {}, {}
    for _, row in ipairs(live_hosts()) do
        if type(row) == "table" and type(row.id) == "string" then by_id[row.id], live[row.id] = row, row end
    end
    for _, row in ipairs(rows or {}) do
        if type(row) == "table" and type(row.id) == "string" then by_id[row.id] = row end
    end
    if not by_id["local"] then by_id["local"] = {id = "local"} end
    if wanted and not by_id[wanted] then by_id[wanted] = {id = wanted} end
    for id, row in pairs(by_id) do
        local meta = hosts.meta_for(id) or {}
        local current = live[id] or row
        local remote = id ~= "local"
        local color = resolve(meta.color) or resolve(current.color) or resolve(row.color)
        local label = row.label
        if not label or label == "" then label = meta.label or id end
        infos[id] = {id = id, label = label, is_remote = remote,
            color = color or (not remote and T.theme.accent or nil),
            status = current.status or row.status, transport = current.transport or row.transport or meta.transport}
        if infos[id].color then
            used[infos[id].color] = true
        else
            ids[#ids + 1] = id
        end
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local slot = slot_for(id)
        local color = resolve(names[slot])
        for j = 0, #names - 1 do
            local candidate = resolve(names[(slot - 1 + j) % #names + 1])
            if not used[candidate] then color = candidate; break end
        end
        used[color], infos[id].color = true, color
    end
    for _, info in pairs(infos) do info.color_dim = alpha(info.color, 0x25) end
    return infos
end

function M.host_info(host_id)
    local id = host_id or "local"
    return M.host_infos(nil, id)[id]
end

function M.space_accent(space) return resolve(space and space.labels and space.labels.color) end

function M.space_color(host_id, space, info)
    return M.space_accent(space) or (info or M.host_info(host_id)).color
end

function M.cycle_space_color(space)
    local labels = {}
    for k, v in pairs(space.labels or {}) do labels[k] = v end
    local next_name = names[1]
    for i, name in ipairs(names) do
        if type(labels.color) == "string" and labels.color:lower() == name then
            next_name = names[i + 1] -- after plum, inherit the host again
            break
        end
    end
    labels.color = next_name
    side2.spaces.update(space.id, {name = space.name, cwd = space.cwd,
        active_tab_id = space.active_tab_id, labels = labels, meta = space.meta})
    return next_name
end

function M.transport_tag(info) return transport_tag[info.transport] end

-- The caller allocates a collision-free strip. Return the actual pill width
-- so the tab bar can use the remainder for tab hit targets.
function M.draw_host_pill(d, r, info, align_right)
    local th = T.theme
    local label = "● local"
    if info.is_remote then
        local tag = M.transport_tag(info)
        local suffix = tag and (" · " .. tag) or ""
        local prefix = "⇄ "
        local available = r.w - 21 - d.measure_text(prefix .. suffix)
        if available < d.measure_text("…") then
            suffix = ""
            available = r.w - 21 - d.measure_text(prefix)
        end
        label = prefix .. T.truncate(info.label, available) .. suffix
    end
    local tw, lh = d.measure_text(label)
    local pad = info.is_remote and 21 or 12
    local w = math.min(r.w, tw + pad)
    if w <= pad + 8 or r.h < lh + 2 then return 0 end
    local x = align_right and r.x + r.w - w or r.x
    local y = r.y + math.floor((r.h - lh - 2) / 2)
    d.rect(x, y, w, lh + 2, info.is_remote and info.color_dim or th.chip_bg, 4)
    if info.is_remote then
        local status = info.status
        local dot = status == "connected" and th.running
            or (status == "connecting" or status == "reconnecting") and th.attention or th.dim
        d.circle(x + 7, y + 1 + lh / 2, 2.5, dot)
    end
    -- Use theme ink if a custom accent would disappear against the panel.
    local fg = info.is_remote and info.color or th.muted
    if info.is_remote and light(fg) == light(th.panel_bg) then fg = th.ink end
    d.text(x + pad - 6, y + 1, T.truncate(label, w - pad), fg)
    return w
end

local function header_height(d, r, opts)
    if not opts.is_terminal or r.w < 60 then return 0 end
    local _, lh = d.measure_text("M")
    local h = math.ceil(lh) + (opts.compact and 5 or 8)
    return r.h >= h + lh + 4 and h or 0
end

function M.pane_content_rect(d, r, opts)
    local h = M.enabled() and header_height(d, r, opts) or 0
    if h == 0 then return r end
    return {x = r.x, y = r.y + h, w = r.w, h = r.h - h}
end

function M.draw_pane_identity(d, r, opts)
    if not M.enabled() or r.w < 1 or r.h < 1 then return end
    local info = M.host_info(opts.host_id)
    local accent = M.space_color(info.id, opts.space, info)
    local h = header_height(d, r, opts)
    if h > 0 then d.rect(r.x, r.y, r.w, h, T.theme.header_bg) end
    if info.is_remote then
        local strength = (side2._settings or {}).host_tint_strength
        local medium = strength == "medium" or type(strength) == "number" and strength >= 2
        local subtle = strength == "subtle" or type(strength) == "number" and strength > 0
        if medium or subtle then d.rect(r.x, r.y, r.w, r.h, alpha(accent, medium and 0x12 or 0x08)) end
    end
    if info.is_remote or opts.focused then
        local stripe = info.is_remote and accent or T.theme.accent
        d.rect(r.x, r.y, r.w, math.min(r.h, opts.focused and 2 or 1), opts.focused and stripe or alpha(stripe, 0x90))
    end
    if h > 0 then
        local w = math.min(r.w - 17, 190)
        M.draw_host_pill(d, {x = r.x + r.w - 12 - w, y = r.y + 2, w = w, h = h - 2}, info, true)
    end
end

return M
