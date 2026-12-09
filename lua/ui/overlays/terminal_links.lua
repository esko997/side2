local term, editor, ui = side2.terminal, side2.editor, side2.ui

local function collect(s,info)
    s.links={}
    s.blocks,s.cwd=term.blocks(info.session)
    for _,row in ipairs(term.visible_lines(info.session)) do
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
    s.session,s.gen,s.scroll=info.session,info.generation,info.scroll
end

return {
    on_reload=function(s) s.gen=nil end,
    draw=function(s,d,r)
        local info=side2.state.info()
        if s.session~=info.session or s.gen~=info.generation or s.scroll~=info.scroll then collect(s,info) end
        for _,link in ipairs(s.links) do
            local x,y=r.x+link.left*info.cell,r.y+link.y*info.line
            local width=(link.right-link.left)*info.cell
            local hit=ui.hit(link.path..":"..link.line..":"..link.col..":"..link.y..":"..link.left,x,y,width,info.line)
            if hit.hovered then d.rect(x,y,width,info.line,0x78b9d52a) end
            d.line(x,y+info.line-2,x+width,y+info.line-2,1,0x78b9d5ff)
            if hit.clicked and editor.is_file(link.path) then editor.jump(link.path,link.line,link.col) end
        end
        for _,b in ipairs(s.blocks) do
            local row=b.command_row_hint
            if b.complete and b.has_exit_code and row>=0 then
                local text=tostring(b.exit_code)
                local width=d.measure_text(text)+10
                local y=r.y+(row+info.scroll)*info.line
                d.rect(r.x+r.w-width,y,width,info.line,b.exit_code==0 and 0x285a48ff or 0x7d3741ff,5)
                d.text(r.x+r.w-width+5,y,text,0xffffffff)
            end
        end
    end
}
