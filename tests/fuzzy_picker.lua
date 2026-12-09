local root=os.getenv("SIDE2_ROOT")
local base=dofile(root.."/lua/ui/init.lua");local draw=base.draw
local input=dofile(root.."/tests/sdl_input.lua")
local path=os.getenv("SIDE2_GATE_DIR").."/picker_fixture.cpp"
base.draw=function(s,w,h,id)
    draw(s,w,h,id);s.frame=(s.frame or 0)+1
    if s.frame==1 then
        local f=assert(io.open(path,"w"));f:write("first\n  needle here");f:close()
        input.key(id,19,0x40);input.text(id,"pckrfixture");input.key(id,40)
    elseif s.frame==2 then
        assert(side2.state.info().path==path);input.key(id,9,0x41);input.text(id,"needle");input.key(id,40)
    elseif s.frame==3 then
        assert(side2.state.info().cursor==8);print("fuzzy file and grep jump verified")
    end
end
return base
