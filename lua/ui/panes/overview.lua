local ui = side2.ui
local T = ui.load("toolkit.lua")
local identity = ui.load("identity.lua")
local nav = ui.load("navigation.lua")
local templates = ui.load("templates.lua")
local spaces = side2.spaces
local M = {}
local filters = {"All", "Working", "Attention"}
local gap = 12

local function nonempty(s)
    return s and s ~= "" and s or nil
end

local function host_list()
    local hosts = side2.hosts and side2.hosts.all_spaces and side2.hosts.all_spaces()
    if hosts and #hosts > 0 then return hosts end
    local statuses = {}
    for _, summary in ipairs(side2.state.summaries() or {}) do
        local st = spaces.status(summary.id) or {}
        st.alive = summary.alive
        st.attention, st.unread = st.attention or summary.attention, st.unread or summary.unread
        statuses[summary.id] = st
    end
    return {{id = "local", label = "Local", active = true, workspace = spaces.state(), statuses = statuses}}
end

-- Both views consume host-scoped metadata. Only visible overview cards fetch
-- a screen, and only from the host to which the terminal API is attached.
function M.collect_cards(include_unmounted)
    local cards = {}
    local roster = host_list()
    local infos = identity.enabled() and identity.host_infos(roster) or {}
    for _, host in ipairs(roster) do
        local ws = host.workspace
        if ws and (not host.status or host.status == "connected") then
            local by_id, mounted = {}, {}
            for _, sp in ipairs(ws.spaces or {}) do by_id[sp.id] = sp end
            local statuses = host.statuses or {}
            local function add(sp, tab, leaf, node)
                local sid = node.session_id or 0
                local st = statuses[sid] or {}
                local keep = node.keep or {}
                local alive = st.alive and st.agent_state ~= "exited" and sid > 0
                local attention = st.attention or st.unread or st.agent_state == "blocked"
                local status
                if st.agent_state == "blocked" then status = "blocked"
                elseif st.attention then status = "attention"
                elseif st.unread then status = "unread"
                elseif alive then status = st.agent_state ~= "unknown" and nonempty(st.agent_state) or "running"
                elseif keep.enabled or nonempty(keep.external_session_id) then status = "recoverable"
                else status = "exited" end
                cards[#cards + 1] = {
                    host_info = infos[host.id], host_id = host.id, host_label = nonempty(host.label) or host.id, host_active = host.active,
                    space = sp, tab = tab, leaf_idx = leaf, session_id = sid,
                    status = status, alive = alive, attention = attention, agent_state = st.agent_state,
                    detail = nonempty(st.agent_detail), harness = nonempty(st.agent_harness) or nonempty(keep.harness) or "shell",
                    key = table.concat({host.id, tab and tab.id or "-", leaf or "-", sid}, "/"),
                }
            end
            for _, tab in ipairs(ws.tabs or {}) do
                for _, i in ipairs(nav.leaves(tab)) do
                    local node = tab.nodes[i]
                    if node.kind == "terminal" and not templates.is_tool(node) then
                        mounted[node.session_id or 0] = true
                        add(by_id[tab.space_id], tab, i, node)
                    end
                end
            end
            if include_unmounted then
                for id, st in pairs(statuses) do
                    if st.alive and not mounted[id] then
                        add(by_id[ws.active_space_id], nil, nil, {session_id = id})
                    end
                end
            end
        end
    end
    return cards
end

function M.jump(c)
    if side2.state.info().host ~= c.host_id then
        if not (side2.hosts and side2.hosts.select and side2.hosts.select(c.host_id)) then return false end
    end
    if not c.tab then
        local node = {host = c.host_id, kind = "terminal", session_id = c.session_id, title = "Terminal " .. c.session_id}
        local _, sp, active = nav.active()
        if active then return ui.load("pane_windows.lua").show(node, "home") end
        -- An unmounted live PTY can outlast the last tab in its Space.
        if sp and spaces.status(c.session_id).alive then
            local id = spaces.tab_create(sp.id, templates.layout(node, {node}, 1))
            local _, _, opened = nav.active()
            return opened and opened.id == id and nav.focus_leaf(opened, 1)
        end
        return false
    end
    -- Recheck the slot before selecting it. Another client may have closed or
    -- rearranged it between the last paint and this key/click.
    for _, tab in ipairs(spaces.state().tabs or {}) do
        if tab.id == c.tab.id and c.space and tab.space_id == c.space.id then
            local n = tab.nodes[c.leaf_idx]
            if not n or n.is_split or n.kind ~= "terminal" or (n.session_id or 0) ~= c.session_id then return false end
            spaces.select(c.space.id)
            spaces.tab_select(c.space.id, tab.id)
            return nav.focus_leaf(tab, c.leaf_idx)
        end
    end
    return false
end

-- Maximize the square-ish card size that fits the viewport. When fitting all
-- rows would make the previews illegible, keep a readable width and scroll.
function M.grid_layout(w, h, n)
    local aspect, min_w = 1.25, 220
    local max_cols = math.max(1, math.min(n, math.floor((w + gap) / (min_w + gap))))
    local cols, width = 1, 0
    for k = 1, max_cols do
        local rows = math.max(1, math.ceil(n / k))
        local fit = math.min((w + gap) / k - gap, ((h + gap) / rows - gap) * aspect, 520)
        if fit > width then cols, width = k, fit end
    end
    if width < min_w then
        cols = max_cols
        width = math.min(min_w, (w + gap) / cols - gap)
    end
    width = math.max(1, math.floor(width))
    local height = math.max(1, math.floor(width / aspect + 0.5))
    return cols, width, height, math.max(0, math.ceil(n / cols) * (height + gap) - gap)
end

function M.init(s)
    s.open, s.scroll, s.content_h, s.filter = false, 0, 0, 1
end

function M.toggle(s)
    s.open, s.scroll, s.filter = not s.open, 0, 1
end

function M.on_event(s, ev)
    if not s.open then return false end
    if ev.kind == "key" then
        if ev.key == "Escape" then s.open = false end
        local idx = tonumber(ev.key)
        if filters[idx] then s.filter, s.scroll = idx, 0 end
    elseif s.grid_rect then T.scroll_wheel(s, s.grid_rect, s.content_h, ev) end
    return true
end

local function preview(d, c, x, y, w, h, lh)
    local th = T.theme
    d.rect(x, y, w, h, th.terminal_bg, 5)
    d.push_clip(x, y, w, h)
    local rows = c.alive and c.host_active and side2.terminal.visible_lines(c.session_id) or {}
    local lines, capacity = {}, math.max(1, math.floor((h - 10) / lh))
    for i = #rows, 1, -1 do
        local line = (rows[i].text or ""):gsub("%s+$", "")
        if line ~= "" then
            lines[#lines + 1] = line
            if #lines >= capacity then break end
        end
    end
    if #lines == 0 then
        local msg = c.detail or (c.status == "recoverable" and "Recoverable session")
            or (not c.alive and "Session exited") or (c.host_active and "Waiting for output…")
            or "Open on " .. c.host_label
        d.text(x + 7, y + 5, T.truncate(msg, w - 14), th.muted)
    else
        local draw = d.mono_text or d.text
        for i = #lines, 1, -1 do
            draw(x + 7, y + 5 + (#lines - i) * lh, lines[i], th.ink)
        end
    end
    d.pop_clip()
end

local function draw_card(d, c, x, y, w, h, lh)
    local th = T.theme
    local hit = ui.hit("ov_card_" .. c.key, x, y, w, h)
    if hit.hovered then ui.set_cursor("pointer") end
    T.panel({x = x, y = y, w = w, h = h}, hit.hovered and th.hover_bg or th.panel_bg,
        c.attention and th.attention or hit.hovered and th.accent or th.panel_border)
    d.push_clip(x, y, w, h)
    local pill
    if c.host_info then
        d.rect(x, y + 6, 3, h - 12, c.host_info.color, 1)
        pill = identity.draw_host_pill(d, {x = x + 8, y = y + 8, w = math.floor(w * 0.54), h = lh + 4}, c.host_info)
    else
        pill = math.min(d.measure_text(c.host_label) + 14, math.floor(w * 0.46))
        d.rect(x + 8, y + 8, pill, lh + 4, th.accent_dim, 4)
        d.text(x + 15, y + 10, T.truncate(c.host_label, pill - 12), th.accent)
    end
    local status = T.truncate(c.status:upper(), w - pill - 30)
    d.text(x + w - 10 - d.measure_text(status), y + 10, status, c.attention and th.attention or th.muted)
    local title = (c.space and c.space.name or "Space") .. " / " .. c.tab.title
    d.text(x + 10, y + lh + 19, T.truncate(title, w - 20), th.ink)
    local py = y + lh * 2 + 26
    if y + h - py > 8 and w > 18 then preview(d, c, x + 8, py, w - 16, y + h - py - 8, lh) end
    d.pop_clip()
    return hit.clicked
end

function M.draw(s, d, r)
    if not s.open then return end
    s.filter = s.filter or 1
    local th = T.theme
    local _, lh = d.measure_text("M")
    ui.hit("backdrop", r.x, r.y, r.w, r.h)
    d.rect(r.x, r.y, r.w, r.h, th.rail_bg)
    d.text(r.x + 16, r.y + 10, "Mission Control", th.ink)
    if T.button("ov_close", {x = r.x + r.w - 94, y = r.y + 5, w = 82, h = lh + 10},
        "Close (Esc)", {bg = th.hover_bg}).clicked then s.open = false; return end
    local x = r.x + 16
    for i, name in ipairs(filters) do
        local label = i .. "  " .. name
        local w = d.measure_text(label) + 18
        if T.button("ov_filter_" .. i, {x = x, y = r.y + lh + 22, w = w, h = lh + 10},
            label, {active = s.filter == i, bg = th.panel_bg}).clicked then s.filter, s.scroll = i, 0 end
        x = x + w + 6
    end
    local top = lh * 2 + 44
    local grid = {x = r.x + 12, y = r.y + top, w = math.max(1, r.w - 24), h = math.max(1, r.h - top - 10)}
    s.grid_rect = grid
    local cards = {}
    for _, c in ipairs(M.collect_cards()) do
        if s.filter == 1 or (s.filter == 2 and c.alive and c.agent_state == "working")
            or (s.filter == 3 and c.attention) then cards[#cards + 1] = c end
    end
    local cols, w, h, content_h = M.grid_layout(grid.w - 8, grid.h, #cards)
    s.content_h = content_h
    if #cards == 0 then
        s.scroll = 0
        d.text(grid.x + 4, grid.y + 12, "No matching terminals.", th.muted)
        return
    end
    local left = grid.x + math.floor((grid.w - 8 - cols * w - (cols - 1) * gap) / 2)
    T.scroll_area("ov_scroll", s, grid, content_h, function(scroll)
        local first_row = math.floor(scroll / (h + gap))
        local last_row = math.floor((scroll + grid.h) / (h + gap))
        for i = first_row * cols + 1, math.min(#cards, (last_row + 1) * cols) do
            local cx = left + ((i - 1) % cols) * (w + gap)
            local cy = grid.y + math.floor((i - 1) / cols) * (h + gap) - scroll
            if draw_card(d, cards[i], cx, cy, w, h, lh) and M.jump(cards[i]) then s.open = false; return end
        end
    end)
end

return M
