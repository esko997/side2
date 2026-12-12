#version 450
layout(location=0) in vec2 uv;
layout(location=0) out vec4 color;
layout(binding=0) uniform sampler2D src_tex;
layout(binding=1) uniform sampler2D prev_tex;
layout(push_constant) uniform Controls {vec2 resolution; float time; float dt; vec4 cursor; float u[8];} p;

void main() {
    vec4 source = texture(src_tex, uv);
    vec2 inset = min(uv, 1.0 - uv) * p.resolution;
    float edge = 1.0 - smoothstep(0.0, 9.0, min(inset.x, inset.y));
    vec3 accent = vec3(p.u[1], p.u[2], p.u[3]);
    color = vec4(mix(source.rgb, accent, edge * 0.38 * clamp(p.u[0], 0.0, 1.0)), source.a);
}
