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

-- ---------------------------------------------------------------- Vim ex mode
-- A query starting with ":" is an ex command line. Matching ex aliases are
-- listed first, followed by fuzzy matches over every side2.commands entry, so
-- `:w` and "Save Active Buffer" share one frontend.

local function editor_message(msg)
    local km = ui.state and ui.state("keymap")
    if km then km.message = msg end
end

local function close_window(ctx)
    local id = ctx.window or (side2.window.list() or {})[1]
    if id then side2.window.close(id) end
end

local function line_numbers(v)
    if side2.editor and side2.editor.line_numbers then return side2.editor.line_numbers(v) end
end

local function goto_line(n)
    local t = side2.editor.snapshot()
    local line, off = 1, 0
    while line < n do
        local nl = t:find("\n", off + 1, true)
        if not nl then break end
        off = nl
        line = line + 1
    end
    side2.editor.set_cursor(off)
    side2.state.focus("editor")
end

local function save(arg)
    side2.editor.save(arg or "")
end

local EX = {
    {names = {"w", "write"}, usage = "w [path]", title = "Write buffer",
     run = function(arg) save(arg) end},
    {names = {"q", "quit"}, usage = "q[!]", title = "Close window",
     run = function(arg, bang, ctx)
         if side2.state.info().dirty and not bang then
             return "E37: No write since last change (add ! to override)"
         end
         close_window(ctx)
     end},
    {names = {"wq", "x", "xit"}, usage = "wq [path]", title = "Write buffer and close window",
     run = function(arg, bang, ctx) save(arg); close_window(ctx) end},
    {names = {"e", "edit"}, usage = "e <path>", title = "Open file",
     run = function(arg)
         if arg == "" then return "E32: No file name" end
         side2.editor.open(arg)
         side2.state.focus("editor")
     end},
    {names = {"set", "se"}, usage = "set [no]number", title = "Set editor option (number / nonumber / number!)",
     run = function(arg)
         local opt = arg:gsub("%s+", "")
         if opt == "number" or opt == "nu" then line_numbers(true)
         elseif opt == "nonumber" or opt == "nonu" then line_numbers(false)
         elseif opt == "number!" or opt == "nu!" or opt == "invnumber" or opt == "invnu" then
             line_numbers(not line_numbers())
         else
             return "E518: Unknown option: " .. arg
         end
     end},
    {names = {"ln", "linenumbers"}, usage = "ln", title = "Toggle editor line numbers",
     run = function() line_numbers(not line_numbers()) end},
}

local function ex_items(body)
    local word, arg = body:match("^%s*(%S*)%s*(.-)%s*$")
    word, arg = word or "", arg or ""
    local items = {}
    if word:match("^%d+$") then
        local n = tonumber(word)
        items[1] = {
            cmd = {id = "ex:goto", title = "Go to line " .. n, category = "Vim", shortcut = ":" .. n},
            ex = {run = function() goto_line(n) end},
            arg = "", bang = false, exact = true,
        }
        return items
    end
    local bang = false
    if word:sub(-1) == "!" then word, bang = word:sub(1, -2), true end
    local exact, partial = {}, {}
    for _, ex in ipairs(EX) do
        local hit_exact, hit_prefix = false, false
        for _, n in ipairs(ex.names) do
            if n == word then hit_exact = true end
            if word ~= "" and n:sub(1, #word) == word then hit_prefix = true end
        end
        if hit_exact or hit_prefix or word == "" then
            local title = ex.title
            if hit_exact and arg ~= "" then title = title .. "  " .. arg end
            local item = {
                cmd = {id = "ex:" .. ex.names[1], title = title, category = "Vim", shortcut = ":" .. ex.usage},
                ex = ex, arg = arg, bang = bang, exact = hit_exact,
            }
            if hit_exact then exact[#exact + 1] = item else partial[#partial + 1] = item end
        end
    end
    for _, it in ipairs(partial) do exact[#exact + 1] = it end
    return exact
end

local function filter(query)
    if query:sub(1, 1) ~= ":" then return filter_commands(query) end
    local body = query:sub(2)
    local items = ex_items(body)
    for _, it in ipairs(filter_commands((body:gsub("^%s+", "")))) do items[#items + 1] = it end
    return items
end

-- Run a palette row: an ex alias or a registered command.
local function activate(s, item)
    s.open = false
    if not item then
        local q = s.input and s.input.text or ""
        if q:sub(1, 1) == ":" and q:match("%S", 2) then
            editor_message("E492: Not an editor command: " .. q:sub(2))
        end
        return
    end
    if item.ex then
        local ok, err = pcall(item.ex.run, item.arg or "", item.bang, {window = s.window})
        if not ok then editor_message(tostring(err))
        elseif err then editor_message(err) end
        return
    end
    if item.cmd then side2.commands.run(item.cmd.id, s.root_state) end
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
            s.items = filter("")
        end
    end,

    -- Open (not toggle) with a pre-filled query, e.g. "New Tab" for the template picker.
    open_query = function(s, root_state, query)
        s.open = true
        s.root_state = root_state
        s.input = T.input_init(query or "")
        s.choice = 1
        s.items = filter(query or "")
    end,

    -- Vim `:` from NORMAL mode: the palette in ex-command mode.
    open_ex = function(s, root_state, window)
        s.open = true
        s.root_state = root_state or s.root_state
        s.window = window
        s.input = T.input_init(":")
        s.choice = 1
        s.items = filter(":")
    end,

    -- Exposed for tests and other frontends.
    filter = function(query) return filter(query) end,
    ex_run = function(s, line, window)
        s.window = window
        s.input = T.input_init(line)
        local items = filter(line)
        activate(s, items[1])
    end,

    on_event = function(s, ev)
        if not s.open then return false end
        if ev.window then s.window = ev.window end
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
                s.items = filter(text)
                s.choice = 1
            end,
            on_submit = function()
                activate(s, s.items[s.choice])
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
            placeholder = "Type a command… or :w / :e path / :set nu (Enter to run, Esc to close)",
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
                activate(s, s.items[i])
                return
            end
            y = y + row_h
        end
    end,
}
