local term, editor, ui = side2.terminal, side2.editor, side2.ui

-- Keep terminal cell coordinates separate from UTF-8 byte offsets.
local function scan(text, visit)
    local pos = 1
    while true do
        local a, b = text:find([=[[^%s%[%]()<>"'={},;]+]=], pos)
        if not a then break end
        pos = b + 1
        local token = text:sub(a, b):gsub("[.:!?]+$", "")
        local path, line, col = token:match("^([^:]+):(%d+):(%d+)$")
        if not path then path, line = token:match("^([^:]+):(%d+)$") end
        if not path and not token:find(":", 1, true) and
           (token:find("/", 1, true) or token:match("%.[%w_+-]+$") or token == "Makefile") then
            path = token
        end
        if path and path:sub(-1) ~= "/" then
            visit(path, tonumber(line) or 1, tonumber(col) or 1, a, a + #token)
        end
    end
end

local function open_link(link, host)
    if host ~= "local" then
        -- Search only on click: indexing directories on every terminal frame
        -- would stall drawing over SSH. Compare the direct child exactly.
        local dir, name = link.path:match("^(.*)/([^/]+)$")
        if dir == "" then dir = "/" end
        name = name or link.path
        for _, item in ipairs(side2.state.search("files", name, dir or ".") or {}) do
            if item.label == name then
                return editor.jump(item.path, link.line, link.col)
            end
        end
        return
    end
    if editor.is_file(link.path) then return editor.jump(link.path,link.line,link.col) end
end

local function collect(s,sid,host)
    s.links={}
    s.blocks,s.cwd=term.blocks(sid)
    for _,row in ipairs(term.visible_lines(sid)) do
        scan(row.text, function(file, line, col, first, after)
            local path=file
            if file:sub(1,1)~="/" and s.cwd~="" then path=s.cwd.."/"..file end
            if host ~= "local" or editor.is_file(path) then
                s.links[#s.links+1]={path=path,line=line,col=col,
                    y=row.y,left=row.columns[first],right=row.columns[after]}
            end
        end)
    end
end

return {
    scan=scan, open_link=open_link,
    on_reload=function(s) s.gen=nil end,
    draw=function(s,d,r,sid,summary,info)
        if not summary then s.gen=nil; return end
        local scroll = sid == info.session and info.scroll or 0
        if s.host ~= info.host or s.session ~= sid or s.gen ~= summary.generation or s.scroll ~= scroll then
            collect(s,sid,info.host)
            s.host,s.session,s.gen,s.scroll=info.host,sid,summary.generation,scroll
        end
        for _,link in ipairs(s.links) do
            local x,y=r.x+link.left*info.cell,r.y+link.y*info.line
            local width=math.min(r.x+r.w-x,(link.right-link.left)*info.cell)
            local height=math.min(info.line,r.y+r.h-y)
            if width>0 and height>0 then
                local hit=ui.hit(link.path..":"..link.line..":"..link.col..":"..link.y..":"..link.left..":"..sid,x,y,width,height)
                if hit.hovered then d.rect(x,y,width,height,0x78b9d52a) end
                if y+info.line-2 < r.y+r.h then d.line(x,y+info.line-2,x+width,y+info.line-2,1,0x78b9d5ff) end
                if hit.clicked then
                    local ok, opened = pcall(open_link, link, info.host)
                    s.unavailable = (not ok or not opened) and link or nil
                end
                if hit.hovered and s.unavailable == link then
                    d.text(x, y, "File unavailable", 0xf68988ff)
                end
            end
        end
        for _,b in ipairs(s.blocks) do
            local row=b.command_row_hint
            if b.complete and b.has_exit_code and row>=0 then
                local text=tostring(b.exit_code)
                local width=d.measure_text(text)+10
                local y=r.y+(row+scroll)*info.line
                if y < r.y+r.h and y+info.line > r.y then
                    d.rect(r.x+r.w-width,y,width,info.line,b.exit_code==0 and 0x285a48ff or 0x7d3741ff,5)
                    d.text(r.x+r.w-width+5,y,text,0xffffffff)
                end
            end
        end
    end
}
