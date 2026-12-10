local input=dofile(os.getenv("SIDE2_ROOT").."/tests/sdl_input.lua")
local api,term=side2.state,side2.terminal
return {
 init=function(s) s.ids=api.sessions(); table.sort(s.ids); s.id=api.terminal(s.ids[1]);api.buffer();api.focus("terminal") end,
 draw=function(s,w,h,id)
    local r={x=0,y=0,w=w,h=h}
    side2.draw.terminal(s.id,0,0,w,h)
    local summaries = {}
    for _, summary in ipairs(api.summaries()) do summaries[summary.id] = summary end
    local info = api.info()
    for i = 2, 3 do
        local sid = s.ids[i]
        local narrow = {x = w - 12, y = (i-2)*32, w = 12, h = 30}
        local pane, error = side2.ui.mount("links"..i,narrow,SIDE2_UI_DIR.."/overlays/terminal_links.lua",
                                            sid,summaries[sid],info)
        assert(not error,error)
        assert(pane.links[1].path == os.getenv("SIDE2_GATE_DIR").."/pane"..i..".lua")
        assert(pane.gen == summaries[sid].generation and pane.session == sid)
    end
    local p,err=side2.ui.mount("links",r,SIDE2_UI_DIR.."/overlays/terminal_links.lua",s.id,summaries[s.id],info)
    assert(not err,err)
    if not s.clicked then
        local seen={}
        for _,b in ipairs(term.blocks(s.id)) do
            if b.complete and b.has_exit_code then seen[b.exit_code]=b.command_row_hint end
        end
        assert(seen[0] and seen[0]>=0 and seen[2] and seen[2]>=0,"missing OSC anchors")
        local history,total=term.scrollback(s.id,0,2)
        assert(total>1 and #history==2,"bounded scrollback")
        local link=assert(p.links[1],"missing file link")
        assert(link.path==os.getenv("SIDE2_GATE_DIR").."/note.lua" and link.line==3 and link.col==5)
        local i=api.info()
        input.click(id,(link.left+1)*i.cell,(link.y+0.5)*i.line,w,h)
        s.clicked=true
    elseif not s.done then
        local i=api.info()
        assert(i.focus=="editor" and i.path==os.getenv("SIDE2_GATE_DIR").."/note.lua" and i.cursor==14,"UTF-8 jump")
        print("OSC exits 0/2, row anchors, bounded scrollback and clickable UTF-8 byte 14 verified")
        s.done=true
    end
 end
}
