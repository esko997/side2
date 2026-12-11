local input=dofile(os.getenv("SIDE2_ROOT").."/tests/sdl_input.lua")
local api,term=side2.state,side2.terminal
-- Exercise the pane modules with disposable state and no real remote host.
local function check_modules()
    local links = dofile(SIDE2_UI_DIR.."/overlays/terminal_links.lua")
    local found = {}
    local sample = "δ daemon/mcp.cpp, (/var/home/swatson/side2-notes.md) main.c:2:9"
    links.scan(sample, function(path,line,col,first,after)
        found[#found+1]={path,line,col}
        assert(sample:sub(first,after-1):sub(1,#path)==path)
    end)
    assert(#found==3 and found[1][1]=="daemon/mcp.cpp" and found[1][2]==1)
    assert(found[2][1]=="/var/home/swatson/side2-notes.md" and found[3][3]==9)

    local search,jump,is_file=api.search,side2.editor.jump,side2.editor.is_file
    local called=false
    api.search=function(mode,name,dir)
        assert(mode=="files" and name=="remote.md" and dir=="/work")
        return {{label="older-remote.md",path="/work/older-remote.md"},
                {label="remote.md",path="/work/remote.md"}}
    end
    side2.editor.is_file=function() error("client stat of a remote path") end
    side2.editor.jump=function(path,line,col)
        called=true
        assert(path=="/work/remote.md" and line==4 and col==3)
    end
    links.open_link({path="/work/remote.md",line=4,col=3},"test-host")
    api.search,side2.editor.jump,side2.editor.is_file=search,jump,is_file
    assert(called)

    local gutter=dofile(SIDE2_UI_DIR.."/panes/diff_gutter.lua")
    local hs=gutter.diff("a\nb\nc\nd\ne\n","new\na\nB\nc\ne\n")
    assert(#hs==3 and hs[1].mark=="+" and hs[2].mark=="~" and hs[3].mark=="-")
    assert(hs[1].b==1 and hs[2].b==3 and hs[3].b==5)
    assert(#gutter.diff("a\n","a\n")==0 and gutter.diff("a","a\n")[1].mark=="~")

    local stub_info, snapshot, hit=api.info,side2.editor.snapshot,side2.ui.hit
    local info={buffer=17,path="",host="local",revision=1,dirty=false,line=16}
    api.info=function() return info end
    side2.editor.snapshot=function() return info.dirty and "second" or "first" end
    side2.ui.hit=function() return {clicked=true} end
    local labels={}
    local function noop() end
    local draw={rect=noop,push_clip=noop,pop_clip=noop,text=function(_,_,t) labels[t]=true end}
    local state,rect={},{x=0,y=0,w=128,h=64}
    gutter.draw(state,draw,rect,17,0)
    info.revision, info.dirty=2,true
    gutter.draw(state,draw,rect,17,0)
    assert(labels["~"] and labels["- first"] and labels["+ second"])
    gutter.draw(state,draw,rect,17,0)
    assert(state.open==nil,"click toggles preview closed")
    api.info,side2.editor.snapshot,side2.ui.hit=stub_info,snapshot,hit
end

return {
 init=function(s) check_modules(); s.ids=api.sessions(); table.sort(s.ids); s.id=api.terminal(s.ids[1]);api.buffer();api.focus("terminal") end,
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
