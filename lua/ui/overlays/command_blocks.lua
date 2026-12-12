-- OSC-133 command block overlays for terminal panes.
--
-- terminal_links.lua calls M.draw from its own mount, so init.lua needs no
-- change. Pure helpers (layout, command_text, output_text, scroll_target) take
-- plain tables so tests can run them under bare LuaJIT.
--
-- Data limits of the current bindings, handled here rather than papered over:
--  * side2.terminal.blocks() gives command_row_hint only for rows in the live
--    grid (-1 once a prompt scrolls into history), and no absolute line.
--  * Lua has no terminal scroll binding. prev/next compute the target and use
--    side2.terminal.scroll_to(sid, offset) or side2.terminal.scroll(sid, delta)
--    when a build provides one; otherwise they show a notice.
--  * Blocks carry no timestamps. A duration appears only when a block has
--    start_ms/end_ms (or started_ms/ended_ms) fields.
local M = {}

local SHARED = side2._terminal_overlays or {states = {}}
side2._terminal_overlays = SHARED
SHARED.states = SHARED.states or {}
M.shared = SHARED

local FALLBACK = {divider = 0x29333cff, accent = 0x94dec3ff, running = 0x77d69aff,
    exited = 0xd87676ff, muted = 0x8c9ca8ff, panel_bg = 0x1c232bff,
    chip_bg = 0x1a222cff, text = 0xe5ecf0ff, hover_bg = 0x222c35ff, unread = 0x6ab7ffff}

function M.theme()
    local th = side2._ui_theme
    if not th or not th.accent then
        local ok, T = pcall(function() return side2.ui.load("toolkit.lua") end)
        th = ok and T and T.theme or nil
    end
    return setmetatable({}, {__index = function(_, k)
        return (th and th[k]) or FALLBACK[k]
    end})
end

-- Replace the alpha byte of an RGBA colour (arithmetic: LuaJIT has no `&`).
function M.alpha(color, a)
    return color - (color % 256) + a
end

function M.enabled()
    return not (side2._settings and side2._settings.terminal_overlays == false)
end

function M.now()
    return (side2.system and side2.system.now_ms and side2.system.now_ms()) or os.time() * 1000
end

function M.notify(sid, text, ms)
    SHARED.notice = {sid = sid, text = text, until_ms = M.now() + (ms or 2500)}
    -- Repaint once more after expiry so the toast disappears without input.
    if side2.ui and side2.ui.after then pcall(side2.ui.after, (ms or 2500) + 50, function() end) end
end

---------------------------------------------------------------------------
-- Pure helpers
---------------------------------------------------------------------------

function M.format_duration(ms)
    if not ms or ms < 0 then return nil end
    if ms < 1000 then return ("%dms"):format(ms) end
    if ms < 60000 then return ("%.1fs"):format(ms / 1000) end
    local s = math.floor(ms / 1000)
    if s < 3600 then return ("%dm%02ds"):format(math.floor(s / 60), s % 60) end
    return ("%dh%02dm"):format(math.floor(s / 3600), math.floor(s % 3600 / 60))
end

function M.duration(b)
    local a = b.start_ms or b.started_ms
    local z = b.end_ms or b.ended_ms
    if a and z and z >= a then return z - a end
    return nil
end

function M.badge_text(b)
    if not (b.complete and b.has_exit_code) then return nil end
    local text = b.exit_code == 0 and "✓" or tostring(b.exit_code)
    local dur = M.format_duration(M.duration(b))
    if dur then text = text .. " " .. dur end
    return text, b.exit_code == 0
end

-- Geometry for every block whose command row is on screen.
-- o = {x, y, w, h, line, scroll, measure(text) -> width}
function M.layout(blocks, o)
    local out = {}
    local rows = math.floor(o.h / o.line)
    local measure = o.measure or function(t) return #t * 7 end
    for i, b in ipairs(blocks or {}) do
        local hint = b.command_row_hint or -1
        if hint >= 0 then
            local row = hint + (o.scroll or 0)
            if row >= 0 and row < rows then
                local y = o.y + row * o.line
                local item = {index = i, block = b, row = row, y = y}
                if row > 0 then
                    item.divider = {x1 = o.x, x2 = o.x + o.w, y = y}
                end
                local text, ok = M.badge_text(b)
                if text then
                    local w = measure(text) + 12
                    item.badge = {x = o.x + o.w - w, y = y, w = w, h = o.line, text = text, ok = ok}
                end
                local gutter_w = math.min(o.w, math.max(160, math.floor(o.w * 0.3)))
                item.gutter = {x = o.x + o.w - gutter_w, y = y, w = gutter_w, h = o.line}
                out[#out + 1] = item
            end
        end
    end
    return out
end

-- Strip a shell prompt from the command row. OSC-133 B (command start column)
-- is not exposed, so recognise the usual prompt terminators instead.
function M.command_text(row_text)
    local t = (row_text or ""):gsub("%s+$", "")
    for _, mark in ipairs({"❯", "λ", "»", "➜", "→"}) do
        local _, e = t:find(mark .. " ", 1, true)
        if e then return (t:sub(e + 1):gsub("^%s+", "")) end
    end
    local cmd = t:match("^[^%$#%%>]-[%$#%%>]%s+(.*)$")
    return ((cmd or t):gsub("^%s+", ""))
end

local function trim_trailing_blank(lines)
    while #lines > 0 and lines[#lines]:match("^%s*$") do lines[#lines] = nil end
    return lines
end

-- grid: [grid_row] = text (0-based rows of the live screen).
-- Output of block i spans the rows after its command row up to the next
-- block's command row (or the last grid row).
function M.output_text(grid, blocks, i, rows)
    local b = blocks[i]
    if not b or (b.command_row_hint or -1) < 0 then return nil end
    local stop = rows
    for j = i + 1, #blocks do
        local h = blocks[j].command_row_hint or -1
        if h > b.command_row_hint then stop = h; break end
    end
    local lines = {}
    for r = b.command_row_hint + 1, stop - 1 do
        lines[#lines + 1] = ((grid[r] or ""):gsub("%s+$", ""))
    end
    return table.concat(trim_trailing_blank(lines), "\n")
end

function M.last_completed(blocks)
    for i = #(blocks or {}), 1, -1 do
        local b = blocks[i]
        if b.complete and (b.command_row_hint or -1) >= 0 then return i end
    end
    return nil
end

-- Absolute anchors count lines from the top of scrollback; the viewport top is
-- history_total - scroll. Blocks give an absolute `command_line` when the
-- binding provides it, else only live-grid rows are known.
function M.anchors(blocks, history_total)
    local out = {}
    for _, b in ipairs(blocks or {}) do
        if b.command_line then out[#out + 1] = b.command_line
        elseif (b.command_row_hint or -1) >= 0 then out[#out + 1] = history_total + b.command_row_hint end
    end
    table.sort(out)
    return out
end

-- Returns the new scroll offset (0 = bottom) or nil when nothing lies that way.
function M.scroll_target(anchors, history_total, scroll, dir)
    local top = history_total - scroll
    if dir < 0 then
        for i = #anchors, 1, -1 do
            if anchors[i] < top then return math.max(0, history_total - anchors[i]) end
        end
    else
        for i = 1, #anchors do
            if anchors[i] > top then return math.max(0, history_total - anchors[i]) end
        end
    end
    return nil
end

---------------------------------------------------------------------------
-- Live actions
---------------------------------------------------------------------------

-- grid rows from visible lines: viewport row y shows grid row y - scroll.
function M.grid_from_lines(lines, scroll)
    local grid = {}
    for _, row in ipairs(lines or {}) do
        local g = row.y - (scroll or 0)
        if g >= 0 then grid[g] = row.text end
    end
    return grid
end

local function focused_sid()
    local info = side2.state and side2.state.info and side2.state.info()
    return info and info.session, info
end

local function live_state(sid)
    local s = SHARED.states[sid]
    if s and s.blocks then return s end
    local ok_b, blocks, cwd = pcall(side2.terminal.blocks, sid)
    local ok_l, lines = pcall(side2.terminal.visible_lines, sid)
    return {blocks = (ok_b and blocks) or {}, cwd = (ok_b and cwd) or "", lines = (ok_l and lines) or {}, scroll = 0}
end

local function copy(sid, text, what)
    if not text or text == "" then
        M.notify(sid, "Nothing to copy")
        return false
    end
    side2.clipboard.set(text)
    M.notify(sid, ("Copied %s (%d lines)"):format(what, select(2, text:gsub("\n", "")) + 1), 1500)
    return true
end

function M.copy_command(s, sid, i)
    local b = s.blocks[i]
    local grid = M.grid_from_lines(s.lines, s.scroll)
    return copy(sid, b and M.command_text(grid[b.command_row_hint] or ""), "command")
end

function M.copy_output(s, sid, i)
    local grid = M.grid_from_lines(s.lines, s.scroll)
    return copy(sid, M.output_text(grid, s.blocks, i, s.rows or 1000), "output")
end

function M.copy_last_output(sid)
    sid = sid or focused_sid()
    if not sid or sid == 0 then return false end
    local s = live_state(sid)
    local i = M.last_completed(s.blocks)
    if not i then
        M.notify(sid, "No finished command on screen")
        return true
    end
    return M.copy_output(s, sid, i) or true
end

function M.jump(dir, sid)
    local focused, info = focused_sid()
    sid = sid or focused
    if not sid or sid == 0 then return false end
    local scroll = info and info.session == sid and info.scroll or 0
    local term = side2.terminal
    local apply = term.scroll_to and function(target) return term.scroll_to(sid, target) end
        or term.scroll and function(target) return term.scroll(sid, target - scroll) end
    if not apply then
        M.notify(sid, "Command jump needs a terminal scroll binding (side2.terminal.scroll_to)", 3500)
        return true
    end
    local ok_s, _, history_total = pcall(term.scrollback, sid, 0, 0)
    local ok_b, blocks = pcall(term.blocks, sid, 256)
    if not ok_s or not ok_b then
        M.notify(sid, "Terminal unavailable")
        return true
    end
    local target = M.scroll_target(M.anchors(blocks, history_total or 0), history_total or 0, scroll, dir)
    if not target then
        M.notify(sid, dir < 0 and "No earlier command" or "No later command")
        return true
    end
    apply(target)
    return true
end

function M.toggle()
    side2._settings = side2._settings or {}
    side2._settings.terminal_overlays = not M.enabled()
    local sid = focused_sid()
    if sid then M.notify(sid, M.enabled() and "Terminal overlays on" or "Terminal overlays off", 1200) end
    return true
end

function M.register()
    local C = side2.commands
    if not (C and C.register) then return false end
    C.register("terminal.prev_command", {
        title = "Terminal: Previous Command", category = "Terminal", when = "terminal",
        shortcut = "Ctrl+Shift+Up", chords = {"Space f k"},
        run = function() return M.jump(-1) end,
    })
    C.register("terminal.next_command", {
        title = "Terminal: Next Command", category = "Terminal", when = "terminal",
        shortcut = "Ctrl+Shift+Down", chords = {"Space f j"},
        run = function() return M.jump(1) end,
    })
    C.register("terminal.copy_last_output", {
        title = "Terminal: Copy Last Command Output", category = "Terminal", when = "terminal",
        shortcut = "Space f y",
        run = function() return M.copy_last_output() end,
    })
    C.register("terminal.toggle_overlays", {
        title = "Terminal: Toggle Semantic Overlays", category = "Terminal",
        run = function() return M.toggle() end,
    })
    return true
end

---------------------------------------------------------------------------
-- Drawing (called by terminal_links.lua with its collected state)
---------------------------------------------------------------------------

function M.draw(s, d, r, sid, info, scroll)
    local th = M.theme()
    s.rows = math.floor(r.h / info.line)
    local items = M.layout(s.blocks, {x = r.x, y = r.y, w = r.w, h = r.h, line = info.line,
        scroll = scroll, measure = function(t) return (d.measure_text(t)) end})
    for _, it in ipairs(items) do
        if it.divider then
            d.line(it.divider.x1, it.divider.y, it.divider.x2, it.divider.y, 1, th.divider)
        end
        local right = r.x + r.w
        if it.badge then
            local b = it.badge
            local color = b.ok and th.running or th.exited
            d.rect(b.x, b.y + 1, b.w, b.h - 2, M.alpha(color, 0x33), 5)
            d.text(b.x + 6, b.y, b.text, color)
            right = b.x - 4
        end
        -- The hover zone spans the buttons and badge so moving onto a button
        -- keeps them visible.
        local labels = {{"Copy Out", M.copy_output}, {"Copy Cmd", M.copy_command}}
        local x = right
        for _, spec in ipairs(labels) do
            spec.w = d.measure_text(spec[1]) + 12
            x = x - spec.w - 4
            spec.x = x
        end
        local g = it.gutter
        g.x = math.max(r.x, math.min(g.x, x - 8))
        g.w = r.x + r.w - g.x
        local ghit = side2.ui.hit(("cmd_gutter_%d_%d"):format(sid, it.index), g.x, g.y, g.w, g.h)
        if ghit.hovered then
            for _, spec in ipairs(labels) do
                local hit = side2.ui.hit(("cmd_%s_%d_%d"):format(spec[1], sid, it.index), spec.x, g.y + 1, spec.w, g.h - 2)
                if hit.hovered and side2.ui.set_cursor then side2.ui.set_cursor("pointer") end
                d.rect(spec.x, g.y + 1, spec.w, g.h - 2, hit.hovered and th.hover_bg or th.chip_bg, 4)
                d.text(spec.x + 6, g.y, spec[1], hit.hovered and th.accent or th.muted)
                if hit.clicked then pcall(spec[2], s, sid, it.index) end
            end
        end
    end
end

return M
