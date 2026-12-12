local ui, api, win = side2.ui, side2.state, side2.window
local W, T = ui.load("pane_windows.lua"), ui.load("toolkit.lua")
local nav, templates = ui.load("navigation.lua"), ui.load("templates.lua")
local M = {}

-- Roles survive window-layout persistence. IDs on different daemons may alias.
local function role_for(key, host)
    return "pane:" .. key .. (host ~= "local" and ("@" .. host) or "")
end

local function role_target(role)
    local payload = role:match("^pane:(.+)$")
    if not payload then return end
    local key, host = payload:match("^([^@]+)@(.+)$")
    return key or payload, host or "local"
end

local function describe(id)
    if not id then return end
    local ok, desc = pcall(win.describe, id)
    if ok then return desc end
end

local registered_state
local config_file = "windows.lua"

local function new_view(desc, origin, leaf)
    local key, host = role_target(desc.role)
    return {role = desc.role, title = desc.title, host = host, key = key,
        width = desc.width, height = desc.height, origin = origin, leaf = leaf}
end

local function save(s)
    -- Pending offline hosts still belong to the saved layout. An unrelated
    -- local resize must not erase them before their next connection.
    local by_role = {}
    for role, view in pairs(s.pending_popouts or {}) do by_role[role] = view end
    for _, id in ipairs(win.list()) do
        local desc = describe(id)
        if desc and role_target(desc.role) then
            local view = s.popouts and s.popouts[id]
            by_role[desc.role] = view or by_role[desc.role] or new_view(desc)
        end
    end
    local rows = {}
    for _, v in pairs(by_role) do
        rows[#rows + 1] = ("  { role = %q, title = %q, host = %q, key = %q, width = %d, height = %d, " ..
            "origin_tab_id = %s, origin_leaf = %s },"):format(v.role, v.title, v.host, v.key,
            v.width, v.height, tostring(v.origin), tostring(v.leaf))
    end
    table.sort(rows)
    side2.system.config_write(config_file, "return {\n" .. table.concat(rows, "\n") .. "\n}\n")
end

local function schedule_save(s)
    if os.getenv("SIDE2_NO_USER_CONFIG") or not side2.system.config_write then return end
    if not ui.after then save(s); return end
    -- One outstanding timer even during a long resize drag.
    s.popout_save_version = (s.popout_save_version or 0) + 1
    if s.popout_save_timer then return end
    local function arm()
        local version = s.popout_save_version
        s.popout_save_timer = true
        ui.after(250, function()
            if version ~= s.popout_save_version then arm(); return end
            s.popout_save_timer = nil
            save(s)
        end)
    end
    arm()
end

local function open_view(s, view)
    local id = win.open(view)
    if id then
        s.popouts = s.popouts or {}
        s.popouts[id] = view
    end
    return id
end

function M.pop_out(s)
    registered_state = s
    local _, _, tab = nav.active()
    local i = W.current_leaf(tab)
    local key = i and templates.entity_key(tab.nodes[i])
    if not key then return false end
    local host = api.info().host or "local"
    local role = role_for(key, host)
    local id = open_view(s, new_view({role = role, title = W.leaf_title(tab, i),
        width = 960, height = 680}, tab.id, i))
    if id then
        if s.pending_popouts then s.pending_popouts[role] = nil end
        schedule_save(s)
    end
    return id
end

local function ensure_workspace()
    for _, other in ipairs(win.list()) do
        if not role_target(win.describe(other).role) then return end
    end
    win.open({role = "workspace", title = "SIDE2 · Workspace"})
end

function M.dock_back(id)
    local desc = describe(id)
    if not desc then return false end
    local key, host = role_target(desc.role)
    if not key then return false end
    if host == (api.info().host or "local") and not W.dock_entity(key) then return false end
    ensure_workspace()
    win.close(id)
    if registered_state then
        if registered_state.popouts then registered_state.popouts[id] = nil end
        schedule_save(registered_state)
    end
    return true
end

function M.on_windows(s)
    if not s.popouts then return end
    local alive, changed = {}, false
    for _, id in ipairs(win.list()) do alive[id] = true end
    for id in pairs(s.popouts) do
        if not alive[id] then s.popouts[id], changed = nil, true end
    end
    if changed then schedule_save(s) end
end

function M.close_all_popouts(s)
    local ids = win.list()
    s.pending_popouts = {}
    local kept_workspace = false
    for _, id in ipairs(ids) do
        if role_target(win.describe(id).role) then
            if not kept_workspace then ensure_workspace(); kept_workspace = true end
            win.close(id)
            if s.popouts then s.popouts[id] = nil end
        end
    end
    schedule_save(s)
    return true
end

local function positive_int(n)
    return type(n) == "number" and n > 0 and n < math.huge and n == math.floor(n)
end

local function saved_view(row)
    if type(row) ~= "table" or type(row.role) ~= "string" then return end
    local key, host = role_target(row.role)
    if not key or key ~= row.key or host ~= row.host or type(row.title) ~= "string"
        or not positive_int(row.width) or not positive_int(row.height)
        or row.width > 32768 or row.height > 32768 then return end
    return new_view(row, positive_int(row.origin_tab_id) and row.origin_tab_id or nil,
        positive_int(row.origin_leaf) and row.origin_leaf or nil)
end

-- Current-host inventories contain detached entities too. Other hosts expose
-- terminal status directly. BufferList is active-host-only, so query it once
-- per host and immediately restore the original selection, even on RPC error.
local function has_entity(view, host, active, cache)
    if view.host ~= active and (not host or host.status ~= "connected") then return nil end
    local kind, value = view.key:match("^(%a+)%.(.+)$")
    if kind == "pane" then return templates.is_tool({kind = "pane", pane_name = value}) == true end
    local id = tonumber(value)
    if not positive_int(id) then return false end
    if kind == "terminal" and view.host ~= active then
        if not host.statuses then return nil end
        local status = host.statuses[id]
        return status ~= nil and status.alive == true
    end
    if kind ~= "terminal" and kind ~= "editor" then return false end
    local index = cache[kind]
    if not index then
        local switched = view.host ~= active
        if switched and not side2.hosts.select(view.host) then return nil end
        local ok, list = pcall(kind == "editor" and api.buffers or api.summaries)
        if switched then side2.hosts.select(active) end
        if not ok or type(list) ~= "table" then return nil end
        index = {}
        for _, item in ipairs(list) do
            if kind == "editor" then
                local bid = type(item) == "table" and (item.buffer_id or item.id) or item
                if type(bid) == "number" then index[bid] = true end
            elseif item.alive then index[item.id] = true end
        end
        cache[kind] = index
    end
    return index[id] == true
end

local function restore_pending(s, retries)
    if not next(s.pending_popouts) then return end
    local hosts, inventories, open = {}, {}, {}
    local active = api.info().host or "local"
    for _, h in ipairs(side2.hosts and side2.hosts.all_spaces and side2.hosts.all_spaces() or {}) do hosts[h.id] = h end
    for _, id in ipairs(win.list()) do open[win.describe(id).role] = id end
    local changed = false
    for role, view in pairs(s.pending_popouts) do
        if open[role] then
            -- Legacy workspace layouts may have already opened this role.
            local current = s.popouts[open[role]]
            if current then
                current.origin, current.leaf = view.origin, view.leaf
            else
                s.popouts[open[role]] = new_view(win.describe(open[role]), view.origin, view.leaf)
            end
            s.pending_popouts[role] = nil
        else
            inventories[view.host] = inventories[view.host] or {}
            local exists = has_entity(view, hosts[view.host], active, inventories[view.host])
            if exists == false or (exists and open_view(s, view)) then
                s.pending_popouts[role] = nil
                changed = true
            end
        end
    end
    if changed then schedule_save(s) end
    if next(s.pending_popouts) and retries > 0 and ui.after then
        s.popout_retry_scheduled = true
        ui.after(500, function()
            s.popout_retry_scheduled = nil
            restore_pending(s, retries - 1)
        end)
    end
end

function M.restore_saved(s)
    registered_state = s
    if os.getenv("SIDE2_NO_USER_CONFIG") or s.popouts_restored or not side2.system.config_read then return end
    s.popouts_restored = true
    s.pending_popouts, s.popouts = {}, s.popouts or {}
    local src = side2.system.config_read(config_file)
    if not src then return end
    local chunk = load(src, "@windows.lua", "t", {})
    if not chunk then return end
    local ok, rows = pcall(chunk)
    if not ok or type(rows) ~= "table" then return end
    for _, row in ipairs(rows) do
        local view = saved_view(row)
        if view then s.pending_popouts[view.role] = view end
    end
    restore_pending(s, 8)
end

function M.register(s)
    registered_state = s
    side2.commands.register("pane.restore_popouts", {title = "Restore Saved Pop-Out Windows", category = "Panes",
        run = function()
            if s.popouts_restored and not s.popout_retry_scheduled then
                restore_pending(s, 8) -- an offline host may have come back since startup
            else
                M.restore_saved(s)
            end
        end})
    side2.commands.register("pane.close_all_popouts", {title = "Close All Pop-Out Windows", category = "Panes",
        run = function() return M.close_all_popouts(s) end})
    side2.commands.register("pane.pop_out", {title = "Pop Out Pane", category = "Panes",
        shortcut = "Alt+Space p o", chords = {"Space f o"}, run = function() return M.pop_out(s) end})
    side2.commands.register("pane.dock_back", {title = "Dock Pane Window", category = "Panes",
        run = function(ctx) return M.dock_back(type(ctx) == "number" and ctx or s.pane_event_window) end})
end

local function detached(key, summaries)
    local kind, value = key:match("^(%a+)%.(.+)$")
    local node = {kind = kind, is_split = false}
    if kind == "terminal" then
        node.session_id = tonumber(value)
        if not summaries[node.session_id] then return end
    elseif kind == "editor" then
        node.buffer_id = tonumber(value)
        local found = false
        for _, id in ipairs(api.buffers()) do if id == node.buffer_id then found = true; break end end
        if not found then return end
    elseif kind == "pane" then
        node.pane_name = value
        if not templates.is_tool(node) then return end
    else
        return
    end
    return node
end

local function resolve(view, key, ws, summaries)
    -- Prefer the originating slot when multiple tabs contain the same entity.
    local first, origin
    for _, tab in ipairs(ws.tabs) do
        if tab.id == view.origin and templates.entity_key(tab.nodes[view.leaf]) == key then
            origin = {tab = tab, i = view.leaf}
            break
        end
        for _, i in ipairs(nav.leaves(tab)) do
            if templates.entity_key(tab.nodes[i]) == key then
                first = first or {tab = tab, i = i}
                break
            end
        end
    end
    local found = origin or first
    if found then return found.tab.nodes[found.i], found.tab.space_id end
    return detached(key, summaries), ws.active_space_id
end

-- A popout is another view of the entity. A virtual single-leaf tab keeps
-- pointer events in its own window and prevents accidental layout mutations.
function M.draw_popout_window(s, id, w, h, ws, summaries, draw_leaf_fn)
    local desc = describe(id)
    if not desc then return false end
    local key, host = role_target(desc.role)
    if not key then return false end
    s.popouts = s.popouts or {}
    local view = s.popouts[id] or new_view(desc)
    s.popouts[id] = view
    -- Draw dimensions include UI scaling. SDL window options use the logical
    -- OS size returned by describe(), which round-trips across scale changes.
    local width, height = desc.width or w, desc.height or h
    if view.width ~= width or view.height ~= height then
        view.width, view.height = width, height
        schedule_save(s)
    end
    local d, th = side2.draw, T.theme
    local _, line = d.measure_text("M")
    local header = math.min(h, line + 16)
    d.rect(0, 0, w, h, th.terminal_bg)
    d.rect(0, 0, w, header, th.header_bg)
    local bw = d.measure_text("Dock Back") + 20
    d.text(10, 7, T.truncate(desc.title, w - bw - 34), th.ink)
    if T.button("dock_back", {x = math.max(0, w - bw - 6), y = 3, w = bw, h = header - 6},
        "Dock Back", {border = th.panel_border}).clicked then
        M.dock_back(id)
        return true
    end
    local body = {x = 0, y = header, w = w, h = math.max(0, h - header)}
    view.host, view.body = host, body
    if (api.info().host or "local") ~= host then
        view.node, view.rev = nil, nil
        d.text(10, header + 8, "Pane belongs to host " .. host, th.muted)
        return true
    end
    if view.rev ~= ws.rev or view.key ~= key then
        local n, space_id = resolve(view, key, ws, summaries)
        view.node, view.space_id = n and templates.copy_nodes({n})[1], space_id
        if view.node then view.node.keep = nil end -- recovery cards edit real tab layouts
        view.rev, view.key = ws.rev, key
    end
    if not view.node then
        d.text(10, header + 8, "Pane is unavailable", th.muted)
        return true
    end
    local sp
    for _, space in ipairs(ws.spaces) do if space.id == view.space_id then sp = space; break end end
    local tab = {id = -id, popout = id, active_leaf = 1, space_id = view.space_id,
        title = desc.title, nodes = {view.node}}
    if body.h > 0 then
        d.push_clip(body.x, body.y, body.w, body.h)
        draw_leaf_fn(tab, 1, body, sp, summaries)
        d.pop_clip()
    end
    return true
end

-- Attach on input, never on repaint. Drawing another OS window must not
-- redirect typing. Restore the primary tab attachment when input returns.
function M.on_event(s, ev)
    local id = ev.window
    s.pane_event_window = id
    local view = s.popouts and s.popouts[id]
    local typing = ev.kind == "key" or ev.kind == "text"
    if not view then
        if s.popout_input and (typing or ev.kind == "down") then
            local _, _, tab = nav.active()
            if tab then nav.focus_tab(tab) end
            s.last_active_buf, s.popout_input = api.info().buffer, nil
        end
        return false
    end
    if not typing and (ev.kind ~= "down" or not T.inside(view.body, ev.x, ev.y)) then return false end
    local info, n = api.info(), view.node
    if not n or view.host ~= (info.host or "local") then return true end
    s.popout_input = id
    if n.kind == "editor" then
        if info.buffer ~= n.buffer_id then
            local ok, bid = pcall(api.buffer, n.buffer_id)
            if not ok or bid ~= n.buffer_id then return true end
        end
        s.last_active_buf = n.buffer_id
        if info.focus ~= "editor" then api.focus("editor") end
    else
        if not templates.is_tool(n) and info.session ~= n.session_id then
            local ok, sid = pcall(api.terminal, n.session_id)
            if not ok or sid ~= n.session_id then return true end
        end
        if info.focus ~= "terminal" then api.focus("terminal") end
    end
    return false
end

return M
