local ui = side2.ui
local T = ui.load("toolkit.lua")
local templates = ui.load("templates.lua")
local spaces = side2.spaces

local function space_status_from(sp, tabs_by_id, statuses_map)
    local running, attention, unread, exited, working = 0, false, false, false, false
    for _, tid in ipairs(sp.tab_order or {}) do
        local tab = tabs_by_id[tid]
        if tab then
            for _, node in ipairs(tab.nodes or {}) do
                if not node.is_split and node.kind == "terminal" and node.session_id and node.session_id > 0 then
                    local st = statuses_map[node.session_id] or {}
                    if st.attention or st.agent_state == "blocked" then attention = true end
                    if st.agent_state == "working" then working = true end
                    if st.unread then unread = true end
                    if st.alive then running = running + 1
                    elseif st.exit_status and st.exit_status >= 0 then exited = true end
                end
            end
        end
    end
    local dot = "idle"
    if attention then dot = "attention"
    elseif working then dot = "running"
    elseif unread then dot = "unread"
    elseif running > 0 then dot = "running"
    elseif exited then dot = "exited" end
    return dot, running
end

return {
    init = function(s)
        s.scroll = 0
        s.content_h = 0
        s.modal = nil -- { mode = "new" | "rename", space_id, name_in, cwd_in, field = 1 }
    end,

    open_new_space = function(s)
        local cwd = ui.cwd and ui.cwd() or ""
        local base = cwd:match("[^/]+$") or "workspace"
        s.modal = {
            mode = "new",
            name_in = T.input_init(base),
            cwd_in = T.input_init(cwd),
            field = 1,
        }
    end,

    open_add_host = function(s)
        s.modal = {
            mode = "add_host",
            name_in = T.input_init("chungus2"),
            cwd_in = T.input_init("swatson@chungus2"),
            field = 1,
        }
    end,

    on_event = function(s, ev)
        if s.modal then
            local m = s.modal
            if ev.kind == "key" and ev.key == "Tab" then
                if m.mode == "new" or m.mode == "add_host" then m.field = (m.field == 1) and 2 or 1 end
                return true
            end
            local active = (m.field == 1) and m.name_in or m.cwd_in
            local submit = function()
                local name = (m.name_in.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
                if name == "" then name = m.mode == "add_host" and "remote" or "Space" end
                if m.mode == "add_host" then
                    local ssh = (m.cwd_in.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
                    if side2.hosts and ssh ~= "" then
                        ui.load("hosts.lua").edit(name, {id = name, label = name, ssh = ssh, auto_connect = true})
                    end
                elseif m.mode == "new" then
                    local cwd = (m.cwd_in.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
                    local sid = spaces.create(name, cwd, {}, "")
                    spaces.select(sid)
                    local st = spaces.state()
                    for _, sp in ipairs(st.spaces or {}) do
                        if sp.id == sid then templates.spawn_tab("dev-split", sp); break end
                    end
                elseif m.mode == "rename" and m.space then
                    spaces.update(m.space.id, {
                        name = name,
                        cwd = m.space.cwd,
                        active_tab_id = m.space.active_tab_id,
                        labels = m.space.labels,
                        meta = m.space.meta,
                    })
                end
                s.modal = nil
            end
            if T.input_event(active, ev, {
                on_submit = submit,
                on_cancel = function() s.modal = nil end,
            }) then
                return true
            end
            return ev.kind == "key" or ev.kind == "text"
        end
        if s.list_rect and T.scroll_wheel(s, s.list_rect, s.content_h, ev) then
            return true
        end
        return false
    end,

    draw = function(s, d, r)
        local th = T.theme
        local _, lh = d.measure_text("M")
        d.rect(r.x, r.y, r.w, r.h, th.sidebar_bg)
        d.rect(r.x + r.w - 1, r.y, 1, r.h, th.divider)

        local ws_state = spaces.state()
        local tabs_by_id = {}
        for _, t in ipairs(ws_state.tabs or {}) do tabs_by_id[t.id] = t end
        local alive_set = {}
        for _, sum in ipairs(side2.state.summaries() or {}) do
            if sum.alive then alive_set[sum.id] = true end
        end

        local header_h = lh + 18
        local footer_h = lh + 22
        local pad = 10

        -- Header
        d.rect(r.x, r.y, r.w - 1, header_h, th.rail_bg)
        d.rect(r.x, r.y + header_h - 1, r.w - 1, 1, th.divider)
        d.text(r.x + pad, r.y + math.floor((header_h - lh) / 2), "SPACES", th.muted)
        local add_btn = T.button("new_space_top", {x = r.x + r.w - 32, y = r.y + 5, w = 24, h = header_h - 10}, "+", {
            fg = th.accent, hover_bg = th.hover_bg,
        })
        if add_btn.clicked then
            local cwd = ui.cwd and ui.cwd() or ""
            s.modal = {
                mode = "new",
                name_in = T.input_init("space-" .. tostring(#(ws_state.spaces or {}) + 1)),
                cwd_in = T.input_init(cwd),
                field = 1,
            }
        end

        local list_r = {x = r.x, y = r.y + header_h, w = r.w - 1, h = math.max(1, r.h - header_h - footer_h)}
        s.list_rect = list_r

        -- Combined multi-host Spaces & live status across ALL connected hosts!
        s.host_error = nil
        local host_list = (side2.hosts and side2.hosts.all_spaces and side2.hosts.all_spaces()) or {
            {id = "local", label = "Local", status = "connected", active = true, workspace = ws_state, statuses = {}},
        }
        local total_spaces = 0
        for _, host in ipairs(host_list) do
            if host.workspace and host.workspace.spaces then
                total_spaces = total_spaces + #host.workspace.spaces
            end
        end

        local row_h = lh * 2 + 12
        local host_h = lh + 10
        local total_h = 8 + #host_list * (host_h + 2) + total_spaces * (row_h + 4) + 12
        s.content_h = total_h

        T.scroll_area("spaces_scroll", s, list_r, total_h, function(scroll)
            local y = list_r.y + 6 - scroll
            for _, host in ipairs(host_list) do
                local hhit = ui.hit("host_" .. host.id, list_r.x + 6, y, list_r.w - 12, host_h)
                if hhit.hovered and ui.set_cursor then ui.set_cursor("pointer") end
                if host.active then
                    d.rect(list_r.x + 6, y, list_r.w - 12, host_h, 0x1a232cff, 5)
                elseif hhit.hovered then
                    d.rect(list_r.x + 6, y, list_r.w - 12, host_h, th.hover_bg, 5)
                end
                local dot_st = host.status == "connected" and "running"
                    or (host.status == "reconnecting" and "attention" or "exited")
                T.status_dot(list_r.x + 16, y + math.floor(host_h / 2), 4, dot_st)
                local hlabel = host.label or host.id
                if host.status ~= "connected" then hlabel = hlabel .. " (" .. tostring(host.status) .. ")" end
                d.text(list_r.x + 26, y + 5, T.truncate(hlabel, list_r.w - 38), host.active and th.ink or th.muted)
                if hhit.hovered and host.error and host.error ~= "" then
                    s.host_error = host.error
                end
                if hhit.clicked and side2.hosts then
                    if host.status ~= "connected" and side2.hosts.reconnect then
                        side2.hosts.reconnect(host.id)
                    end
                    if side2.hosts.select then side2.hosts.select(host.id) end
                end
                if hhit.right_clicked and side2.hosts and host.id ~= "local" then
                    local mx, my = ui.mouse()
                    T.open_menu(mx, my, {
                        {label = "Reconnect " .. (host.label or host.id), action = function() side2.hosts.reconnect(host.id) end},
                        {sep = true},
                        {label = "Remove Host", danger = true, action = function() ui.load("hosts.lua").edit(host.id) end},
                    })
                end
                y = y + host_h + 2

                local hws = host.workspace
                if hws and hws.spaces then
                    local htabs = {}
                    for _, t in ipairs(hws.tabs or {}) do htabs[t.id] = t end
                    local hst = host.statuses or {}
                    for i, sp in ipairs(hws.spaces) do
                        local active = host.active and sp.id == hws.active_space_id
                        local box = {x = list_r.x + 8, y = y, w = list_r.w - 16, h = row_h}
                        local hit = ui.hit("space_" .. host.id .. "_" .. sp.id, box.x, box.y, box.w, box.h)
                        if hit.hovered and ui.set_cursor then ui.set_cursor("pointer") end
                        if active then
                            d.rect(box.x, box.y, box.w, box.h, th.active_bg, 6)
                            d.rect(box.x, box.y + 6, 3, box.h - 12, th.accent, 2)
                        elseif hit.hovered then
                            d.rect(box.x, box.y, box.w, box.h, th.hover_bg, 6)
                        end
                        local dot, running = space_status_from(sp, htabs, hst)
                        T.status_dot(box.x + 14, box.y + math.floor(lh / 2) + 5, 4, dot)
                        local idx_str = (host.active and i <= 9) and tostring(i) or ""
                        local name_max = box.w - 50
                        d.text(box.x + 24, box.y + 5, T.truncate(sp.name, name_max), active and th.ink or 0xcbd5dcff)
                        if running > 0 then
                            local badge = tostring(running)
                            local bw = d.measure_text(badge) + 10
                            d.rect(box.x + box.w - bw - 6, box.y + 4, bw, lh + 2, th.accent_dim, 4)
                            d.text(box.x + box.w - bw - 1, box.y + 5, badge, th.accent)
                        elseif idx_str ~= "" then
                            d.text(box.x + box.w - 16, box.y + 5, idx_str, th.dim)
                        end
                        local sub = T.short_path(sp.cwd)
                        d.text(box.x + 24, box.y + lh + 7, T.truncate(sub, box.w - 30), th.dim)

                        if hit.clicked then
                            if not host.active and side2.hosts and side2.hosts.select then
                                side2.hosts.select(host.id)
                            end
                            spaces.select(sp.id)
                            local active_tab = htabs[sp.active_tab_id]
                            if active_tab then
                                for _, n in ipairs(active_tab.nodes or {}) do
                                    if not n.is_split and n.kind == "terminal" and n.session_id > 0 then
                                        spaces.clear_flags(n.session_id)
                                    end
                                end
                            end
                        end
                        if hit.right_clicked then
                            local mx, my = ui.mouse()
                            T.open_menu(mx, my, {
                                {label = "New Shell Tab", action = function()
                                    if not host.active and side2.hosts then side2.hosts.select(host.id) end
                                    templates.spawn_tab("shell", sp)
                                end},
                                {label = "New Claude Tab", action = function()
                                    if not host.active and side2.hosts then side2.hosts.select(host.id) end
                                    templates.spawn_tab("claude", sp)
                                end},
                                {label = "New Dev Split", action = function()
                                    if not host.active and side2.hosts then side2.hosts.select(host.id) end
                                    templates.spawn_tab("dev-split", sp)
                                end},
                                {sep = true},
                                {label = "Rename Space", action = function()
                                    if not host.active and side2.hosts then side2.hosts.select(host.id) end
                                    s.modal = {
                                        mode = "rename",
                                        space = sp,
                                        name_in = T.input_init(sp.name),
                                        cwd_in = T.input_init(sp.cwd),
                                        field = 1,
                                    }
                                end},
                                {label = "Copy Directory", action = function()
                                    if side2.clipboard then side2.clipboard.set(sp.cwd or "") end
                                end},
                                {sep = true},
                                {label = "Delete Space", danger = true, action = function()
                                    if not host.active and side2.hosts then side2.hosts.select(host.id) end
                                    if #(hws.spaces or {}) > 1 then spaces.delete(sp.id) end
                                end},
                            })
                        end
                        y = y + row_h + 4
                    end
                end
            end
        end)

        -- Bottom rail controls: Files toggle & New Space
        local fy = r.y + r.h - footer_h
        d.rect(r.x, fy, r.w - 1, footer_h, th.rail_bg)
        d.rect(r.x, fy, r.w - 1, 1, th.divider)
        local cols = T.row({x = r.x + 6, y = fy + 4, w = r.w - 13, h = footer_h - 8}, {{flex = 1}, {flex = 1}}, {gap = 6})
        local files_btn = T.button("toggle_explorer", cols[1], "Files", {
            active = s.explorer_open,
            bg = 0x1a222aff,
            fg = s.explorer_open and th.accent or th.muted,
        })
        if files_btn.clicked then
            side2.commands.run("view.explorer_toggle")
        end
        local ov_btn = T.button("open_overview", cols[2], "Grid", {
            bg = 0x1a222aff,
            fg = th.muted,
        })
        if ov_btn.clicked then
            side2.commands.run("view.overview_toggle")
        end
    end,

    -- Drawn at root z-layer when modal is open so it spans the full window cleanly
    draw_modal = function(s, d, w, h)
        if not s.modal then return end
        local th = T.theme
        local _, lh = d.measure_text("M")
        d.rect(0, 0, w, h, 0x060a0ecc)
        local mw = math.min(440, w - 40)
        local two_fields = s.modal.mode == "new" or s.modal.mode == "add_host"
        local mh = two_fields and (lh * 6 + 76) or (lh * 4 + 54)
        local mx = math.floor((w - mw) / 2)
        local my = math.floor((h - mh) / 3)
        d.shadow(mx, my, mw, mh, 10, 12, th.shadow)
        T.panel({x = mx, y = my, w = mw, h = mh}, th.panel_bg, th.panel_border, 10)
        local title = s.modal.mode == "add_host" and "Add Remote SSH Host"
            or (s.modal.mode == "new" and "New Space" or "Rename Space")
        d.text(mx + 16, my + 14, title, th.ink)
        local y = my + lh + 26
        d.text(mx + 16, y, s.modal.mode == "add_host" and "Host ID / Label" or "Name", th.muted)
        y = y + lh + 4
        local h1 = T.input_draw("modal_name", s.modal.name_in, {x = mx + 16, y = y, w = mw - 32, h = lh + 12}, {
            focused = s.modal.field == 1,
            placeholder = s.modal.mode == "add_host" and "chungus2" or "Space name",
        })
        if h1.clicked then s.modal.field = 1 end
        y = y + lh + 20
        if two_fields then
            d.text(mx + 16, y, s.modal.mode == "add_host"
                and "SSH Target (Tab to switch field)"
                or "Working Directory (Tab to switch field)", th.muted)
            y = y + lh + 4
            local h2 = T.input_draw("modal_cwd", s.modal.cwd_in, {x = mx + 16, y = y, w = mw - 32, h = lh + 12}, {
                focused = s.modal.field == 2,
                placeholder = s.modal.mode == "add_host" and "user@host" or "/path/to/project",
            })
            if h2.clicked then s.modal.field = 2 end
            y = y + lh + 22
        end
        local cancel_b = T.button("modal_cancel", {x = mx + mw - 176, y = my + mh - lh - 22, w = 74, h = lh + 10}, "Cancel", {
            bg = th.hover_bg,
        })
        local ok_lbl = s.modal.mode == "add_host" and "Connect"
            or (s.modal.mode == "new" and "Create" or "Save")
        local ok_b = T.button("modal_ok", {x = mx + mw - 94, y = my + mh - lh - 22, w = 78, h = lh + 10},
            ok_lbl, {
                bg = th.accent_dim, fg = th.accent,
            })
        if cancel_b.clicked then s.modal = nil end
        if ok_b.clicked then
            local m = s.modal
            local name = (m.name_in.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
            if name == "" then name = m.mode == "add_host" and "remote" or "Space" end
            if m.mode == "add_host" then
                local ssh = (m.cwd_in.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
                if side2.hosts and ssh ~= "" then
                    ui.load("hosts.lua").edit(name, {id = name, label = name, ssh = ssh, auto_connect = true})
                end
            elseif m.mode == "new" then
                local cwd = (m.cwd_in.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
                local sid = spaces.create(name, cwd, {}, "")
                spaces.select(sid)
                local st = spaces.state()
                for _, sp in ipairs(st.spaces or {}) do
                    if sp.id == sid then templates.spawn_tab("dev-split", sp); break end
                end
            elseif m.mode == "rename" and m.space then
                spaces.update(m.space.id, {
                    name = name,
                    cwd = m.space.cwd,
                    active_tab_id = m.space.active_tab_id,
                    labels = m.space.labels,
                    meta = m.space.meta,
                })
            end
            s.modal = nil
        end
    end,
}
