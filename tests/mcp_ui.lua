local root=os.getenv("SIDE2_ROOT");local base=dofile(root.."/lua/ui/init.lua");local draw=base.draw
local input=dofile(root.."/tests/sdl_input.lua")
local stage=os.getenv("SIDE2_STAGE")
base.draw=function(s,w,h,id)
    draw(s,w,h,id);s.frame=(s.frame or 0)+1
    local info=side2.state.info()
    if stage=="navigate" then
        local dir=os.getenv("SIDE2_GATE_DIR")
        if s.frame==1 then
            assert(io.open(dir.."/nav-ready","w")):close()
            local ffi=require("ffi");ffi.cdef("int usleep(unsigned int);")
            for _=1,400 do
                local file=io.open(dir.."/nav-sent","r");if file then file:close();break end
                ffi.C.usleep(5000)
            end
        elseif info.path==dir.."/destination.txt" then
            assert(info.cursor==5 and info.focus=="editor");print("navigation verified")
        end
        return
    end
    local p=side2.ui.state("question").prompt
    if s.frame==1 then
        assert(info.annotations==1 and p and #p.options==3)
        if stage=="cancel" then input.key(id,41)
        elseif stage=="click" then
            local button=math.max(info.line+3,math.min(52,math.floor((h-40-2*info.line)/4)))
            local top=(h-math.min(h,2*info.line+4*button+16))/2
            input.click(id,w/2,top+8+info.line+1.5*button,w,h)
        else input.key(id,31) end
    elseif s.frame==2 then assert(not side2.state.prompt());print("annotation and native prompt choice verified") end
end
return base
