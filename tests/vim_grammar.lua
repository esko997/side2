local root = os.getenv("SIDE2_ROOT")
local path = os.getenv("SIDE2_GATE_DIR") .. "/grammar.cpp"
local input = dofile(root .. "/tests/sdl_input.lua")
local base = dofile(root .. "/lua/ui/init.lua")
local base_init, base_draw = base.init, base.draw
local editor, api = side2.editor, side2.state

local function write_file(p, s)
    local f = assert(io.open(p, "w"))
    f:write(s)
    f:close()
end

base.init = function(s)
    write_file(path, 'int demo(int a, int b) {\n    const char *msg = "hello";\n    return a + b;\n}\n')
    base_init(s)
    editor.open(path)
    api.focus("editor")
    s.phase = 1
end

base.draw = function(s, w, h, id)
    base_draw(s, w, h, id)
    local function text(k) input.text(id, k) end
    local function esc() input.key(id, 41) end

    if s.phase == 1 then
        -- 1. Count + motion + operator: `d2w` deletes "int demo" -> "(int a, int b) {"
        --    Wait: let's test `f(` then `di(` -> clears "int a, int b" inside parens!
        text("f(ldi(")
    elseif s.phase == 2 then
        local t = editor.snapshot()
        assert(t:find("int demo() {", 1, true), "di( failed: " .. t)
        -- 2. Move down to quotes line, `ci"` -> replace "hello" with "world"
        text('jci"world'); esc()
    elseif s.phase == 3 then
        local t = editor.snapshot()
        assert(t:find('"world"', 1, true), 'ci" failed: ' .. t)
        -- 3. Move to `return a + b;`, test `dw` then `.` (dot-repeat!)
        text("j^dw.")
    elseif s.phase == 4 then
        local t = editor.snapshot()
        assert(t:find("    + b;", 1, true), "dw + dot-repeat failed: " .. t)
        -- 4. Tree-sitter `dif` (delete inner function body!)
        text("dif")
    elseif s.phase == 5 then
        local t = editor.snapshot()
        assert(t == "int demo() {}\n", "Tree-sitter dif failed: " .. string.format("%q", t))
        -- 5. Exercise Pass B & C UI overlays (Inbox, Results, Task Review, Inspector)
        side2.commands.run("view.results_toggle")
        side2.commands.run("view.inbox_toggle")
    elseif s.phase == 6 then
        side2.commands.run("view.inbox_toggle")
        side2.commands.run("view.task_review_toggle")
        side2.commands.run("view.inspector_toggle")
    elseif s.phase == 7 then
        local info = side2.ui.inspect_info and side2.ui.inspect_info() or {}
        local errs = info.errors or {}
        assert(#errs == 0, "pane runtime errors: " .. (#errs > 0 and (errs[1].name .. ": " .. errs[1].error) or ""))
        print("vim_grammar, tree-sitter dif, dot-repeat, inbox, results, task_review and inspector verified")
    end
    s.phase = s.phase + 1
end

return base
