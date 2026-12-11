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

function M.pop_out(s)
    local _, _, tab = nav.active()
    local i = W.current_leaf(tab)
    local key = i and templates.entity_key(tab.nodes[i])
    if not key then return false end
    local id = win.open({role = role_for(key, api.info().host or "local"),
        title = W.leaf_title(tab, i), width = 960, height = 680})
    if id then
        s.popouts = s.popouts or {}
        s.popouts[id] = {origin = tab.id, leaf = i}
    end
    return id
end

function M.dock_back(id)
    local desc = describe(id)
    if not desc then return false end
    local key, host = role_target(desc.role)
    if not key then return false end
    if host == (api.info().host or "local") and not W.dock_entity(key) then return false end
    -- Docking the last remaining OS window must leave a workspace on screen.
    local workspace
    for _, other in ipairs(win.list()) do
        if other ~= id and not role_target(win.describe(other).role) then workspace = other; break end
    end
    if not workspace then win.open({role = "workspace", title = "SIDE2 · Workspace"}) end
    win.close(id)
    return true
end

function M.on_windows(s)
    if not s.popouts then return end
    local alive = {}
    for _, id in ipairs(win.list()) do alive[id] = true end
    for id in pairs(s.popouts) do if not alive[id] then s.popouts[id] = nil end end
end

function M.register(s)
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
    local view = s.popouts[id] or {}
    s.popouts[id] = view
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
