local ui = side2.ui
local T = ui.load("toolkit.lua")

local function filter_commands(query)
    local scored = {}
    for _, cmd in ipairs(side2.commands.list()) do
        local hay = (cmd.category or "") .. " " .. (cmd.title or "") .. " " .. (cmd.id or "")
        local sc = T.fuzzy_score(hay, query)
        if sc then
            scored[#scored + 1] = {cmd = cmd, score = sc}
        end
    end
    table.sort(scored, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return (a.cmd.title or "") < (b.cmd.title or "")
    end)
    return scored
end

return {
    init = function(s)
        s.open = false
        s.input = T.input_init("")
        s.choice = 1
        s.items = {}
        s.root_state = nil
    end,

    toggle = function(s, root_state)
        s.open = not s.open
        s.root_state = root_state
        if s.open then
            s.input = T.input_init("")
            s.choice = 1
            s.items = filter_commands("")
        end
    end,

    -- Open (not toggle) with a pre-filled query, e.g. "New Tab" for the template picker.
    open_query = function(s, root_state, query)
        s.open = true
        s.root_state = root_state
        s.input = T.input_init(query or "")
        s.choice = 1
        s.items = filter_commands(query or "")
    end,

    on_event = function(s, ev)
        if not s.open then return false end
        if ev.kind == "key" then
            if ev.key == "Down" or (ev.ctrl and ev.key == "N") then
                if #s.items > 0 then s.choice = (s.choice % #s.items) + 1 end
                return true
            elseif ev.key == "Up" or (ev.ctrl and ev.key == "P") then
                if #s.items > 0 then s.choice = ((s.choice - 2) % #s.items) + 1 end
                return true
            end
        end
        if ev.kind == "down" and s.box and not T.inside(s.box, ev.x, ev.y) then
            s.open = false
            return true
        end
        if T.input_event(s.input, ev, {
            on_change = function(text)
                s.items = filter_commands(text)
                s.choice = 1
            end,
            on_submit = function()
                local chosen = s.items[s.choice]
                s.open = false
                if chosen and chosen.cmd then
                    side2.commands.run(chosen.cmd.id, s.root_state)
                end
            end,
            on_cancel = function() s.open = false end,
        }) then
            return true
        end
        return ev.kind == "key" or ev.kind == "text"
    end,

    draw = function(s, d, r)
        if not s.open then return end
        local th = T.theme
        local _, lh = d.measure_text("M")
        d.rect(r.x, r.y, r.w, r.h, 0x060a0eb8)

        local pw = math.min(560, r.w - 40)
        local max_rows = math.min(12, math.max(1, #s.items))
        local row_h = lh + 12
        local ph = lh + 32 + max_rows * row_h + 12
        local px = r.x + math.floor((r.w - pw) / 2)
        local py = r.y + math.max(28, math.floor(r.h * 0.12))
        s.box = {x = px, y = py, w = pw, h = ph}

        d.shadow(px, py, pw, ph, 10, 14, th.shadow)
        T.panel({x = px, y = py, w = pw, h = ph}, th.panel_bg, th.panel_border, 10)

        T.input_draw("palette_input", s.input, {x = px + 10, y = py + 10, w = pw - 20, h = lh + 14}, {
            focused = true,
            placeholder = "Type a command… (Enter to run, Esc to close)",
        })

        local y = py + lh + 30
        if #s.items == 0 then
            d.text(px + 16, y + 6, "No matching commands", th.dim)
            return
        end
        local start_i = math.max(1, s.choice - max_rows + 1)
        local end_i = math.min(#s.items, start_i + max_rows - 1)
        for i = start_i, end_i do
            local cmd = s.items[i].cmd
            local rr = {x = px + 8, y = y, w = pw - 16, h = row_h}
            local hit = ui.hit("pal_row_" .. i, rr.x, rr.y, rr.w, rr.h)
            if hit.hovered then
                if ui.set_cursor then ui.set_cursor("pointer") end
                s.choice = i
            end
            if i == s.choice then
                d.rect(rr.x, rr.y, rr.w, rr.h, th.active_bg, 6)
            end
            local ty = rr.y + math.floor((rr.h - lh) / 2)
            local cat = cmd.category or "General"
            local cw = d.measure_text(cat) + 12
            d.rect(rr.x + 8, rr.y + 4, cw, rr.h - 8, 0x16202aff, 4)
            d.text(rr.x + 14, ty, cat, th.accent)
            local sc_w = 0
            if cmd.shortcut and cmd.shortcut ~= "" then
                sc_w = d.measure_text(cmd.shortcut) + 14
                d.rect(rr.x + rr.w - sc_w - 6, rr.y + 4, sc_w, rr.h - 8, 0x141b22ff, 4)
                d.text(rr.x + rr.w - sc_w + 1, ty, cmd.shortcut, th.muted)
            end
            local tx = rr.x + 16 + cw
            local max_tw = math.max(20, rr.w - cw - sc_w - 30)
            d.text(tx, ty, T.truncate(cmd.title, max_tw), i == s.choice and th.ink or 0xcad4dcff)
            if hit.clicked then
                s.open = false
                side2.commands.run(cmd.id, s.root_state)
                return
            end
            y = y + row_h
        end
    end,
}
