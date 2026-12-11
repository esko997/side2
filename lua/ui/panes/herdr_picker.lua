-- Modal fuzzy picker for attaching to live Herdr (`hc`) sessions from SIDE2.
local ui = side2.ui
local T = ui.load("toolkit.lua")
local herdr = ui.load("herdr.lua")
local spaces = side2.spaces

local function active_space_and_tab()
    local ws = spaces.state()
    local sp, tab
    for _, x in ipairs(ws.spaces or {}) do
        if x.id == ws.active_space_id then sp = x; break end
    end
    if not sp and ws.spaces and #ws.spaces > 0 then sp = ws.spaces[1] end
    if sp then
        for _, t in ipairs(ws.tabs or {}) do
            if t.id == sp.active_tab_id then tab = t; break end
        end
        if not tab then
            for _, t in ipairs(ws.tabs or {}) do
                if t.space_id == sp.id then tab = t; break end
            end
        end
    end
    return ws, sp, tab
end

local function refresh_list(s)
    local res = herdr.list(s.show_all)
    s.available = res.available
    s.machines = res.machines or {}
    s.all_items = res.terminals or {}
    s.error = res.error
    s.index = 1
    s.scroll = 0
end

local function filtered_items(s)
    local q = (s.query and s.query.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local out = {}
    for _, item in ipairs(s.all_items or {}) do
        if q == "" then
            out[#out + 1] = item
        else
            local hay = table.concat({
                item.machine, item.address, item.title, item.agent, item.status, item.cwd,
            }, " ")
            local sc = T.fuzzy_score(hay, q)
            if sc then out[#out + 1] = item end
        end
    end
    return out
end

local function run_action(s, item, mode)
    if not item then return end
    local _, sp, tab = active_space_and_tab()
    if mode == "split_right" or mode == "split_down" then
        local ok, err = herdr.attach_split(item, tab, tab and tab.active_leaf, mode ~= "split_down")
        if not ok then
            s.notice = "Attach failed: " .. tostring(err)
            return
        end
    elseif mode == "graduate" then
        local tid, info = herdr.graduate_to_native(item, sp)
        if not tid then
            s.notice = "Graduate failed: " .. tostring(info)
            return
        end
    else
        local tid, err = herdr.attach_tab(item, sp)
        if not tid then
            s.notice = "Attach failed: " .. tostring(err)
            return
        end
    end
    s.open = false
end

local function status_dot_kind(item)
    if item.state ~= "live" then return "exited" end
    if item.status == "working" then return "running" end
    if item.status == "done" then return "unread" end
    return "idle"
end

return {
    init = function(s)
        s.open = false
        s.show_all = false
        s.query = T.input_init("")
        s.all_items = {}
        s.machines = {}
        s.index = 1
        s.scroll = 0
        s.notice = nil
        s.error = nil
    end,

    toggle = function(s, root_state)
        s.open = not s.open
        s.root_state = root_state
        if s.open then
            s.query = T.input_init("")
            s.notice = nil
            refresh_list(s)
        end
    end,

    on_event = function(s, ev)
        if not s.open then return false end
        if ev.kind == "down" and s.box and not T.inside(s.box, ev.x, ev.y) then
            s.open = false
            return true
        end
        if ev.kind == "wheel" and s.list_r then
            if T.scroll_wheel(s, s.list_r, s.content_h or 0, ev) then return true end
        end
        if ev.kind == "key" then
            local items = filtered_items(s)
            if ev.key == "Escape" then
                s.open = false
                return true
            elseif ev.ctrl and not ev.alt and (ev.key == "R" or ev.key == "r") then
                refresh_list(s)
                s.notice = "Refreshed Herdr sessions"
                return true
            elseif ev.key == "Down" or (ev.ctrl and ev.key == "N") then
                s.index = math.min(math.max(1, #items), (s.index or 1) + 1)
                return true
            elseif ev.key == "Up" or (ev.ctrl and ev.key == "P") then
                s.index = math.max(1, (s.index or 1) - 1)
                return true
            elseif ev.key == "Return" or ev.key == "Keypad Enter" then
                local item = items[s.index]
                if item then
                    local mode = ev.alt and "graduate" or (ev.shift and "split_right" or "tab")
                    run_action(s, item, mode)
                end
                return true
            end
        end
        if T.input_event(s.query, ev, {
            on_cancel = function() s.open = false end,
            on_change = function() s.index = 1; s.scroll = 0 end,
        }) then
            return true
        end
        return ev.kind == "key" or ev.kind == "text"
    end,

    draw = function(s, d, r)
        if not s.open then return end
        local th = T.theme
        local _, lh = d.measure_text("M")
        d.rect(r.x, r.y, r.w, r.h, 0x060a0ecc)

        local mw = math.min(780, math.max(480, r.w - 48))
        local mh = math.min(540, math.max(320, r.h - 48))
        local mx = r.x + math.floor((r.w - mw) / 2)
        local my = r.y + math.floor((r.h - mh) / 2)
        s.box = {x = mx, y = my, w = mw, h = mh}

        d.shadow(mx, my, mw, mh, 12, 16, th.shadow)
        T.panel(s.box, th.panel_bg, th.panel_border, 10)

        -- Header
        local hh = lh + 24
        d.rect(mx, my, mw, hh, th.rail_bg, 10)
        d.rect(mx, my + hh - 1, mw, 1, th.divider)
        local items = filtered_items(s)
        local title = ("Herdr Live Bridge · %d session%s (%d remote host%s)"):format(
            #items, #items == 1 and "" or "s", #(s.machines or {}), #(s.machines or {}) == 1 and "" or "s"
        )
        d.text(mx + 16, my + math.floor((hh - lh) / 2), title, th.accent, true)

        local all_btn = T.button("hc_toggle_all", {x = mx + mw - 236, y = my + 5, w = 82, h = hh - 10},
            s.show_all and "All" or "Live Only", {active = s.show_all, bg = th.hover_bg, fg = s.show_all and th.accent or th.muted})
        if all_btn.clicked then
            s.show_all = not s.show_all
            refresh_list(s)
        end
        local ref_btn = T.button("hc_refresh", {x = mx + mw - 148, y = my + 5, w = 72, h = hh - 10},
            "Refresh", {bg = th.hover_bg, fg = th.ink})
        if ref_btn.clicked then
            refresh_list(s)
            s.notice = "Refreshed Herdr sessions"
        end
        local cls_btn = T.button("hc_close", {x = mx + mw - 70, y = my + 5, w = 56, h = hh - 10},
            "Esc", {bg = th.hover_bg, fg = th.muted})
        if cls_btn.clicked then s.open = false; return end

        -- Search bar
        local sy = my + hh + 10
        local sh = lh + 12
        T.input_draw("hc_search", s.query, {x = mx + 14, y = sy, w = mw - 28, h = sh}, {
            focused = true,
            placeholder = "Filter by host, space, tab, agent, or directory…",
        })

        -- List body
        local ly = sy + sh + 10
        local footer_h = lh + 20
        local list_r = {x = mx + 14, y = ly, w = mw - 28, h = math.max(80, my + mh - footer_h - ly - 4)}
        s.list_r = list_r
        T.panel(list_r, th.input_bg, th.divider, 6)

        if s.error and #items == 0 then
            d.text(list_r.x + 16, list_r.y + 18, T.truncate(s.error, list_r.w - 32), th.attention)
        elseif #items == 0 then
            d.text(list_r.x + 16, list_r.y + 18, "No matching Herdr sessions.", th.muted)
        else
            s.index = math.max(1, math.min(#items, s.index or 1))
            local row_h = lh * 2 + 12
            s.content_h = #items * (row_h + 2) + 8
            -- Keep keyboard-selected row in view
            local sel_top = (s.index - 1) * (row_h + 2)
            local sel_bot = sel_top + row_h
            if sel_top < (s.scroll or 0) then s.scroll = sel_top
            elseif sel_bot > (s.scroll or 0) + list_r.h - 8 then s.scroll = math.max(0, sel_bot - list_r.h + 8) end

            T.scroll_area("hc_list_scroll", s, list_r, s.content_h, function(scroll)
                local first = math.max(1, math.floor(scroll / (row_h + 2)))
                local last = math.min(#items, first + math.ceil(list_r.h / (row_h + 2)) + 2)
                for i = first, last do
                    local it = items[i]
                    local ry = list_r.y + 4 + (i - 1) * (row_h + 2) - scroll
                    local row_r = {x = list_r.x + 6, y = ry, w = list_r.w - 16, h = row_h}
                    local hit = ui.hit("hc_row_" .. i, row_r.x, row_r.y, row_r.w, row_r.h)
                    if hit.hovered and ui.set_cursor then ui.set_cursor("pointer") end
                    if i == s.index then
                        d.rect(row_r.x, row_r.y, row_r.w, row_r.h, th.active_bg, 6)
                        d.rect(row_r.x, row_r.y + 5, 3, row_r.h - 10, th.accent, 2)
                    elseif hit.hovered then
                        d.rect(row_r.x, row_r.y, row_r.w, row_r.h, th.hover_bg, 6)
                    end
                    T.status_dot(row_r.x + 14, row_r.y + math.floor(lh / 2) + 5, 4, status_dot_kind(it))

                    -- Right-side pills: agent + status + host
                    local rx = row_r.x + row_r.w - 8
                    local function pill(text, bg, fg)
                        if not text or text == "" then return end
                        local pw = d.measure_text(text) + 12
                        rx = rx - pw
                        d.rect(rx, row_r.y + 4, pw, lh + 4, bg, 4)
                        d.text(rx + 6, row_r.y + 6, text, fg)
                        rx = rx - 6
                    end
                    pill(it.machine, 0x1e2a36ff, th.muted)
                    pill(it.agent, 0x1b333aff, th.accent)
                    if it.status ~= "" then
                        pill(it.status, it.status == "working" and 0x1e3a2bff or 0x222b35ff,
                            it.status == "working" and th.running or th.dim)
                    end

                    local max_title_w = math.max(80, rx - (row_r.x + 26))
                    d.text(row_r.x + 24, row_r.y + 5, T.truncate(it.title, max_title_w), th.ink)
                    local sub = it.address .. (it.cwd ~= "" and ("  ·  " .. T.short_path(it.cwd)) or "")
                    d.text(row_r.x + 24, row_r.y + lh + 7, T.truncate(sub, row_r.w - 34), th.dim)

                    if hit.clicked then
                        s.index = i
                        run_action(s, it, "tab")
                    elseif hit.right_clicked then
                        s.index = i
                        local cx, cy = ui.mouse()
                        T.open_menu(cx, cy, {
                            {label = "Attach in New Tab", action = function() run_action(s, it, "tab") end},
                            {label = "Attach in Split Right", action = function() run_action(s, it, "split_right") end},
                            {label = "Attach in Split Down", action = function() run_action(s, it, "split_down") end},
                            {sep = true},
                            {label = "Graduate to Native SIDE2 Card", action = function() run_action(s, it, "graduate") end},
                        })
                    end
                end
            end)
        end

        -- Footer
        local fy = my + mh - lh - 12
        local hint = s.notice or "Enter: Tab   Shift+Enter: Split   Alt+Enter: Graduate Card   Ctrl+R: Refresh"
        d.text(mx + 16, fy, T.truncate(hint, mw - 32), s.notice and th.accent or th.dim)
    end,
}
