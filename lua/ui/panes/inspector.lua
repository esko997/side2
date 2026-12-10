local ui = side2.ui
local T = ui.load("toolkit.lua")

return {
    init = function(s)
        s.open = false
        s.pinned_pane = nil
        s.pinned_path = nil
        s.pinned_hit = nil
    end,

    toggle = function(s)
        s.open = not s.open
    end,

    on_event = function(s, ev)
        if not s.open then return false end
        if ev.kind == "key" and ev.key == "Escape" then
            s.open = false
            return true
        end
        return false
    end,

    draw = function(s, d, r)
        if not s.open then return end
        local th = T.theme
        local _, lh = d.measure_text("M")
        local info = (ui.inspect_info and ui.inspect_info()) or {}
        if info.hovered_pane then
            s.pinned_pane = info.hovered_pane
            s.pinned_path = info.hovered_path
            s.pinned_hit = info.hovered_hit
        end

        local w = math.min(440, r.w - 24)
        local errs = info.errors or {}
        local h = lh * 6 + 86 + (#errs > 0 and (lh + 12) or 0)
        local x = math.max(r.x + 8, r.x + r.w - w - 14)
        local y = math.max(r.y + 8, r.y + r.h - h - 14)

        d.shadow(x, y, w, h, 8, 14, 0x000000aa)
        T.panel({x = x, y = y, w = w, h = h}, {bg = 0x121922f2, border = 0x5bc0beff, radius = 8})

        d.text(x + 12, y + 8, "Live UI Inspector  (Ctrl+Shift+I)", 0x70d4b4ff)
        if T.button("insp_close", {x = x + w - 30, y = y + 5, w = 22, h = 22}, "✕", {fg = th.muted}).clicked then
            s.open = false
            return
        end
        d.rect(x + 1, y + lh + 14, w - 2, 1, th.divider)

        local cy = y + lh + 20
        local function kv(label, val, col)
            d.text(x + 12, cy, label, th.muted)
            d.text(x + 92, cy, T.truncate(tostring(val or "—"), w - 104), col or th.text)
            cy = cy + lh + 4
        end

        kv("Pane", s.pinned_pane or "—", 0x89c4f4ff)
        kv("Source", s.pinned_path or "—", th.text)
        kv("Hit ID", s.pinned_hit or "—", th.muted)
        local lk = info.last_key
        local key_str = lk and (("%s  ->  %s (%s)"):format(lk.chord or "?", lk.command or "?", lk.when or "")) or "—"
        kv("Last Key", key_str, lk and lk.handled and 0x70d4b4ff or th.muted)
        kv("Cursor", ("%d, %d  ·  focus: %s"):format(info.mouse_x or 0, info.mouse_y or 0, side2.state.focus()), th.muted)

        if #errs > 0 then
            kv("Lua Err", errs[1].name .. ": " .. errs[1].error, 0xf27d72ff)
        end

        local open_path = (#errs > 0 and errs[1].path) or s.pinned_path
        local btn_y = y + h - lh - 16
        if open_path and open_path ~= "" then
            if T.button("insp_open_src", {x = x + 12, y = btn_y, w = 136, h = lh + 8}, "Open Lua Source", {
                bg = 0x20323eff, fg = 0x70d4b4ff,
            }).clicked then
                pcall(side2.editor.jump, open_path, 1, 1)
                s.open = false
                return
            end
        end
        if T.button("insp_reload", {x = x + 156, y = btn_y, w = 104, h = lh + 8}, "Reload UI", {
            bg = 0x1e2833ff, fg = th.text,
        }).clicked then
            pcall(side2.ui.reload)
        end
    end,
}
