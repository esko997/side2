#version 450
layout(location=0) in vec4 bounds;
layout(location=1) in vec4 tex;
layout(location=2) in uint tint;
layout(location=3) in vec2 shape; // negative radius selects atlas; y is italic shear
layout(location=4) in uvec2 material;
layout(location=5) in float width;
layout(location=5) flat out vec4 secondary;
layout(location=6) flat out uint kind;
layout(location=7) flat out float stroke;
layout(location=8) flat out vec4 endpoints;
layout(push_constant) uniform Window { vec2 extent; } window;
layout(location=0) out vec2 uv;
layout(location=1) out vec2 pos;
layout(location=2) flat out vec2 size;
layout(location=3) flat out vec4 color;
layout(location=4) flat out float radius;
void main() {
    vec2 corner = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
    pos = corner * bounds.zw;
    vec2 px = bounds.xy + pos + vec2((1.0-corner.y)*shape.y, 0);
    gl_Position = vec4(px/window.extent*2.0-1.0,0,1);
    uv = mix(tex.xy,tex.zw,corner);
    size = bounds.zw;
    color = unpackUnorm4x8(tint).abgr;
    radius = shape.x; kind=material.y; secondary=unpackUnorm4x8(material.x).abgr;
    stroke=width; endpoints=tex*bounds.zwzw;
}
