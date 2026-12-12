#version 450
layout(location=0) in vec2 uv;
layout(location=0) out vec4 color;
layout(binding=0) uniform sampler2D src_tex;
layout(binding=1) uniform sampler2D prev_tex;
layout(push_constant) uniform Controls {vec2 resolution; float time; float dt; vec4 cursor; float u[8];} p;

void main() {
    vec4 source = texture(src_tex, uv);
    vec2 centered = uv * 2.0 - 1.0;
    float corners = smoothstep(0.36, 2.0, dot(centered, centered));
    color = vec4(source.rgb * (1.0 - 0.20 * clamp(p.u[0], 0.0, 1.0) * corners), source.a);
}
