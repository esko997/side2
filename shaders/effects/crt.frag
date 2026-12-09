#version 450
layout(location=0) in vec2 uv;
layout(location=0) out vec4 color;
layout(binding=0) uniform sampler2D src_tex;
layout(binding=1) uniform sampler2D prev_tex;
layout(push_constant) uniform Controls {vec2 resolution; float time; float dt; vec4 cursor; float u[8];} p;
void main(){
 vec2 q=uv*2-1;
 vec2 bent=q*(1+0.025*q.yx*q.yx)*0.5+0.5;
 if(any(lessThan(bent,vec2(0))) || any(greaterThan(bent,vec2(1)))){color=vec4(0,0,0,1);return;}
 vec4 c=texture(src_tex,bent);
 vec3 glow=texture(src_tex,bent+vec2(1.5,0)/p.resolution).rgb;
 float scan=0.94+0.06*cos(3.14159*bent.y*p.resolution.y);
 color=vec4((c.rgb+0.035*glow)*scan*(0.96-0.12*dot(q,q)),c.a);
}
