local ui, d = side2.ui, side2.draw
local nav = ui.load("navigation.lua")
local W = ui.load("pane_windows.lua")
local T = ui.load("toolkit.lua")
local M = {}

function M.toggle(s)
    if s.zoomed then
        s.zoomed, s.zoom_tab, s.zoom_body, s.zoom_content = false, nil, nil, nil
        s.zoom_prefix = nil
        return true
    end
    local _, _, tab = nav.active()
    if not tab or not nav.current_leaf(tab) then return false end
    s.zoomed, s.zoom_tab, s.zoom_host = true, tab.id, side2.state.info().host
    return true
end

function M.register(s)
    side2.commands.register("pane.zoom_toggle", {
        title = "Zoom or Restore Pane", category = "Panes", shortcut = "Ctrl+Shift+Z",
        chords = {"Space f z", "Alt+Space z"}, run = function() return M.toggle(s) end,
    })
end

-- Render this instead of the normal interactive tree while zoomed. The
-- backdrop shows the split geometry without mounting duplicate native views.
-- Both floating views call draw_leaf_fn(tab, leaf_idx, rect, space, summaries).
function M.draw_zoom_overlay(s, ws, sp, tab, i, content_r, draw_leaf_fn)
    if not s.zoomed then return false end
    if not tab or not tab.nodes[i] or tab.nodes[i].is_split or
        (s.zoom_tab and (s.zoom_tab ~= tab.id or s.zoom_host ~= side2.state.info().host)) then
        M.toggle(s)
        return false
    end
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
    d.text(x + 10, y + 5, T.truncate(W.leaf_title(tab, i), w - hw - 30), th.ink)
    d.text(x + w - hw - 10, y + 5, T.truncate(hint, hw), th.muted)
    d.push_clip(body.x, body.y, body.w, body.h)
    draw_leaf_fn(tab, i, body, sp)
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
    if not s.zoomed then return false end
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
        return T.inside(s.zoom_content, ev.x, ev.y) and not T.inside(s.zoom_body, ev.x, ev.y)
    end
    return false
end

return M
