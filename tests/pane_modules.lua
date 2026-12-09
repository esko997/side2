local root=os.getenv("SIDE2_ROOT")
local input=dofile(root.."/tests/sdl_input.lua")
local api,ui=side2.state,side2.ui
local path=os.getenv("SIDE2_GATE_DIR").."/probe.lua"
local valid="return {init=function(s) s.n=0 end, draw=function(s) s.n=s.n+1 end}"
local function write(src) local f=assert(io.open(path,"w"));f:write(src);f:close() end
return {
 init=function(s)
    write(valid);s.one=api.terminal();s.two=api.terminal();api.terminal(s.one);s.buf=api.buffer();s.phase=1
 end,
 draw=function(s,w,h,id)
    local r={x=0,y=0,w=w,h=40}
    local timeline,te=ui.mount("timeline",r)
    local probe,err=ui.mount("probe",{x=5,y=60,w=200,h=32},path)
    assert(not te and #api.sessions()==2)
    side2.draw.terminal(api.info().session,0,100,w,h-100)
    if s.phase==1 then
        s.timeline,s.probe=timeline,probe
        input.click(id,130,16,w,h);s.phase=2
    elseif s.phase==2 then
        assert(api.info().session==s.two,"timeline mark did not switch the PTY")
        write("return {");input.key(id,21,0x41);s.phase=3
    elseif s.phase==3 then
        assert(err and s.probe==probe and s.timeline==timeline and api.info().session==s.two)
        write(valid);input.key(id,21,0x41);s.phase=4
    elseif s.phase==4 then
        assert(not err and probe==s.probe and probe.n>=3 and #api.sessions()==2)
        print("pane state, isolated syntax error, sibling and timeline switch verified");s.phase=5
    end
 end
}
