if os.getenv("SIDE2_STAGE")=="crt" then
    local app=dofile(os.getenv("SIDE2_ROOT").."/lua/ui/init.lua")
    local init=app.init
    app.init=function(s) init(s);app.on_crt(s);assert(s.crt) end
    return app
end
local input=dofile(os.getenv("SIDE2_ROOT").."/tests/sdl_input.lua")
local path=os.getenv("SIDE2_GATE_DIR").."/test.frag"
local src=[[
#version 450
layout(location=0) in vec2 uv;
layout(binding=0) uniform sampler2D src_tex;
layout(binding=1) uniform sampler2D prev_tex;
layout(push_constant) uniform PC{vec2 size;float time;float dt;vec4 cursor;float u[8];} p;
layout(location=0) out vec4 color;
void main(){color=vec4(p.u[0],p.cursor.x/10.,texture(src_tex,uv).b,1);}
]]
local function write(text)local f=assert(io.open(path,"w"));f:write(text);f:close() end
return {
 init=function(s) s.frame=0;write(src) end,
 draw=function(s,w,h,id)
    s.frame=s.frame+1
    local n=s.frame
    local d=side2.draw
    local scoped=n>=2
    if scoped then
        local file=n==2 and "shaders/effects/crt.frag" or path
        d.push_clip(0,0,w/2,h/2)
        d.push_shader(file,{u0=n>=5 and 0.8 or 0.3,cursor={x=7}})
    end
    d.rect(0,0,w,h,0x8844bbff)
    if scoped then d.pop_shader();d.pop_clip() end
    if n==3 then -- the recorded scope is compiled after draw; change on the next frame
        input.key(id,21,0x41)
    elseif n==4 then
        write("#version 450\ninvalid shader");input.key(id,21,0x41)
    elseif n==5 then
        assert(side2.state.info().notice:find("error"))
        write(src:gsub("p.u%[0%]","texture(prev_tex,uv).r*0.5"):gsub("texture%(src_tex,uv%).b","0.0"))
        input.key(id,21,0x41)
    elseif n==8 then print("uniform and history verified") end
 end
}
