#version 450
layout(binding=0) uniform sampler2D atlas;
layout(location=0) in vec2 uv;
layout(location=1) in vec2 pos;
layout(location=2) flat in vec2 size;
layout(location=3) flat in vec4 color;
layout(location=4) flat in float radius;
layout(location=0) out vec4 outColor;
void main() {
    float alpha = 1.0;
    if (radius < 0) alpha = texture(atlas,uv).r;
    else if (radius > 0) {
        float r = min(radius, min(size.x,size.y)*0.5);
        vec2 d = abs(pos-size*0.5)-size*0.5+r;
        alpha = clamp(0.5-(length(max(d,0))+min(max(d.x,d.y),0)-r),0,1);
    }
    outColor = vec4(color.rgb, color.a*alpha);
}
