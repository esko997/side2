local term, editor, ui = side2.terminal, side2.editor, side2.ui

local function collect(s,sid)
    s.links={}
    s.blocks,s.cwd=term.blocks(sid)
    for _,row in ipairs(term.visible_lines(sid)) do
        local from=1
        while true do
            local first,last,file,line=row.text:find('([^%s:%[%]()<>"]+):(%d+)',from)
            if not first then break end
            local col=row.text:match("^:(%d+)",last+1)
            if col then last=last+#col+1 end
            local path=file
            if file:sub(1,1)~="/" and s.cwd~="" then path=s.cwd.."/"..file end
            if editor.is_file(path) then
                s.links[#s.links+1]={path=path,line=tonumber(line),col=tonumber(col) or 1,
                    y=row.y,left=row.columns[first],right=row.columns[last+1]}
            end
            from=last+1
        end
    end
end

return {
    on_reload=function(s) s.gen=nil end,
    draw=function(s,d,r,sid,summary,info)
        if not summary then s.gen=nil; return end
        local scroll = sid == info.session and info.scroll or 0
        if s.host ~= info.host or s.session ~= sid or s.gen ~= summary.generation or s.scroll ~= scroll then
            collect(s,sid)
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
                if hit.clicked and editor.is_file(link.path) then editor.jump(link.path,link.line,link.col) end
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
