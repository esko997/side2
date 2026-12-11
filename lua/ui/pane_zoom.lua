local ui, d = side2.ui, side2.draw
local nav = ui.load("navigation.lua")
local Tpl = ui.load("templates.lua")
local W = ui.load("pane_windows.lua")
local T = ui.load("toolkit.lua")
local M = {}

local function host_id(host)
    if host then return tostring(host) end
    local info = side2.state and side2.state.info and side2.state.info()
    return tostring((info and info.host) or "local")
end

local function tab_key(tab, host)
    if not tab or not tab.id then return nil end
    return host_id(host) .. ":" .. tostring(tab.id)
end

local function resolve_leaf(tab, entry)
    if not tab or not tab.nodes or not entry then return nil end
    local idx = entry.leaf
    local node = idx and tab.nodes[idx]
    if node and not node.is_split then
        if not entry.entity or Tpl.entity_key(node) == entry.entity then
            return idx
        end
    end
    if entry.entity then
        for _, j in ipairs(nav.leaves(tab)) do
            if Tpl.entity_key(tab.nodes[j]) == entry.entity then
                entry.leaf = j
                return j
            end
        end
    end
    return nil
end

function M.is_zoomed(s, tab, host)
    local tabs = s.zoomed_tabs
    if not tabs then return false, nil end
    if not tab then
        local _, _, active_tab = nav.active()
        tab = active_tab
    end
    local key = tab_key(tab, host)
    if not key then return false, nil end
    local entry = tabs[key]
    if not entry then return false, nil end
    local leaf = resolve_leaf(tab, entry)
    if not leaf then
        tabs[key] = nil
        return false, nil
    end
    return true, leaf
end

function M.sync(s, tab, host)
    local z, leaf = M.is_zoomed(s, tab, host)
    s.zoomed = z
    if not z then
        s.zoom_body, s.zoom_content, s.zoom_prefix = nil, nil, nil
    end
    return z, leaf
end

function M.toggle(s)
    local _, _, tab = nav.active()
    if not tab then
        s.zoomed, s.zoom_body, s.zoom_content, s.zoom_prefix = false, nil, nil, nil
        return false
    end
    s.zoomed_tabs = s.zoomed_tabs or {}
    local key = tab_key(tab)
    if s.zoomed_tabs[key] then
        s.zoomed_tabs[key] = nil
        s.zoomed, s.zoom_body, s.zoom_content, s.zoom_prefix = false, nil, nil, nil
        return true
    end
    local leaf = nav.current_leaf(tab)
    if not leaf or not tab.nodes or not tab.nodes[leaf] or tab.nodes[leaf].is_split then
        return false
    end
    s.zoomed_tabs[key] = {leaf = leaf, entity = Tpl.entity_key(tab.nodes[leaf])}
    s.zoomed = true
    return true
end

function M.register(s)
    side2.commands.register("pane.zoom_toggle", {
        title = "Zoom or Restore Pane", category = "Panes", shortcut = "Ctrl+Shift+Z",
        chords = {"Space f z", "Alt+Space z"}, run = function() return M.toggle(s) end,
    })
end

-- Render this instead of the normal interactive tree while the active tab is
-- zoomed. Zoom state persists per (host, tab), so navigating to another space
-- or tab shows it normally and returning restores the zoomed pane.
-- Both floating views call draw_leaf_fn(tab, leaf_idx, rect, space, summaries).
function M.draw_zoom_overlay(s, ws, sp, tab, i, content_r, draw_leaf_fn)
    local is_z, z_leaf = M.sync(s, tab)
    if not is_z or not z_leaf then return false end
    local leaf_idx = z_leaf
    local th, r = T.theme, content_r
    for j, box in pairs(nav.leaf_rects(tab, r)) do
        d.rect(box.x, box.y, box.w, box.h, tab.nodes[j].kind == "editor" and th.editor_bg or th.terminal_bg)
    end
    d.rect(r.x, r.y, r.w, r.h, th.overlay)
    local mx, my = math.floor(r.w * 0.05), math.floor(r.h * 0.05)
    local x, y, w, h = r.x + mx, r.y + my, r.w - mx * 2, r.h - my * 2
    local _, line = d.measure_text("M")
    local header = math.min(line + 12, math.max(0, h - 4))
    local body = {x = x + 2, y = y + header + 1, w = math.max(1, w - 4), h = math.max(1, h - header - 3)}
    s.zoom_body, s.zoom_content = body, r
    d.push_clip(r.x, r.y, r.w, r.h)
    d.shadow(x, y, w, h, 9, 16, th.shadow)
    d.border(x, y, w, h, th.header_bg, 9, 1, th.accent)
    local hint = "Zoomed · Esc / Space f z to restore"
    local hw = math.min(d.measure_text(hint), w * 0.66)
    d.text(x + 10, y + 5, T.truncate(W.leaf_title(tab, leaf_idx), w - hw - 30), th.ink)
    d.text(x + w - hw - 10, y + 5, T.truncate(hint, hw), th.muted)
    d.push_clip(body.x, body.y, body.w, body.h)
    draw_leaf_fn(tab, leaf_idx, body, sp)
    d.pop_clip()
    d.pop_clip()
    return true
end

function M.on_event(s, ev)
    if s.zoom_swallow then
        s.zoom_swallow = nil
        if ev.kind == "text" and (ev.key or ""):lower() == "z" then return true end
    end
    local k = ev.key
    if ev.kind == "key" and ev.ctrl and ev.shift and not ev.alt and not ev.super and k == "Z"
        and side2.commands.get("pane.zoom_toggle").shortcut == "Ctrl+Shift+Z" then
        return M.toggle(s)
    end
    if not M.sync(s) then return false end
    -- A held Space leader can restore even from a text input or terminal TUI,
    -- except while the user is actively recording a keybind in Settings.
    local st = ui.state("settings")
    if st and st.open and st.capturing_cmd then return false end
    if s.zoom_prefix and ev.kind == "key" then
        s.zoom_prefix = nil
        if k == "Z" and not (ev.ctrl or ev.shift or ev.alt or ev.super) then
            s.zoom_swallow = true
            return M.toggle(s)
        end
    end
    if ev.kind == "space_hold_allowed" or ev.kind == "space_chord_probe" or ev.kind == "space_chord" then
        if nav.modal_open() then
            if ev.kind == "space_hold_allowed" then return true end
            if k == "F" and not (ev.alt or ev.ctrl or ev.shift or ev.super) then
                if ev.kind == "space_chord" then s.zoom_prefix = true end
                return true
            end
        end
        return false
    end
    if ev.kind == "key" and k == "Escape" and not (ev.ctrl or ev.shift or ev.alt or ev.super) then
        if nav.modal_open() or side2.keys.is_pending() then return false end
        local info, km = side2.state.info(), ui.state("keymap")
        if info.focus == "editor" and km and (km.mode ~= "NORMAL" or km.pending or km.op or km.find_op
            or km.hover or km.completions or (km.count_buf or "") ~= "") then return false end
        if info.focus == "terminal" and (s.terminal_modal or info.active_screen == 1) then return false end
        return M.toggle(s)
    end
    if ev.kind == "down" or ev.kind == "up" or ev.kind == "wheel" or ev.kind == "move" then
        return s.zoom_content and s.zoom_body
            and T.inside(s.zoom_content, ev.x, ev.y) and not T.inside(s.zoom_body, ev.x, ev.y)
    end
    return false
end

return M
