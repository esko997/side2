side2.mcp.register_tool({
    name="list_buffers", description="List the open SIDE2 buffers and their revisions.",
    inputSchema={type="object",properties={}}
},function() return {buffers=side2.buffers()} end)
side2.mcp.register_resource({
    uri="side2://workspace/buffers",name="Open buffers",mimeType="application/json"
},function() return {buffers=side2.buffers()} end)

-- Extensions select the highlighter. Optional tree-sitter node colors take
-- precedence, including blocks opened above the viewport. The callback gets
-- remaining visible text and returns ordered {first_byte,last_byte,color}
-- triples, using Lua's one-based inclusive string.find offsets.
side2.syntax.register_highlighter({
    extensions = {"md", "markdown", "mdown"},
    nodes = {atx_heading="function", setext_heading="function", fenced_code_block="string",
             indented_code_block="string"}
}, function(text)
    local spans = {}
    local start = 1
    while start <= #text do
        local stop = text:find("\n", start, true) or (#text + 1)
        local line = text:sub(start, stop - 1)
        local function mark(a, b, kind)
            spans[#spans + 1] = {start + a - 1, start + b - 1, kind}
        end
        local pos = 1
        local q1, q2 = line:find("^%s*>[>%s]*")
        if q1 then mark(q1, q2, "comment"); pos = q2 + 1 end
        local a, b = line:find("^%s*[-*+]%s+", pos)
        if not a then a, b = line:find("^%s*%d+[.)]%s+", pos) end
        if a then mark(a, b, "operator"); pos = b + 1 end
        while pos <= #line do
            local i = line:find("[`%[%*_\\]", pos)
            if not i then break end
            local ch = line:sub(i, i)
            local finish, kind
            if ch == "\\" then
                pos = i + 2
            elseif ch == "[" then
                local _, last = line:find("^%b[]%b()", i)
                finish, kind = last, "property"
                pos = (last or i) + 1
            else
                local j = i
                while line:sub(j + 1, j + 1) == ch do j = j + 1 end
                local delimiter = line:sub(i, j)
                local opening = ch == "`" or (not line:sub(j + 1, j + 1):match("%s")
                    and (ch ~= "_" or not line:sub(i - 1, i - 1):match("%w")))
                if opening then
                    local close, last = line:find(delimiter, j + 1, true)
                    if close and close > j + 1 then finish = last end
                end
                kind = ch == "`" and "string" or (#delimiter >= 2 and "keyword" or "type")
                pos = (finish or j) + 1
            end
            if finish then mark(i, finish, kind) end
        end
        start = stop + 1
    end
    return spans
end)

-- Installed builds can extend the shipped registry without editing embedded
-- assets. Reloading builds a fresh VM, so a broken user file keeps the last VM.
if not os.getenv("SIDE2_NO_USER_CONFIG") then
    local config = os.getenv("XDG_CONFIG_HOME")
    if not config or config == "" then
        local home = os.getenv("HOME")
        if home then config = home .. "/.config" end
    end
    if config then
        local path = config .. "/side2/highlighters.lua"
        local file, err, errno = io.open(path, "r")
        if file then
            file:close()
            dofile(path)
        elseif errno ~= 2 then
            error(err)
        end
    end
end
