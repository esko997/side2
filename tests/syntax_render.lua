local root=os.getenv("SIDE2_ROOT")
local input=dofile(root.."/tests/sdl_input.lua")
local editor,api=side2.editor,side2.state
local path=os.getenv("SIDE2_GATE_DIR").."/syntax.cpp"
local source='// note\nint one() { return 1; }\nint two() { return 2; }'
return {
 init=function(s)
    local f=assert(io.open(path,"w"));f:write(source);f:close()
    editor.open(path);api.focus("editor");s.frame=0
 end,
 draw=function(s,w,h,id)
    side2.draw.editor(api.info().buffer,0,0,w,h-32)
    local state,err=side2.ui.mount("keymap",{x=0,y=h-32,w=w,h=32},SIDE2_UI_DIR.."/keymap_modal.lua")
    assert(not err and not state.message,err or state.message);s.frame=s.frame+1
    if s.frame==1 then input.text(id,"]f")
    elseif s.frame==2 then assert(api.info().cursor==8);input.text(id,"]f")
    elseif s.frame==3 then assert(api.info().cursor==source:find("int two",1,true)-1);input.text(id,"[fcc")
    elseif s.frame==4 then assert(state.mode=="INSERT" and editor.snapshot():match("// note\n\nint two"));print("syntax motion and cc verified") end
 end
}
