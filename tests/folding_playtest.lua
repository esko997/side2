-- Exercise the registered editor API, modal event dispatch and unified ex palette.
local dir = assert(os.getenv("SIDE2_GATE_DIR"))
local path, other = dir .. "/fold.md", dir .. "/other.yaml"
local source = "# First\n## Nested\nhidden body\n# Second\nlast body\n"
local ed = side2.editor
local app = dofile(os.getenv("SIDE2_ROOT") .. "/lua/ui/init.lua")
local init, draw = app.init, app.draw

app.init = function(s)
    for file, body in pairs({[path] = source, [other] = "root:\n  value: 1\n"}) do
        local f = assert(io.open(file, "w"))
        f:write(body)
        f:close()
    end
    init(s)
    ed.open(path)
    side2.state.focus("editor")
end

app.draw = function(s, w, h, id)
    draw(s, w, h, id)
    s.fold_frame = (s.fold_frame or 0) + 1
    if s.fold_frame ~= 2 then return end

    local function event(kind, key)
        return app.on_event(s, {kind = kind, key = key, window = id,
                                ctrl = false, shift = false, alt = false, super = false})
    end
    local function type_keys(keys)
        for ch in keys:gmatch(".") do event("text", ch) end
    end
    local function ex(name)
        type_keys(":" .. name)
        local palette = side2.ui.state("palette")
        assert(palette.items[1].cmd.id == name, "ex alias :" .. name)
        event("key", "Return")
    end
    local function cursor() return select(2, ed.snapshot()) end
    local function closed(i) return ed.folds()[i].closed end

    side2.state.focus("editor")
    ed.set_cursor(0)
    local ranges = ed.folds()
    assert(#ranges == 3 and ranges[1].kind == "heading" and ranges[1].end_line == 2)
    assert(ranges[2].start_line == 1 and ranges[3].start_line == 3)
    type_keys("zazc")
    assert(closed(1), "zc is idempotent")
    side2.draw.editor(side2.state.info().buffer, 0, 0, w, h)
    assert(table.concat(ed.screen_lines(), ",") == "0,3,4,5", "renderer skips both hidden lines")
    type_keys("j")
    assert(cursor() == source:find("# Second", 1, true) - 1, "j skips the entire closed section")
    type_keys("k")
    assert(cursor() == 0, "k lands on the closed header")
    ed.set_cursor(6) -- End of "First", just before the folded body.
    type_keys("w")
    assert(cursor() == source:find("# Second", 1, true) - 1 and closed(1), "word motion skips hidden text")
    type_keys("k0")
    type_keys("zozo")
    assert(not closed(1), "zo is idempotent")
    type_keys("zM")
    assert(closed(1) and closed(2) and closed(3))
    ed.jump(path, 3, 1)
    assert(cursor() == source:find("hidden body", 1, true) - 1)
    assert(not closed(1) and not closed(2) and closed(3), "jump reveals ancestors only")
    ed.set_cursor(0)
    ex("fold")
    ed.open(other)
    assert(#ed.folds() == 1 and not closed(1), "buffers have independent fold state")
    ed.open(path)
    assert(closed(1), "fold survives switching buffers")
    ex("unfold")
    assert(not closed(1))
    ex("foldall")
    assert(closed(1) and closed(2))
    ex("unfoldall")
    assert(not closed(1) and not closed(3))
    ed.fold_toggle(1)
    assert(closed(2) and not closed(1), "explicit API line is zero-based")
    type_keys("zR")
    assert(not closed(2))
    assert(ed.snapshot() == source, "folding preserves buffer content")

    ed.fold_toggle(1)
    ed.replace(0, 0, "preamble\n", 0)
    ranges = ed.folds()
    assert(ranges[2].start_line == 2 and ranges[2].closed, "inserting above a fold preserves its header")
    ed.replace(0, 9, "", 0)
    assert(ed.folds()[2].start_line == 1 and closed(2), "deleting above restores the original folded header")
    print("folding ranges, modal motion, jump reveal, per-buffer state and ex aliases verified")
end
return app
