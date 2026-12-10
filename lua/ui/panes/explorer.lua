local ui = side2.ui
local T = ui.load("toolkit.lua")

local function load_dir(cache, dir)
    if not cache[dir] then
        cache[dir] = side2.fs.list(dir) or {}
    end
    return cache[dir]
end

local function build_rows(root_dir, expanded, cache, out, depth)
    if depth > 6 or #out > 400 then return end
    local entries = load_dir(cache, root_dir)
    for _, e in ipairs(entries) do
        out[#out + 1] = {
            name = e.name,
            path = e.path,
            is_dir = e.is_dir,
            depth = depth,
            open = expanded[e.path] and true or false,
        }
        if e.is_dir and expanded[e.path] then
            build_rows(e.path, expanded, cache, out, depth + 1)
        end
    end
end

return {
    init = function(s)
        s.root = ""
        s.expanded = {}
        s.cache = {}
        s.scroll = 0
        s.content_h = 0
    end,

    refresh = function(s)
        s.cache = {}
    end,

    on_event = function(s, ev)
        if s.list_rect and T.scroll_wheel(s, s.list_rect, s.content_h, ev) then
            return true
        end
        return false
    end,

    draw = function(s, d, r)
        local th = T.theme
        local _, lh = d.measure_text("M")
        d.rect(r.x, r.y, r.w, r.h, 0x131920ff)
        d.rect(r.x + r.w - 1, r.y, 1, r.h, th.divider)

        local ws = side2.spaces.state()
        local cwd = ui.cwd and ui.cwd() or "."
        for _, sp in ipairs(ws.spaces or {}) do
            if sp.id == ws.active_space_id and sp.cwd and sp.cwd ~= "" then
                cwd = sp.cwd
                break
            end
        end
        if cwd ~= s.root then
            s.root = cwd
            s.expanded = {}
            s.cache = {}
            s.scroll = 0
        end

        local header_h = lh + 16
        d.rect(r.x, r.y, r.w - 1, header_h, th.rail_bg)
        d.rect(r.x, r.y + header_h - 1, r.w - 1, 1, th.divider)
        local title = T.truncate(cwd:match("[^/]+$") or cwd, r.w - 50)
        d.text(r.x + 10, r.y + math.floor((header_h - lh) / 2), title, th.muted)
        local ref = T.button("exp_refresh", {x = r.x + r.w - 30, y = r.y + 4, w = 22, h = header_h - 8}, "↻", {
            fg = th.muted,
        })
        if ref.clicked then s.cache = {} end

        local rows = {}
        build_rows(cwd, s.expanded, s.cache, rows, 0)

        local row_h = lh + 6
        local list_r = {x = r.x, y = r.y + header_h, w = r.w - 1, h = math.max(1, r.h - header_h)}
        s.list_rect = list_r
        s.content_h = #rows * row_h + 10

        local active_path = side2.state.info().path or ""
        T.scroll_area("exp_scroll", s, list_r, s.content_h, function(scroll)
            local first = math.max(1, math.floor(scroll / row_h))
            local last = math.min(#rows, first + math.ceil(list_r.h / row_h) + 2)
            for i = first, last do
                local item = rows[i]
                local y = list_r.y + 4 + (i - 1) * row_h - scroll
                local hit = ui.hit("exp_" .. i, list_r.x + 4, y, list_r.w - 8, row_h)
                if hit.hovered and ui.set_cursor then ui.set_cursor("pointer") end
                local is_active = not item.is_dir and item.path == active_path
                if is_active then
                    d.rect(list_r.x + 4, y, list_r.w - 8, row_h, th.active_bg, 4)
                elseif hit.hovered then
                    d.rect(list_r.x + 4, y, list_r.w - 8, row_h, th.hover_bg, 4)
                end
                local ix = list_r.x + 10 + item.depth * 14
                local prefix = item.is_dir and (item.open and "▾ " or "▸ ") or "  "
                local label = T.truncate(prefix .. item.name, math.max(20, list_r.w - (ix - list_r.x) - 10))
                d.text(ix, y + 3, label, item.is_dir and th.accent or (is_active and th.ink or 0xc4d0d8ff))
                if hit.clicked then
                    if item.is_dir then
                        s.expanded[item.path] = not s.expanded[item.path]
                    else
                        side2.editor.open(item.path)
                        side2.state.focus("editor")
                        if s.on_open_file then s.on_open_file(item.path) end
                    end
                end
            end
        end)
    end,
}
