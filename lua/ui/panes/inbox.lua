local ui = side2.ui
local T = ui.load("toolkit.lua")

local function answer(s, item, oi)
    if item.host_id then
        local ok, selected = pcall(side2.hosts.select, item.host_id)
        if not ok or not selected then
            s.error = "Cannot reach " .. item.host_id .. ". Answer was not sent."
            return
        end
    end
    local ok, result = pcall(side2.state.answer, item.prompt_id, item.prompt_epoch, oi - 1)
    if not ok or result ~= "answered" then
        s.error = "Answer failed — " .. tostring(result or "host disconnected")
        return
    end
    -- The daemon removes just the answered prompt from the shared inbox.
    s.error = nil
end

local function jump_to(item)
    if item.host_id and side2.hosts and side2.hosts.select then
        pcall(side2.hosts.select, item.host_id)
    end
    if item.kind == "proposal" then
        if item.buffer_id and item.buffer_id > 0 then
            pcall(side2.state.buffer, item.buffer_id)
        end
        pcall(side2.state.focus, "editor")
        return
    end
    if item.space_id and item.space_id > 0 and side2.spaces then
        pcall(side2.spaces.select, item.space_id)
        if item.tab_id and item.tab_id > 0 then
            pcall(side2.spaces.tab_select, item.space_id, item.tab_id)
        end
    end
    if item.session_id and item.session_id > 0 then
        pcall(side2.state.terminal, item.session_id)
        pcall(side2.state.focus, "terminal")
        if side2.spaces and side2.spaces.clear_flags then
            pcall(side2.spaces.clear_flags, item.session_id)
        end
    end
end

local function badge_color(kind)
    if kind == "prompt" then return 0xe8b86dff, 0x2b2316ff, "PROMPT"
    elseif kind == "blocked" then return 0xf27d72ff, 0x2f191cff, "BLOCKED"
    elseif kind == "failed" then return 0xf27d72ff, 0x2f191cff, "FAILED"
    elseif kind == "proposal" then return 0x70d4b4ff, 0x162b26ff, "DIFF"
    else return 0x89c4f4ff, 0x182534ff, "ATTN" end
end

return {
    init = function(s)
        s.open = false
        s.selected = 1
        s.scroll = 0
        s.content_h = 0
    end,

    toggle = function(s)
        s.open = not s.open
        s.error = nil
        s.selected = 1
        s.scroll = 0
    end,

    on_event = function(s, ev)
        if not s.open then return false end
        if ev.kind == "key" then
            local items = (side2.hosts and side2.hosts.attention_items and side2.hosts.attention_items()) or {}
            if ev.key == "Escape" then
                s.open = false
                return true
            elseif ev.key == "Down" or ev.key == "J" then
                s.selected = math.min(math.max(1, #items), s.selected + 1)
                return true
            elseif ev.key == "Up" or ev.key == "K" then
                s.selected = math.max(1, s.selected - 1)
                return true
            elseif ev.key == "Return" then
                local it = items[s.selected]
                if it then
                    jump_to(it)
                    s.open = false
                end
                return true
            end
        end
        if s.list_rect and T.scroll_wheel(s, s.list_rect, s.content_h, ev) then
            return true
        end
        if ev.kind == "down" and s.card_rect then
            local cr = s.card_rect
            if ev.x < cr.x or ev.x > cr.x + cr.w or ev.y < cr.y or ev.y > cr.y + cr.h then
                s.open = false
                return true
            end
        end
        return false
    end,

    draw = function(s, d, r)
        if not s.open then return end
        local th = T.theme
        local _, lh = d.measure_text("M")
        local items = (side2.hosts and side2.hosts.attention_items and side2.hosts.attention_items()) or {}
        if s.selected > #items then s.selected = math.max(1, #items) end

        d.rect(r.x, r.y, r.w, r.h, 0x060a0e88)
        local w = math.min(720, r.w - 48)
        local h = math.min(500, r.h - 64)
        local x = math.floor(r.x + (r.w - w) / 2)
        local y = math.floor(r.y + (r.h - h) * 0.16)
        s.card_rect = {x = x, y = y, w = w, h = h}

        d.shadow(x, y, w, h, 10, 18, 0x000000bb)
        T.panel(s.card_rect, {bg = 0x161d24ff, border = th.border_hi, radius = 10})

        local hdr_h = lh + 20
        d.text(x + 16, y + 10, ("Attention Inbox  (%d)"):format(#items), th.text)
        local sub = "All Hosts · Prompts, Blocked Agents, Proposals · Enter to jump · Esc to close"
        local sw = d.measure_text(sub)
        if x + 220 + sw < x + w - 42 then
            d.text(x + w - sw - 46, y + 10, sub, th.muted)
        end
        if T.button("inbox_close", {x = x + w - 34, y = y + 6, w = 24, h = 24}, "✕", {fg = th.muted}).clicked then
            s.open = false
            return
        end
        d.rect(x + 1, y + hdr_h, w - 2, 1, th.divider)

        if s.error then
            d.text(x + 16, y + hdr_h + 6, T.truncate(s.error, w - 32), 0xf27d72ff)
            hdr_h = hdr_h + lh + 8
        end
        local list_r = {x = x + 10, y = y + hdr_h + 8, w = w - 20, h = h - hdr_h - 16}
        s.list_rect = list_r
        d.push_clip(list_r.x, list_r.y, list_r.w, list_r.h)

        if #items == 0 then
            local msg = "All clear across connected hosts — no agents waiting for attention."
            local mw = d.measure_text(msg)
            d.text(list_r.x + math.floor((list_r.w - mw) / 2), list_r.y + math.floor(list_r.h / 2) - lh, msg, th.muted)
            s.content_h = 0
            d.pop_clip()
            return
        end

        local cy = list_r.y - (s.scroll or 0)
        for idx, item in ipairs(items) do
            local has_opts = item.kind == "prompt" and item.options and #item.options > 0
            local row_h = has_opts and (lh * 3 + 26) or (lh * 2 + 18)
            local rr = {x = list_r.x, y = cy, w = list_r.w, h = row_h}
            local hst = ui.hit("inbox_item_" .. idx, rr.x, rr.y, rr.w, rr.h)
            local sel = (idx == s.selected)
            d.border(rr.x, rr.y, rr.w, rr.h, sel and 0x22303dff or (hst.hovered and 0x1c2630ff or 0x182028ff),
                     6, 1, sel and th.accent or th.divider)

            local fg, bg, lbl = badge_color(item.kind)
            local bw = d.measure_text(lbl) + 12
            d.rect(rr.x + 10, rr.y + 8, bw, lh + 4, bg, 4)
            d.text(rr.x + 16, rr.y + 10, lbl, fg)

            local host_tag = item.host_label or "Local"
            local htw = d.measure_text(host_tag) + 10
            d.rect(rr.x + 16 + bw, rr.y + 8, htw, lh + 4, 0x11171dff, 4)
            d.text(rr.x + 21 + bw, rr.y + 10, host_tag, th.muted)

            local title_x = rr.x + 24 + bw + htw
            local title = T.truncate(item.title or "Session", rr.w - (title_x - rr.x) - 16)
            d.text(title_x, rr.y + 10, title, th.text)

            local detail = item.detail or ""
            if item.harness and item.harness ~= "" then
                detail = "[" .. item.harness .. "] " .. detail
            end
            if detail ~= "" then
                d.text(rr.x + 12, rr.y + lh + 14, T.truncate(detail, rr.w - 24), th.muted)
            end

            if has_opts then
                local ox = rr.x + 12
                local oy = rr.y + lh * 2 + 18
                local key = ("inbox_opt_%s_%s_%s_"):format(item.host_id or "local", item.prompt_id, item.prompt_epoch)
                for oi, opt in ipairs(item.options) do
                    local ow = math.min(200, d.measure_text(opt) + 18)
                    local ob = T.button(key .. oi, {x = ox, y = oy, w = ow, h = lh + 6}, opt, {
                        bg = 0x243440ff, fg = th.accent,
                    })
                    if ob.clicked then
                        d.pop_clip()
                        answer(s, item, oi)
                        return
                    end
                    ox = ox + ow + 8
                    if ox > rr.x + rr.w - 60 then break end
                end
            elseif hst.clicked then
                d.pop_clip()
                jump_to(item)
                s.open = false
                return
            end
            cy = cy + row_h + 6
        end
        s.content_h = cy + (s.scroll or 0) - list_r.y + 8
        d.pop_clip()
    end,
}
