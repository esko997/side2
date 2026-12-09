#version 450
layout(location=0) in vec2 uv;
layout(location=0) out vec4 color;
layout(binding=0) uniform sampler2D src_tex;
layout(binding=1) uniform sampler2D prev_tex;
layout(push_constant) uniform Controls {vec2 resolution; float time; float dt; vec4 cursor; float u[8];} p;
void main(){
 vec4 fresh=texture(src_tex,uv), prior=texture(prev_tex,uv);
 float decay=exp(-max(p.dt,0.001)*10.0);
 color=max(fresh,prior*decay*(0.995+0.005*sin(p.time)));
}
