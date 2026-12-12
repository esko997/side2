local ui = side2.ui
local T = ui.load("toolkit.lua")

local function target_session(info)
    local ws = side2.spaces and side2.spaces.state and side2.spaces.state()
    if not ws then return 0 end
    local active_tab
    for _, space in ipairs(ws.spaces or {}) do
        if space.id == ws.active_space_id then active_tab = space.active_tab_id end
    end
    local target, rank, ambiguous = 0, 0, false
    for _, tab in ipairs(ws.tabs or {}) do
        if tab.space_id == ws.active_space_id then
            for i, node in ipairs(tab.nodes or {}) do
                local sid = node.session_id or 0
                if not node.is_split and node.kind == "terminal" and sid > 0 then
                    local st = (side2.spaces.status and side2.spaces.status(sid)) or {}
                    local agent = (st.agent_harness or "") ~= "" or (node.agent_harness or "") ~= ""
                        or (node.keep and (node.keep.harness or "") ~= "")
                    if agent and st.alive ~= false and st.agent_state ~= "exited" then
                        local active = active_tab and tab.id == active_tab
                        local focused = info.focus ~= "editor" and sid == info.session
                        local score = focused and 4 or (active and i == tab.active_leaf and 3)
                            or (active and 2) or 1
                        if score > rank then
                            target, rank, ambiguous = sid, score, false
                        elseif score == rank and target ~= sid then
                            ambiguous = true
                        end
                    end
                end
            end
        end
    end
    if ambiguous then return 0, "Focus the agent you want to send to." end
    return target
end

local function notice(s, message, failed)
    s.notice, s.failed, s.scroll = message, failed, 0
end

local function send_context(s, sid, msg)
    -- terminal.paste() uses the system clipboard and focused pane. Only send()
    -- takes a target. Keep the draft on one line and leave Enter to the user.
    local draft = msg:gsub("\\", "\\\\"):gsub("\n", "\\n"):gsub("%c", function(c)
        return ("\\x%02x"):format(c:byte())
    end)
    if side2.state.info().host ~= s.host then
        notice(s, "Host changed. Draft was not sent.", true)
        return
    end
    local ok, result, err = pcall(side2.terminal.send, sid, draft)
    if side2.state.info().host ~= s.host then
        notice(s, "Host disconnected. Check the agent before retrying.", true)
    elseif not ok or result == false or err then
        notice(s, "Could not send to agent #" .. sid .. " — " .. tostring(err or result), true)
    else
        notice(s, "Draft sent to agent #" .. sid .. ". Review it before pressing Enter.")
    end
end

local function resolve(s, hunks, accept, index)
    local action = accept and "Accepted" or "Rejected"
    local count = 0
    if side2.state.info().host ~= s.host then
        notice(s, "Host changed. No hunks were updated.", true)
        return
    end
    for i = index or #hunks, index or 1, -1 do
        local h = hunks[i]
        local ok, result, err = pcall(side2.editor.resolve_hunk, h.id, h.index, accept)
        -- A disconnected remote can return no values and switch to local.
        if side2.state.info().host ~= s.host then
            notice(s, "Host disconnected. Check the remaining hunks before retrying.", true)
            return
        end
        if not ok or result == false or err then
            notice(s, ("Hunk #%d failed after %d changes — %s"):format(i, count, tostring(err or result)), true)
            return
        end
        count = count + 1
    end
    notice(s, action .. (index and " hunk #" .. index or " all pending hunks"))
end

local function split_lines(str, max_lines)
    local out = {}
    for line in (str .. "\n"):gmatch("(.-)\n") do
        out[#out + 1] = line
        if #out >= max_lines then break end
    end
    return out
end

return {
    init = function(s)
        s.open = false
        s.scroll = 0
        s.content_h = 0
        s.notice = nil
    end,

    toggle = function(s)
        s.open = not s.open
        s.scroll = 0
        s.notice = nil
    end,

    on_event = function(s, ev)
        if not s.open then return false end
        if ev.kind == "key" and ev.key == "Escape" then
            s.open = false
            return true
        end
        if s.diff_rect and T.scroll_wheel(s, s.diff_rect, s.content_h, ev) then
            return true
        end
        return false
    end,

    draw = function(s, d, r)
        if not s.open then return end
        local th = T.theme
        local _, lh = d.measure_text("M")
        local info = side2.state.info() or {}
        s.host = info.host
        local hunks = (side2.editor.proposals and side2.editor.proposals()) or {}
        local diags = (side2.state.diagnostics and side2.state.diagnostics()) or {}
        local text = (side2.editor.snapshot and select(1, side2.editor.snapshot())) or ""
        local sid, reason = target_session(info)
        local unavailable = reason or "No active agent in this space."
        local term_st = (sid > 0 and side2.spaces and side2.spaces.status) and side2.spaces.status(sid) or {}

        d.rect(r.x, r.y, r.w, r.h, 0x070b10cc)
        local pad = 20
        local card = {x = r.x + pad, y = r.y + pad, w = math.max(320, r.w - pad * 2), h = math.max(240, r.h - pad * 2)}
        d.shadow(card.x, card.y, card.w, card.h, 10, 20, 0x000000cc)
        T.panel(card, {bg = 0x131a22ff, border = th.border_hi, radius = 10})

        -- Header bar
        local hdr_h = lh + 20
        d.text(card.x + 16, card.y + 10,
            ("Agent Task Review  ·  %s  (%d hunk%s, %d diag)")
                :format(T.short_path(info.path ~= "" and info.path or "Scratch"), #hunks, #hunks == 1 and "" or "s", #diags),
            th.text)

        -- Right header action buttons
        local bx = card.x + card.w - 36
        if T.button("tr_close", {x = bx, y = card.y + 6, w = 26, h = hdr_h - 12}, "✕", {fg = th.muted}).clicked then
            s.open = false
            return
        end
        if #hunks > 0 then
            bx = bx - 96
            if T.button("tr_reject_all", {x = bx, y = card.y + 6, w = 90, h = hdr_h - 12}, "Reject All", {
                bg = 0x2f1b20ff, fg = 0xf27d72ff,
            }).clicked then
                resolve(s, hunks, false)
            end
            bx = bx - 98
            if T.button("tr_accept_all", {x = bx, y = card.y + 6, w = 92, h = hdr_h - 12}, "Accept All", {
                bg = 0x173129ff, fg = 0x70d4b4ff,
            }).clicked then
                resolve(s, hunks, true)
            end
        end
        d.rect(card.x + 1, card.y + hdr_h, card.w - 2, 1, th.divider)

        local body = {x = card.x + 10, y = card.y + hdr_h + 8, w = card.w - 20, h = card.h - hdr_h - 16}
        local left_w = math.floor(body.w * 0.58)
        local right_w = body.w - left_w - 10
        local diff_r = {x = body.x, y = body.y, w = left_w, h = body.h}
        local agent_r = {x = body.x + left_w + 10, y = body.y, w = right_w, h = body.h}
        s.diff_rect = diff_r

        -- Left column: Diff Hunks + Diagnostics
        d.push_clip(diff_r.x, diff_r.y, diff_r.w, diff_r.h)
        local cy = diff_r.y - (s.scroll or 0)
        if s.notice then
            d.rect(diff_r.x, cy, diff_r.w, lh + 10, s.failed and 0x2f191cff or 0x1b2f2cff, 4)
            d.text(diff_r.x + 10, cy + 5, T.truncate(s.notice, diff_r.w - 20), s.failed and 0xf27d72ff or 0x70d4b4ff)
            cy = cy + lh + 16
        end

        if #hunks == 0 then
            T.panel({x = diff_r.x, y = cy, w = diff_r.w, h = lh * 3 + 22}, {bg = 0x172029ff, border = th.divider, radius = 6})
            d.text(diff_r.x + 14, cy + 10, "No pending agent edit proposals on this buffer.", th.muted)
            d.text(diff_r.x + 14, cy + lh + 16, "Use 'Send Current Function -> Agent' on the right to ask your agent to propose a diff.", th.muted)
            cy = cy + lh * 3 + 32
        else
            for idx, h in ipairs(hunks) do
                local old_txt = text:sub((h.start or 0) + 1, h.finish or 0)
                local new_txt = h.text or h.replacement or ""
                local old_lines = split_lines(old_txt, 6)
                local new_lines = split_lines(new_txt, 6)
                local block_h = lh + 26 + (#old_lines + #new_lines) * (lh + 2) + 10
                local hr = {x = diff_r.x, y = cy, w = diff_r.w, h = block_h}
                T.panel(hr, {bg = 0x172029ff, border = th.divider, radius = 6})
                d.text(hr.x + 12, hr.y + 8,
                    ("Hunk #%d  ·  %s  (bytes %d..%d)"):format(idx, h.label or "proposal", h.start or 0, h.finish or 0),
                    th.accent)
                if T.button("tr_acc_" .. idx, {x = hr.x + hr.w - 154, y = hr.y + 4, w = 70, h = lh + 6}, "Accept", {
                    bg = 0x173129ff, fg = 0x70d4b4ff,
                }).clicked then
                    resolve(s, hunks, true, idx)
                end
                if T.button("tr_rej_" .. idx, {x = hr.x + hr.w - 78, y = hr.y + 4, w = 70, h = lh + 6}, "Reject", {
                    bg = 0x2f1b20ff, fg = 0xf27d72ff,
                }).clicked then
                    resolve(s, hunks, false, idx)
                end
                local ly = hr.y + lh + 16
                for _, ol in ipairs(old_lines) do
                    d.rect(hr.x + 8, ly, hr.w - 16, lh + 2, 0x2b171bff, 2)
                    d.mono_text(hr.x + 12, ly, "- " .. T.truncate(ol, hr.w - 28), 0xf29b92ff)
                    ly = ly + lh + 2
                end
                for _, nl in ipairs(new_lines) do
                    d.rect(hr.x + 8, ly, hr.w - 16, lh + 2, 0x152c25ff, 2)
                    d.mono_text(hr.x + 12, ly, "+ " .. T.truncate(nl, hr.w - 28), 0x8be4c7ff)
                    ly = ly + lh + 2
                end
                cy = cy + block_h + 10
            end
        end

        if #diags > 0 then
            d.text(diff_r.x + 4, cy + 4, ("Active Diagnostics (%d)"):format(#diags), th.attention)
            cy = cy + lh + 10
            for i, dg in ipairs(diags) do
                if i > 10 then break end
                local dr = {x = diff_r.x, y = cy, w = diff_r.w, h = lh + 10}
                d.rect(dr.x, dr.y, dr.w, dr.h, 0x251a1eff, 4)
                d.text(dr.x + 8, dr.y + 5,
                    T.truncate(("L%d:%d  %s"):format(dg.line or 1, dg.col or 1, dg.message or ""), dr.w - 16),
                    0xf2a65aff)
                cy = cy + lh + 14
            end
        end
        s.content_h = cy + (s.scroll or 0) - diff_r.y + 12
        d.pop_clip()

        -- Right column: Live Agent Terminal + Context-Send Actions
        T.panel(agent_r, {bg = 0x10161cff, border = th.divider, radius = 6})
        local ah_h = lh + 18
        local st_lbl = term_st.agent_state or "unknown"
        d.text(agent_r.x + 12, agent_r.y + 8,
            sid > 0 and ("Agent Terminal #%d  ·  %s"):format(sid, st_lbl) or "No agent selected", th.text)
        local act_y = agent_r.y + ah_h + 4
        local act_h = lh + 10
        local act_btns = T.row({x = agent_r.x + 8, y = act_y, w = agent_r.w - 16, h = act_h},
            {{flex = 1}, {flex = 1}}, {gap = 6})
        if T.button("tr_send_fn", act_btns[1], "Send Function -> Agent", {
            bg = 0x1d313cff, fg = 0x70d4b4ff,
        }).clicked then
            if sid == 0 then
                notice(s, unavailable, true)
            else
                local start_b, end_b
                if side2.editor.ast_range then
                    local ok
                    ok, start_b, end_b = pcall(side2.editor.ast_range, false)
                    if not ok then
                        notice(s, "Cannot find enclosing function — " .. tostring(start_b), true)
                        return
                    end
                end
                if start_b and end_b and end_b > start_b then
                    local snippet = text:sub(start_b + 1, math.min(end_b, start_b + 1200))
                    send_context(s, sid, ("Please review %s:\n%s"):format(info.path or "buffer", snippet))
                else
                    notice(s, "No enclosing function found.", true)
                end
            end
        end
        if T.button("tr_send_diag", act_btns[2], "Send Diags -> Agent", {
            bg = 0x262231ff, fg = 0xe8b86dff,
        }).clicked then
            if sid == 0 then
                notice(s, unavailable, true)
            elseif #diags == 0 then
                notice(s, "No diagnostics to send.")
            else
                local lines = {"Please fix these diagnostics in " .. (info.path or "buffer") .. ":"}
                for i, dg in ipairs(diags) do
                    if i > 8 then break end
                    lines[#lines + 1] = ("- L%d:%d %s"):format(dg.line or 1, dg.col or 1, dg.message or "")
                end
                send_context(s, sid, table.concat(lines, "\n"))
            end
        end

        local term_y = act_y + act_h + 8
        local term_h = math.max(40, agent_r.y + agent_r.h - term_y - 6)
        if sid > 0 then
            d.terminal(sid, agent_r.x + 4, term_y, agent_r.w - 8, term_h)
        else
            d.text(agent_r.x + 14, term_y + 14, unavailable, th.muted)
        end
    end,
}
