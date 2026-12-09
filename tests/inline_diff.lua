local input=dofile(os.getenv("SIDE2_ROOT").."/tests/sdl_input.lua")
local e,api=side2.editor,side2.state
return {
 init=function(s)
    api.buffer();api.focus("editor");e.replace(0,0,"one\ntwo\nthree",0)
    e.propose("review",{{0,3,"first"},{8,13,"last"}});s.frame=0
 end,
 draw=function(s,w,h,id)
    side2.draw.editor(api.info().buffer,0,0,w,h-30)
    local state,err=side2.ui.mount("keymap",{x=0,y=h-30,w=w,h=30},SIDE2_UI_DIR.."/keymap_modal.lua")
    assert(not err and not state.message);s.frame=s.frame+1
    if s.frame==1 then assert(#e.proposals()==2);input.text(id,"]h hr")
    elseif s.frame==2 then assert(#e.proposals()==1);input.text(id,"[h ha")
    elseif s.frame==3 then assert(#e.proposals()==0 and e.snapshot()=="first\ntwo\nthree");print("inline hunk review verified") end
 end
}
