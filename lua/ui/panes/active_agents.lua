local ui = side2.ui
local T = ui.load("toolkit.lua")
local identity = ui.load("identity.lua")
local overview = ui.load("panes/overview.lua")
local M = {}

local function rows_for(s)
    local hosts = side2.hosts or {}
    local attention = hosts.attention or hosts.attention_items
    local flags = {}
    for _, item in ipairs(attention and attention() or {}) do
        if item.host_id and (item.session_id or 0) > 0 then
            flags[item.host_id .. "/" .. item.session_id] = item
        end
    end
    local rows, seen = {}, {}
    for _, c in ipairs(overview.collect_cards(true)) do
        local id = c.host_id .. "/" .. c.session_id
        local flag = flags[id]
        local blocked = c.agent_state == "blocked" or (flag and flag.kind == "blocked")
        local priority = (blocked or c.attention or flag) and 1 or c.agent_state == "working" and 2
            or s.show_idle and c.agent_state == "idle" and 3
        if c.alive and priority then
            local status = blocked and "Blocked" or (c.attention or flag) and "Attention"
                or priority == 2 and "Working" or "Idle"
            local harness = c.harness
            if harness == "shell" and flag and flag.harness and flag.harness ~= "" then harness = flag.harness end
            local path = table.concat({c.host_label, c.space and c.space.name or "Space",
                c.tab and c.tab.title or "Unmounted terminal"}, " / ")
            local detail = c.detail or (flag and flag.detail ~= "" and flag.detail)
                or (c.status == "unread" and "Unread output") or ("Terminal #" .. c.session_id)
            local score = T.fuzzy_score(table.concat({path, status, harness, detail}, " "), s.input.text)
            -- A session may be mirrored in several windows. Keep its best
            -- matching path, and jump to precisely the view shown in the row.
            if score and (not seen[id] or score > seen[id].score) then
                seen[id] = {id = id, card = c, path = path, status = status, priority = priority,
                    detail = detail, harness = harness, score = score}
            end
        end
    end
    for _, row in pairs(seen) do rows[#rows + 1] = row end
    table.sort(rows, function(a, b)
        if a.priority ~= b.priority then return a.priority < b.priority end
        if a.score ~= b.score then return a.score > b.score end
        if a.path ~= b.path then return a.path < b.path end
        return a.id < b.id
    end)
    return rows
end

local function refresh(s)
    s.rows = rows_for(s)
    s.choice = math.min(s.choice, math.max(1, #s.rows))
    for i, row in ipairs(s.rows) do
        if row.id == s.selected_id then s.choice = i; break end
    end
    s.selected_id = s.rows[s.choice] and s.rows[s.choice].id
end

local function reset_selection(s)
    s.selected_id, s.choice, s.scroll, s.reveal = nil, 1, 0, true
    refresh(s)
end

function M.init(s)
    s.open, s.show_idle = false, false
end

function M.toggle(s)
    s.open = not s.open
    if s.open then
        s.input, s.editing, s.companion = T.input_init(""), false, nil
        reset_selection(s)
    end
    return true
end

function M.register()
    side2.commands.register("view.active_agents_toggle", {
        title = "Working & Active Agents", category = "Agents", shortcut = "Alt+W",
        chords = {"Space f w", "Alt+Space a w"}, run = function()
            local st = ui.state("active_agents")
            if st then return M.toggle(st) end
        end,
    })
end

local function submit(s, row)
    if row and overview.jump(row.card) then s.open = false end
end

local function toggle_idle(s)
    s.show_idle = not s.show_idle
    reset_selection(s)
end

function M.on_event(s, ev)
    if not s.open then return false end
    local key = ev.key or ""
    if ev.kind == "text" and s.companion == key:lower() then
        s.companion = nil
        return true
    end
    if ev.kind == "key" then
        s.companion = nil
        if key == "Escape" or (key == "W" and ev.alt) then s.open = false; return true end
        if key == "Tab" then toggle_idle(s); return true end
        if key == "Return" or key == "Keypad Enter" then submit(s, s.rows[s.choice]); return true end
        local letter = key:lower()
        local vim_key = not s.editing and not ev.ctrl and not ev.alt and not ev.super
        local down = key == "Down" or vim_key and letter == "j"
        local up = key == "Up" or vim_key and letter == "k"
        if up or down then
            s.choice = math.max(1, math.min(#s.rows, s.choice + (down and 1 or -1)))
            s.selected_id = s.rows[s.choice] and s.rows[s.choice].id
            s.reveal = true
            if #letter == 1 then s.companion = letter end
            return true
        end
        if vim_key and key == "/" then
            s.editing, s.companion = true, "/"
            return true
        end
    elseif s.list_rect and T.scroll_wheel(s, s.list_rect, s.content_h, ev) then return true end
    T.input_event(s.input, ev, {on_change = function()
        s.editing = s.input.text ~= ""
        reset_selection(s)
    end})
    return true
end

function M.draw(s, d, r)
    if not s.open then return end
    refresh(s)
    local th = T.theme
    local _, lh = d.measure_text("M")
    local w, h = math.max(1, math.min(r.w - 16, 720)), math.max(1, r.h - 16)
    local x, y = r.x + r.w - w - 8, r.y + 8
    local row_h = lh * 2 + 18
    ui.hit("backdrop", r.x, r.y, r.w, r.h)
    d.rect(r.x, r.y, r.w, r.h, 0x090d1599)
    T.panel({x = x, y = y, w = w, h = h}, th.rail_bg, th.border_hi, 8)
    d.text(x + 14, y + 10, T.truncate("Working & Active Agents", w - 110), th.ink)
    if T.button("agents_close", {x = x + w - 80, y = y + 6, w = 70, h = lh + 8},
        "Close", {bg = th.panel_bg}).clicked then s.open = false; return end
    local input = {x = x + 12, y = y + lh + 24, w = math.max(1, w - 125), h = lh + 12}
    if T.input_draw("agents_filter", s.input, input, {focused = s.editing, placeholder = "Filter agents (/)" }).clicked then
        s.editing = true
    end
    if T.button("agents_idle", {x = x + w - 106, y = input.y, w = 94, h = input.h},
        "Idle (Tab)", {active = s.show_idle, bg = th.panel_bg}).clicked then toggle_idle(s) end
    local top = input.y + input.h + 10
    local list = {x = x + 10, y = top, w = math.max(1, w - 20), h = math.max(1, y + h - top - 10)}
    s.list_rect, s.content_h = list, #s.rows * row_h
    if s.reveal then
        local row_y = (s.choice - 1) * row_h
        s.scroll = math.min(row_y, math.max(s.scroll, row_y + row_h - list.h))
        s.reveal = false
    end
    T.scroll_area("agents_scroll", s, list, s.content_h, function(scroll)
        if #s.rows == 0 then d.text(list.x + 6, top + 12, "No matching agents.", th.muted) end
        local first = 1 + math.floor(scroll / row_h)
        local last = math.min(#s.rows, 1 + math.floor((scroll + list.h) / row_h))
        for i = first, last do
            local row = s.rows[i]
            local ry, rw = list.y + (i - 1) * row_h - scroll, list.w - 8
            local hit = ui.hit("agent_" .. row.card.key, list.x, ry, rw, row_h - 3)
            local selected = i == s.choice
            d.border(list.x, ry, rw, row_h - 3, selected and th.active_bg or hit.hovered and th.hover_bg or th.panel_bg,
                5, 1, selected and th.accent or th.panel_border)
            local color = row.priority == 1 and th.attention or row.priority == 2 and th.running or th.muted
            d.circle(list.x + 12, ry + 8 + lh / 2, 3.5, color)
            local title, detail = row.path, row.status .. " · " .. row.detail
            local bx
            if row.card.host_info then
                local info = row.card.host_info
                d.rect(list.x, ry + 5, 3, row_h - 13, info.color, 1)
                local limit = math.floor(rw / 3)
                local used = identity.draw_host_pill(d, {x = list.x + rw - limit - 8, y = ry + 5,
                    w = limit, h = lh + 4}, info, true)
                bx = list.x + rw - used - 8
                title = (row.card.space and row.card.space.name or "Space") .. " / " ..
                    (row.card.tab and row.card.tab.title or "Unmounted terminal")
                detail = row.harness .. " · " .. detail
            else
                local badge = math.min(d.measure_text(row.harness) + 14, math.floor(rw / 3))
                bx = list.x + rw - badge - 8
                d.rect(bx, ry + 5, badge, lh + 4, th.accent_dim, 4)
                d.text(bx + 7, ry + 7, T.truncate(row.harness, badge - 12), th.accent)
            end
            d.text(list.x + 24, ry + 7, T.truncate(title, bx - list.x - 32), th.ink)
            d.text(list.x + 24, ry + lh + 10, T.truncate(detail, rw - 34), color)
            if hit.hovered then ui.set_cursor("pointer") end
            if hit.clicked then submit(s, row); return end
        end
    end)
end

return M
