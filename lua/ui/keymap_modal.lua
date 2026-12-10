local editor, api = side2.editor, side2.state

-- Positions are zero-based byte offsets into a daemon-validated UTF-8 buffer.
local function continuation(t, p)
    local b = t:byte(p + 1)
    return b and b >= 128 and b < 192
end
local function previous(t, p)
    p = math.max(0, p - 1)
    while p > 0 and continuation(t, p) do p = p - 1 end
    return p
end
local function following(t, p)
    p = math.min(#t, p + 1)
    while continuation(t, p) do p = p + 1 end
    return p
end
local function first(t, p)
    while p > 0 and t:byte(p) ~= 10 do p = p - 1 end
    return p
end
local function limit(t, p)
    return (t:find("\n", p + 1, true) or (#t + 1)) - 1
end
local function first_nonblank(t, p)
    local a, b = first(t, p), limit(t, p)
    local i = a
    while i < b and t:sub(i + 1, i + 1):match("[ \t]") do i = i + 1 end
    return i
end
local function class(t, p)
    local c = t:sub(p + 1, p + 1)
    if c == "" or c:match("%s") then return "space" end
    if c:byte() >= 128 or c:match("[%w_]") then return "word" end
    return "punctuation"
end

local open_pairs = {["("] = ")", ["["] = "]", ["{"] = "}"}
local close_pairs = {[")"] = "(", ["]"] = "[", ["}"] = "{"}

local function match_bracket(t, p)
    local b = limit(t, p)
    local pos = p
    local ch = t:sub(pos + 1, pos + 1)
    if not open_pairs[ch] and not close_pairs[ch] then
        while pos < b do
            pos = following(t, pos)
            ch = t:sub(pos + 1, pos + 1)
            if open_pairs[ch] or close_pairs[ch] then break end
        end
    end
    if open_pairs[ch] then
        local close, depth = open_pairs[ch], 0
        for i = pos, #t - 1 do
            local c = t:sub(i + 1, i + 1)
            if c == ch then depth = depth + 1
            elseif c == close then
                depth = depth - 1
                if depth == 0 then return i end
            end
        end
    elseif close_pairs[ch] then
        local open, depth = close_pairs[ch], 0
        for i = pos, 0, -1 do
            local c = t:sub(i + 1, i + 1)
            if c == ch then depth = depth + 1
            elseif c == open then
                depth = depth - 1
                if depth == 0 then return i end
            end
        end
    end
    return p
end

local function find_char_on_line(t, p, dir, till, ch)
    local a, b = first(t, p), limit(t, p)
    if dir > 0 then
        local i = following(t, p)
        while i < b do
            local nxt = following(t, i)
            if t:sub(i + 1, nxt) == ch then
                return till and previous(t, i) or i
            end
            i = nxt
        end
    else
        local i = p
        while i > a do
            i = previous(t, i)
            local nxt = following(t, i)
            if t:sub(i + 1, nxt) == ch then
                return till and following(t, i) or i
            end
        end
    end
    return nil
end

local function motion_once(t, p, k, arg)
    local a, b = first(t, p), limit(t, p)
    if k == "h" then return math.max(a, previous(t, p)), "exclusive" end
    if k == "l" then return math.min(math.max(a, previous(t, b)), following(t, p)), "exclusive" end
    if k == "0" then return a, "exclusive" end
    if k == "^" then return first_nonblank(t, p), "exclusive" end
    if k == "$" then return math.max(a, previous(t, b)), "inclusive" end
    if k == "gg" then return 0, "linewise" end
    if k == "G" then return first(t, #t > 0 and t:byte(#t) == 10 and #t - 1 or #t), "linewise" end
    if k == "%" then return match_bracket(t, p), "inclusive" end
    if k == "f" or k == "t" or k == "F" or k == "T" then
        local dir = (k == "f" or k == "t") and 1 or -1
        local till = (k == "t" or k == "T")
        local hit = arg and find_char_on_line(t, p, dir, till, arg)
        return hit, (dir > 0 and "inclusive" or "exclusive")
    end
    if k == "j" or k == "k" then
        if (k == "j" and b == #t) or (k == "k" and a == 0) then return p, "linewise" end
        local dest = k == "j" and b + 1 or first(t, a - 1)
        local stop = limit(t, dest)
        while a < p and following(t, dest) < stop do a = following(t, a); dest = following(t, dest) end
        return dest, "linewise"
    end
    if k == "b" then
        p = previous(t, p)
        while p > 0 and class(t, p) == "space" do p = previous(t, p) end
        local kind = class(t, p)
        while p > 0 and class(t, previous(t, p)) == kind do p = previous(t, p) end
        return p, "exclusive"
    end
    if k == "w" then
        local kind = class(t, p)
        while p < #t and class(t, p) == kind do p = following(t, p) end
        while p < #t and class(t, p) == "space" do p = following(t, p) end
        return p, "exclusive"
    end
    if k == "e" then
        p = following(t, p)
        while p < #t and class(t, p) == "space" do p = following(t, p) end
        local kind = class(t, p)
        while following(t, p) < #t and class(t, following(t, p)) == kind do p = following(t, p) end
        return p, "inclusive"
    end
    return nil, nil
end

local function resolve_motion(t, p, k, count, arg)
    count = math.max(1, math.min(10000, count or 1))
    local cur = p
    local kind = nil
    if k == "gg" or k == "G" then
        return motion_once(t, p, k, arg)
    end
    for _ = 1, count do
        local nxt, mk = motion_once(t, cur, k, arg)
        if not nxt then return nil, nil end
        cur, kind = nxt, mk
    end
    return cur, kind
end

local function resolve_text_object(t, p, around, obj)
    if obj == "w" then
        if #t == 0 then return nil end
        local k = class(t, math.min(p, math.max(0, #t - 1)))
        local s, e = p, p
        while s > 0 and class(t, previous(t, s)) == k do s = previous(t, s) end
        while e < #t and class(t, e) == k do e = following(t, e) end
        if around then
            local e2 = e
            while e2 < #t and t:sub(e2 + 1, e2 + 1):match("[ \t]") do e2 = e2 + 1 end
            if e2 > e then
                e = e2
            else
                while s > 0 and t:sub(s, s):match("[ \t]") do s = s - 1 end
            end
        end
        return s, e
    end
    if obj == "f" and editor.ast_range then
        local s, e = editor.ast_range(not around)
        if s and e and e >= s then return s, e end
        return nil
    end
    if obj == '"' or obj == "'" or obj == "`" then
        local la, lb = first(t, p), limit(t, p)
        local opens = {}
        for i = la, lb - 1 do
            if t:sub(i + 1, i + 1) == obj then opens[#opens + 1] = i end
        end
        for idx = 1, #opens - 1, 2 do
            local q1, q2 = opens[idx], opens[idx + 1]
            if (p >= q1 and p <= q2) or q1 >= p then
                return around and q1 or (q1 + 1), around and (q2 + 1) or q2
            end
        end
        return nil
    end
    local pair_map = {
        ["("] = {"(", ")"}, [")"] = {"(", ")"}, ["b"] = {"(", ")"},
        ["{"] = {"{", "}"}, ["}"] = {"{", "}"}, ["B"] = {"{", "}"},
        ["["] = {"[", "]"}, ["]"] = {"[", "]"},
    }
    local pair = pair_map[obj]
    if pair then
        local op, cl = pair[1], pair[2]
        local start_pos = nil
        local depth = 0
        for i = math.min(p, #t - 1), 0, -1 do
            local c = t:sub(i + 1, i + 1)
            if c == cl and i ~= p then depth = depth + 1
            elseif c == op then
                if depth == 0 then start_pos = i; break end
                depth = depth - 1
            end
        end
        if not start_pos then return nil end
        depth = 0
        for i = start_pos, #t - 1 do
            local c = t:sub(i + 1, i + 1)
            if c == op then depth = depth + 1
            elseif c == cl then
                depth = depth - 1
                if depth == 0 then
                    return around and start_pos or (start_pos + 1),
                           around and (i + 1) or i
                end
            end
        end
    end
    return nil
end

local function move(old, new)
    if old ~= new then
        if editor.set_cursor then editor.set_cursor(new)
        else editor.replace(old, old, "", new) end
    end
end
local function clear_pending(s)
    s.pending = nil
    s.op = nil
    s.op_count = nil
    s.count_buf = ""
    s.obj_mod = nil
    s.find_op = nil
end
local function normal(s, buffer_changed)
    s.mode = "NORMAL"
    clear_pending(s)
    s.anchor = nil
    s.command = ""
    s.insert_rec = nil
    if not buffer_changed then editor.select() end
end
local function selected(s, t, p)
    local anchor = math.min(s.anchor or p, #t)
    while continuation(t, anchor) do anchor = anchor - 1 end
    return math.min(p, anchor), following(t, math.max(p, anchor))
end

local function apply_operator(s, op, t, p, a, b, linewise, record_spec)
    if not a or not b then return end
    if a > b then a, b = b, a end
    if linewise then
        local la = first(t, a)
        local lb = limit(t, b)
        s.register = t:sub(la + 1, lb)
        s.linewise = true
        if op == "y" then
            move(p, la)
        elseif op == "c" then
            editor.replace(la, lb, "", la)
            s.mode = "INSERT"
            s.insert_rec = {spec = record_spec, typed = ""}
        elseif op == "d" then
            local start = (lb == #t and la > 0) and la - 1 or la
            editor.replace(start, math.min(#t, lb + 1), "", start == la and la or first(t, start))
            if record_spec then s.last_change = record_spec end
        end
        return
    end
    s.register = t:sub(a + 1, b)
    s.linewise = false
    if op == "y" then
        move(p, a)
    elseif op == "c" then
        editor.replace(a, b, "", a)
        s.mode = "INSERT"
        s.insert_rec = {spec = record_spec, typed = ""}
    elseif op == "d" then
        local cur = a
        if cur >= #t - (b - a) and cur > first(t, a) then cur = previous(t, cur) end
        editor.replace(a, b, "", math.max(0, math.min(cur, #t - (b - a))))
        if record_spec then s.last_change = record_spec end
    end
end

local function replay_last(s)
    local lc = s.last_change
    if not lc then return end
    local t, p = editor.snapshot()
    if lc.kind == "op_line" then
        local dest = p
        for _ = 2, (lc.count or 1) do
            local nxt = motion_once(t, dest, "j")
            if nxt then dest = nxt end
        end
        apply_operator(s, lc.op, t, p, p, dest, true, nil)
    elseif lc.kind == "op_obj" then
        local a, b = resolve_text_object(t, p, lc.around, lc.obj)
        if a and b then apply_operator(s, lc.op, t, p, a, b, false, nil) end
    elseif lc.kind == "op_motion" then
        local dest, mk = resolve_motion(t, p, lc.motion, lc.count, lc.arg)
        if dest then
            if mk == "linewise" then
                apply_operator(s, lc.op, t, p, p, dest, true, nil)
            else
                local a, b = math.min(p, dest), math.max(p, dest)
                if mk == "inclusive" then b = following(t, b) end
                apply_operator(s, lc.op, t, p, a, b, false, nil)
            end
        end
    elseif lc.kind == "x" then
        local a, lb = first(t, p), limit(t, p)
        local endp = p
        for _ = 1, (lc.count or 1) do
            if endp < lb then endp = following(t, endp) end
        end
        if endp > p then
            s.register = t:sub(p + 1, endp); s.linewise = false
            editor.replace(p, endp, "", endp == lb and math.max(a, previous(t, p)) or p)
        end
    elseif lc.kind == "insert" then
        local a, lb = first(t, p), limit(t, p)
        if lc.entry == "a" then p = math.min(lb, following(t, p))
        elseif lc.entry == "o" then editor.replace(lb, lb, "\n", lb + 1); t, p = editor.snapshot()
        elseif lc.entry == "O" then editor.replace(a, a, "\n", a); t, p = editor.snapshot() end
    end
    if lc.typed and lc.typed ~= "" then
        local t2, p2 = editor.snapshot()
        editor.replace(p2, p2, lc.typed, p2 + #lc.typed)
        local t3, p3 = editor.snapshot()
        if p3 > first(t3, p3) then move(p3, previous(t3, p3)) end
        s.mode = "NORMAL"
    elseif s.mode == "INSERT" then
        s.mode = "NORMAL"
    end
end

local function consume_count(s)
    local c = tonumber(s.count_buf) or 1
    s.count_buf = ""
    return math.max(1, math.min(10000, c))
end

local function action(s, k)
    local t, p = editor.snapshot()

    -- Pending character argument for f/t/F/T
    if s.find_op then
        local fk = s.find_op
        s.find_op = nil
        s.last_find = {op = fk, ch = k}
        local cnt = (s.op_count or 1) * consume_count(s)
        local dest, mk = resolve_motion(t, p, fk, cnt, k)
        local op = s.op
        clear_pending(s)
        if not dest then return end
        if op then
            local a, b = math.min(p, dest), math.max(p, dest)
            if mk == "inclusive" then b = following(t, b) end
            apply_operator(s, op, t, p, a, b, false, {kind = "op_motion", op = op, motion = fk, count = cnt, arg = k})
        else
            move(p, dest)
            if s.mode == "VISUAL" then editor.select(selected(s, t, dest)) end
        end
        return
    end

    -- Pending text object modifier (i/a) after operator or in VISUAL mode
    if s.obj_mod then
        local around = (s.obj_mod == "a")
        local op = s.op
        clear_pending(s)
        local a, b = resolve_text_object(t, p, around, k)
        if not a or not b then return end
        if s.mode == "VISUAL" then
            s.anchor = a
            local end_c = b > a and previous(t, b) or a
            move(p, end_c)
            editor.select(a, b)
        elseif op then
            apply_operator(s, op, t, p, a, b, false, {kind = "op_obj", op = op, around = around, obj = k})
        end
        return
    end

    -- Multi-key prefix sequences (g, [, ], space)
    if s.pending == " " and k == "h" then s.pending = " h"; return end
    if s.pending then
        local seq = s.pending .. k
        s.pending = nil
        if seq == "gd" then
            local path, line, col = editor.definition()
            if path then editor.jump(path, line, col) end
            clear_pending(s)
            return
        end
        if seq == "]h" or seq == "[h" or seq == " ha" or seq == " hr" then
            clear_pending(s)
            local hunks = editor.proposals()
            if #hunks == 0 then return end
            table.sort(hunks, function(a, b) return a.start < b.start end)
            local chosen
            if seq == "]h" then
                for _, h in ipairs(hunks) do if h.start > p then chosen = h; break end end
                chosen = chosen or hunks[1]
            elseif seq == "[h" then
                for _, h in ipairs(hunks) do if h.start < p then chosen = h end end
                chosen = chosen or hunks[#hunks]
            else
                for _, h in ipairs(hunks) do if h.start <= p and p <= h.finish then chosen = h; break end end
                if chosen then editor.resolve_hunk(chosen.id, chosen.index, seq == " ha") end
                return
            end
            move(p, chosen.start)
            return
        end
        if seq == "]f" or seq == "[f" then
            clear_pending(s)
            editor.ast_move(seq == "]f" and "next_def" or "prev_def")
            return
        end
        if seq == "gg" then
            local dest = 0
            if s.op then
                local op = s.op
                clear_pending(s)
                apply_operator(s, op, t, p, p, dest, true, {kind = "op_motion", op = op, motion = "gg", count = 1})
            else
                clear_pending(s)
                move(p, dest)
                if s.mode == "VISUAL" then editor.select(selected(s, t, dest)) end
            end
            return
        end
        clear_pending(s)
        return
    end

    -- Digit count prefix (1-9, or 0 when count already started)
    if (k >= "1" and k <= "9") or (k == "0" and s.count_buf ~= "") then
        if #s.count_buf < 4 then s.count_buf = s.count_buf .. k end
        return
    end

    -- Prefix starters
    if k == "g" or (s.mode == "NORMAL" and not s.op and (k == " " or k == "[" or k == "]")) then
        s.pending = k
        return
    end

    -- Find/till character motion starters
    if k == "f" or k == "t" or k == "F" or k == "T" then
        s.find_op = k
        return
    end

    -- Repeat last f/t/F/T with ;
    if k == ";" and s.last_find then
        local cnt = (s.op_count or 1) * consume_count(s)
        local dest, mk = resolve_motion(t, p, s.last_find.op, cnt, s.last_find.ch)
        local op = s.op
        clear_pending(s)
        if dest then
            if op then
                local a, b = math.min(p, dest), math.max(p, dest)
                if mk == "inclusive" then b = following(t, b) end
                apply_operator(s, op, t, p, a, b, false, {kind = "op_motion", op = op, motion = s.last_find.op, count = cnt, arg = s.last_find.ch})
            else
                move(p, dest)
                if s.mode == "VISUAL" then editor.select(selected(s, t, dest)) end
            end
        end
        return
    end

    -- Operator-pending mode (after d/c/y)
    if s.op then
        if k == s.op then
            -- dd / cc / yy (linewise x count!)
            local op = s.op
            local cnt = (s.op_count or 1) * consume_count(s)
            clear_pending(s)
            local dest = p
            for _ = 2, cnt do
                local nxt = motion_once(t, dest, "j")
                if nxt then dest = nxt end
            end
            apply_operator(s, op, t, p, p, dest, true, {kind = "op_line", op = op, count = cnt})
            return
        end
        if k == "i" or k == "a" then
            s.obj_mod = k
            return
        end
        local cnt = (s.op_count or 1) * consume_count(s)
        local dest, mk = resolve_motion(t, p, k, cnt)
        local op = s.op
        clear_pending(s)
        if not dest then return end
        if mk == "linewise" then
            apply_operator(s, op, t, p, p, dest, true, {kind = "op_motion", op = op, motion = k, count = cnt})
        else
            local a, b = math.min(p, dest), math.max(p, dest)
            if mk == "inclusive" then b = following(t, b) end
            -- Vim `cw` / `c2w` stops before trailing whitespace on the last word
            if op == "c" and k == "w" and b > a then
                while b > a and t:sub(b, b):match("[ \t]") do b = b - 1 end
            end
            apply_operator(s, op, t, p, a, b, false, {kind = "op_motion", op = op, motion = k, count = cnt})
        end
        return
    end

    if k == "K" then clear_pending(s); s.hover = editor.hover(); return end

    -- Text objects in VISUAL mode (viw, va", vif, vaf, vi(, etc.)
    if s.mode == "VISUAL" and (k == "i" or k == "a") then
        s.obj_mod = k
        return
    end

    -- Standalone motions (with count!)
    local cnt = consume_count(s)
    local dest = resolve_motion(t, p, k, cnt)
    if dest then
        clear_pending(s)
        move(p, dest)
        if s.mode == "VISUAL" then editor.select(selected(s, t, dest)) end
        return
    end

    if s.mode == "VISUAL" then
        clear_pending(s)
        if k == "d" or k == "x" or k == "y" or k == "c" then
            local a, b = selected(s, t, p)
            s.register = t:sub(a + 1, b); s.linewise = false
            if k ~= "y" then editor.replace(a, b, "", a) else move(p, a) end
            normal(s)
            if k == "c" then s.mode = "INSERT" end
        elseif k == "v" then
            normal(s)
        end
        return
    end

    -- Start operator-pending mode
    if k == "d" or k == "c" or k == "y" then
        s.op = k
        s.op_count = cnt
        return
    end

    -- Shorthand operators (D=d$, C=c$, Y=yy, S=cc)
    local a, b = first(t, p), limit(t, p)
    if k == "D" or k == "C" then
        apply_operator(s, k:lower(), t, p, p, b, false, {kind = "op_motion", op = k:lower(), motion = "$", count = 1})
        return
    elseif k == "Y" then
        apply_operator(s, "y", t, p, p, p, true, nil)
        return
    elseif k == "S" then
        apply_operator(s, "c", t, p, p, p, true, {kind = "op_line", op = "c", count = cnt})
        return
    elseif k == "." then
        replay_last(s)
        return
    end

    if k == "v" then
        s.mode = "VISUAL"; s.anchor = p; editor.select(selected(s, t, p))
    elseif k == ":" then
        s.mode = "COMMAND"; s.command = ""; s.message = nil
    elseif k == "i" or k == "a" or k == "I" or k == "A" or k == "O" or k == "o" then
        if k == "a" then move(p, math.min(b, following(t, p)))
        elseif k == "I" then move(p, first_nonblank(t, p))
        elseif k == "A" then move(p, b)
        elseif k == "O" then editor.replace(a, a, "\n", a)
        elseif k == "o" then editor.replace(b, b, "\n", b + 1) end
        s.mode = "INSERT"
        s.insert_rec = {spec = {kind = "insert", entry = k}, typed = ""}
    elseif k == "x" and p < b then
        local endp = p
        for _ = 1, cnt do
            if endp < b then endp = following(t, endp) end
        end
        s.register = t:sub(p + 1, endp); s.linewise = false
        editor.replace(p, endp, "", endp == b and math.max(a, previous(t, p)) or p)
        s.last_change = {kind = "x", count = cnt}
    elseif k == "p" and s.register then
        if s.linewise then
            if #t == 0 then editor.replace(0, 0, s.register, 0)
            elseif b == #t then editor.replace(b, b, "\n" .. s.register, b + 1)
            else editor.replace(b + 1, b + 1, s.register .. "\n", b + 1) end
        else
            local n = math.min(b, following(t, p))
            editor.replace(n, n, s.register, n + previous(s.register, #s.register))
        end
    elseif k == "u" then
        editor.undo()
    end
end

local function event(s, ev)
    if ev.kind ~= "text" and ev.kind ~= "key" then return end
    local info = api.info()
    if info.focus ~= "editor" or info.save_prompt then return end
    if s.buffer ~= info.buffer then normal(s, true); s.buffer = info.buffer end
    local k = ev.key
    if ev.kind == "key" then
        if s.hover or s.completions then
            if s.completions and k == "Return" then
                local v = s.completions[s.choice]; local _, p = editor.snapshot()
                if v then editor.replace(p, p, v.text, p + #v.text) end
            elseif s.completions and (k == "Down" or k == "Up") then
                s.choice = math.max(1, math.min(#s.completions, s.choice + (k == "Down" and 1 or -1))); return true
            end
            s.hover = nil; s.completions = nil
            if k == "Escape" or k == "Return" then return true end
        end
        if ev.ctrl and not ev.shift and not ev.alt and k == "Space" then s.completions = editor.complete(); s.choice = 1; return true end
        if k == "Escape" then
            if s.mode == "INSERT" then
                if s.insert_rec and s.insert_rec.spec then
                    local sp = s.insert_rec.spec
                    sp.typed = s.insert_rec.typed or ""
                    s.last_change = sp
                end
                local t, p = editor.snapshot()
                if p > first(t, p) then move(p, previous(t, p)) end
            end
            normal(s); return true
        end
        if ev.ctrl and not ev.shift and not ev.alt and k == "R" and s.mode == "NORMAL" then editor.redo(); return true end
        if ev.ctrl or ev.alt or ev.super then return false end
        if s.mode == "INSERT" then
            if s.insert_rec then
                if k == "Return" or k == "Keypad Enter" then s.insert_rec.typed = (s.insert_rec.typed or "") .. "\n"
                elseif k == "Backspace" then
                    local cur = s.insert_rec.typed or ""
                    if #cur > 0 then s.insert_rec.typed = cur:sub(1, previous(cur, #cur)) end
                end
            end
            return false
        end
        if s.mode == "COMMAND" then
            if k == "Backspace" then s.command = s.command:sub(1, previous(s.command, #s.command))
            elseif k == "Return" or k == "Keypad Enter" then
                local cmd, arg = s.command:match("^%s*(%S+)%s*(.-)%s*$")
                normal(s)
                if cmd == "q" then
                    if info.dirty then s.message = "Save changes before closing" else side2.window.close(ev.window) end
                elseif cmd == "w" then editor.save(arg)
                elseif cmd == "e" and arg ~= "" then editor.open(arg)
                else s.message = "Unknown command" end
            end
        end
        return true
    end
    if s.mode == "INSERT" then
        if s.insert_rec then s.insert_rec.typed = (s.insert_rec.typed or "") .. k end
        return false
    end
    if s.mode == "COMMAND" then s.command = s.command .. k; return true end
    s.message = nil
    for ch in k:gmatch("[^\128-\191][\128-\191]*") do
        if s.mode == "INSERT" then
            local _, p = editor.snapshot()
            editor.replace(p, p, ch, p + #ch)
            if s.insert_rec then s.insert_rec.typed = (s.insert_rec.typed or "") .. ch end
        elseif s.mode == "COMMAND" then s.command = s.command .. ch
        else action(s, ch) end
    end
    return true
end

return {
    init = function(s) normal(s); s.buffer = api.info().buffer end,
    on_event = function(s, ev)
        local ok, handled = pcall(event, s, ev)
        if not ok then s.message = tostring(handled); return true end
        return handled
    end,
    draw = function(s, d, r)
        if s.buffer ~= api.info().buffer then normal(s, true); s.buffer = api.info().buffer end
        side2._editor_mode = s.mode
        local pending = ""
        if s.mode ~= "COMMAND" and s.mode ~= "INSERT" then
            if s.op_count and s.op_count > 1 then pending = pending .. tostring(s.op_count) end
            if s.op then pending = pending .. s.op end
            if s.count_buf and s.count_buf ~= "" then pending = pending .. s.count_buf end
            if s.obj_mod then pending = pending .. s.obj_mod end
            if s.find_op then pending = pending .. s.find_op end
            if s.pending then pending = pending .. s.pending end
        end
        local base = s.message or (s.mode == "COMMAND" and ":" .. s.command or s.mode)
        local label = (pending ~= "" and not s.message) and (base .. " " .. pending) or base
        s.width = math.min(r.w, d.measure_text(label) + 12)
        d.rect(r.x, r.y, s.width, r.h, s.mode == "INSERT" and 0x345548ff or 0x354654ff, 4)
        d.text(r.x + 6, r.y + 1, label, 0xe5ecf0ff)
    end,
}
