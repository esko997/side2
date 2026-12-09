local root=os.getenv("SIDE2_ROOT");local base=dofile(root.."/lua/ui/init.lua");local draw=base.draw
local input=dofile(root.."/tests/sdl_input.lua");local path=os.getenv("SIDE2_GATE_DIR").."/language.cpp"
base.draw=function(s,w,h,id)
    draw(s,w,h,id);s.frame=(s.frame or 0)+1
    local editor=side2.editor;local state=side2.ui.state("keymap")
    if s.frame==1 then local f=assert(io.open(path,"w"));f:write("🌱bad\nαβhere");f:close();editor.open(path);input.text(id,"K")
    elseif s.frame==2 then assert(side2.state.info().diagnostics==1 and state.hover=="mock hover")
        input.key(id,41);input.text(id,"gd")
    elseif s.frame==3 then assert(side2.state.info().cursor==12);input.key(id,44,0x40)
    elseif s.frame==4 then assert(state.completions[1].label=="result");input.key(id,40)
    elseif s.frame==5 then assert(editor.snapshot():find("αβResulthere",1,true));print("diagnostics, hover, definition and completion UI verified") end
end
return base
