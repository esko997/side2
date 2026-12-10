local ui = side2.ui
local T = ui.load("toolkit.lua")
local spaces = side2.spaces

local function collect_cards()
    local ws = spaces.state()
    local space_by_id = {}
    for _, sp in ipairs(ws.spaces or {}) do space_by_id[sp.id] = sp end
    local alive_set = {}
    for _, sum in ipairs(side2.state.summaries() or {}) do
        if sum.alive then alive_set[sum.id] = true end
    end
    local cards = {}
    for _, tab in ipairs(ws.tabs or {}) do
        local sp = space_by_id[tab.space_id]
        for idx, n in ipairs(tab.nodes or {}) do
            if not n.is_split and n.kind == "terminal" then
                local st = (n.session_id and n.session_id > 0) and spaces.status(n.session_id) or {}
                local alive = n.session_id and alive_set[n.session_id] or false
                local status = "exited"
                if st.attention then status = "attention"
                elseif st.unread then status = "unread"
                elseif alive then status = "running"
                elseif n.keep and (n.keep.external_session_id ~= "" or n.keep.enabled) then status = "recoverable" end
                local tail = {}
                if n.session_id and n.session_id > 0 and alive then
                    local rows = side2.terminal.visible_lines(n.session_id) or {}
                    for i = #rows, 1, -1 do
                        local txt = (rows[i].text or ""):gsub("%s+$", "")
                        if txt ~= "" then
                            table.insert(tail, 1, txt)
                            if #tail >= 6 then break end
                        end
                    end
                end
                cards[#cards + 1] = {
                    space = sp,
                    tab = tab,
                    leaf_idx = idx,
                    node = n,
                    status = status,
                    alive = alive,
                    tail = tail,
                }
            end
        end
    end
    return cards
end

return {
    init = function(s)
        s.open = false
        s.scroll = 0
        s.content_h = 0
    end,

    toggle = function(s)
        s.open = not s.open
        s.scroll = 0
    end,

    on_event = function(s, ev)
        if not s.open then return false end
        if ev.kind == "key" and ev.key == "Escape" then
            s.open = false
            return true
        end
        if s.grid_rect and T.scroll_wheel(s, s.grid_rect, s.content_h, ev) then
            return true
        end
        return ev.kind == "key" or ev.kind == "text"
    end,

    draw = function(s, d, r)
        if not s.open then return end
        local th = T.theme
        local _, lh = d.measure_text("M")
        d.rect(r.x, r.y, r.w, r.h, 0x090d12ee)

        local header_h = lh + 26
        d.rect(r.x, r.y, r.w, header_h, th.rail_bg)
        d.rect(r.x, r.y + header_h - 1, r.w, 1, th.divider)
        d.text(r.x + 20, r.y + math.floor((header_h - lh) / 2), "MISSION CONTROL · Live Terminals & Agents", th.ink)
        local close_b = T.button("ov_close", {x = r.x + r.w - 94, y = r.y + 6, w = 78, h = header_h - 12}, "Close (Esc)", {
            bg = th.hover_bg, fg = th.muted,
        })
        if close_b.clicked then s.open = false; return end

        local cards = collect_cards()
        local pad = 18
        local grid_r = {x = r.x + pad, y = r.y + header_h + pad, w = math.max(1, r.w - pad * 2), h = math.max(1, r.h - header_h - pad * 2)}
        s.grid_rect = grid_r

        if #cards == 0 then
            d.text(grid_r.x + 12, grid_r.y + 12, "No terminal or agent sessions open.", th.muted)
            return
        end

        local cols = grid_r.w >= 980 and 3 or (grid_r.w >= 580 and 2 or 1)
        local gap = 14
        local card_w = math.floor((grid_r.w - gap * (cols - 1)) / cols)
        local card_h = lh * 8 + 44
        local num_rows = math.ceil(#cards / cols)
        s.content_h = num_rows * (card_h + gap) + 8

        T.scroll_area("ov_scroll", s, grid_r, s.content_h, function(scroll)
            for i, c in ipairs(cards) do
                local row_i = math.floor((i - 1) / cols)
                local col_i = (i - 1) % cols
                local cx = grid_r.x + col_i * (card_w + gap)
                local cy = grid_r.y + row_i * (card_h + gap) - scroll
                if cy + card_h >= grid_r.y and cy <= grid_r.y + grid_r.h then
                    local hit = ui.hit("ov_card_" .. i, cx, cy, card_w, card_h)
                    if hit.hovered and ui.set_cursor then ui.set_cursor("pointer") end
                    d.shadow(cx, cy, card_w, card_h, 8, 6, th.shadow)
                    local border_col = c.status == "attention" and th.attention
                        or (hit.hovered and th.accent or th.panel_border)
                    T.panel({x = cx, y = cy, w = card_w, h = card_h},
                        hit.hovered and 0x1e2832ff or th.panel_bg, border_col, 8)

                    -- Card header
                    local sp_name = c.space and c.space.name or "Space"
                    local badge_w = math.min(110, d.measure_text(sp_name) + 14)
                    d.rect(cx + 10, cy + 10, badge_w, lh + 4, th.accent_dim, 4)
                    d.text(cx + 17, cy + 12, T.truncate(sp_name, badge_w - 12), th.accent)

                    local title_x = cx + 18 + badge_w
                    local status_lbl = c.status:upper()
                    local sw = d.measure_text(status_lbl) + 14
                    d.text(title_x, cy + 12, T.truncate(c.tab.title, math.max(20, card_w - badge_w - sw - 34)), th.ink)
                    T.status_dot(cx + card_w - sw - 8, cy + 12 + math.floor(lh / 2), 4, c.status)
                    d.text(cx + card_w - sw, cy + 12, status_lbl, th.muted)

                    -- Terminal tail preview
                    local py = cy + lh + 22
                    local ph = card_h - lh - 32
                    d.rect(cx + 10, py, card_w - 20, ph, th.terminal_bg, 6)
                    d.push_clip(cx + 14, py + 4, math.max(1, card_w - 28), math.max(1, ph - 8))
                    if #c.tail == 0 then
                        local msg = c.status == "recoverable"
                            and ("Recoverable: " .. (c.node.keep.harness ~= "" and c.node.keep.harness or "shell") .. " (click to resume)")
                            or (c.alive and "(waiting for output…)" or "(session exited)")
                        d.text(cx + 16, py + 8, T.truncate(msg, card_w - 32), th.dim)
                    else
                        for li, line in ipairs(c.tail) do
                            local draw_fn = d.mono_text or d.text
                            draw_fn(cx + 16, py + 6 + (li - 1) * lh, T.truncate(line, card_w - 32), 0xb8c8d2ff)
                        end
                    end
                    d.pop_clip()

                    if hit.clicked and c.space then
                        spaces.select(c.space.id)
                        spaces.tab_select(c.space.id, c.tab.id)
                        if c.node.session_id and c.node.session_id > 0 then
                            spaces.clear_flags(c.node.session_id)
                        end
                        side2.state.focus("terminal")
                        s.open = false
                        return
                    end
                end
            end
        end)
    end,
}
