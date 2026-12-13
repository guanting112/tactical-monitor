// Metal shaders, compiled at run time (the Command Line Tools have no offline `metal` compiler).
//
// Passes per frame:
//   1. quad_vs / quad_fs   instanced quads (solid, or sprites from the coverage atlas) -> scene texture
//   2. downsample          scene -> half-size texture (box filter), then two MPS gaussian blurs = halation
//   3. composite_fs        background + scene + halation + vignette -> drawable
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Quad {
    packed_float2 o, a, b;
    packed_float4 uv;       // atlas rectangle in texels, z == 0: solid
    packed_float4 clip;     // min x, min y, max x, max y
    uint color;
    uint pad;
};
struct QuadU { float2 viewport; float2 atlasSize; };
struct QOut {
    float4 pos [[position]];
    float2 local;                   // solid: position inside the quad, px; sprite: atlas texel
    float2 size [[flat]];
    float4 color [[flat]];
    float4 clip [[flat]];
    float sprite [[flat]];
};

vertex QOut quad_vs(uint vid [[vertex_id]], uint iid [[instance_id]],
                    const device Quad* quads [[buffer(0)]], constant QuadU& u [[buffer(1)]]) {
    Quad q = quads[iid];
    float2 c = float2(float(vid & 1u), float(vid >> 1));
    float2 a = q.a, b = q.b, o = q.o;
    float4 uv = q.uv;
    QOut out;
    float2 p;
    if (uv.z > 0.0) {
        p = o + a * c.x + b * c.y;
        out.local = uv.xy + c * uv.zw;
        out.size = float2(0.0);
        out.sprite = 1.0;
    } else {
        // grow the quad by half a pixel on every side; the fragment shader turns the distance
        // to the true edge into coverage, so pixel-aligned edges stay sharp and slanted ones are smooth
        float la = max(length(a), 1e-4), lb = max(length(b), 1e-4);
        float2 l = c * (float2(la, lb) + 1.0) - 0.5;
        p = o + a / la * l.x + b / lb * l.y;
        out.local = l;
        out.size = float2(la, lb);
        out.sprite = 0.0;
    }
    out.pos = float4(p.x / u.viewport.x * 2.0 - 1.0, 1.0 - p.y / u.viewport.y * 2.0, 0.0, 1.0);
    out.color = float4(float(q.color & 255u), float((q.color >> 8) & 255u),
                       float((q.color >> 16) & 255u), float(q.color >> 24)) / 255.0;
    out.clip = q.clip;
    return out;
}

fragment float4 quad_fs(QOut in [[stage_in]], constant QuadU& u [[buffer(0)]],
                        texture2d<float> atlas [[texture(0)]]) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float cov;
    if (in.sprite > 0.5) {
        cov = atlas.sample(lin, in.local / u.atlasSize).r;
    } else {
        float2 d = min(in.local, in.size - in.local) + 0.5;
        cov = saturate(d.x) * saturate(d.y);
    }
    float2 p = in.pos.xy;
    float2 c0 = saturate(p - in.clip.xy + 0.5), c1 = saturate(in.clip.zw - p + 0.5);
    float a = in.color.a * cov * c0.x * c0.y * c1.x * c1.y;
    return float4(in.color.rgb * a, a);
}

kernel void downsample(texture2d<float, access::read> src [[texture(0)]],
                       texture2d<float, access::write> dst [[texture(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    uint dw = dst.get_width(), dh = dst.get_height();
    if (gid.x >= dw || gid.y >= dh) return;
    uint sw = src.get_width(), sh = src.get_height();
    float2 r = float2(sw, sh) / float2(dw, dh);
    uint x0 = min(uint(float(gid.x) * r.x), sw - 1), x1 = clamp(uint(float(gid.x + 1) * r.x), x0 + 1, sw);
    uint y0 = min(uint(float(gid.y) * r.y), sh - 1), y1 = clamp(uint(float(gid.y + 1) * r.y), y0 + 1, sh);
    float4 acc = 0.0;
    for (uint y = y0; y < y1; y++) for (uint x = x0; x < x1; x++) acc += src.read(uint2(x, y));
    dst.write(acc / float((x1 - x0) * (y1 - y0)), gid);
}

struct CompU {
    float2 viewport;    // target size, px
    float2 drift;       // anti burn-in offset, px
    float glowNear;     // strength of the tight halation
    float glowFar;      // strength of the wide halation
    float flash;        // 0...1 red wash for the alarm
    float mono;         // 1 for the black-and-white theme
};
struct FSOut { float4 pos [[position]]; float2 uv; };

vertex FSOut fs_vs(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
    FSOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

fragment float4 composite_fs(FSOut in [[stage_in]], constant CompU& u [[buffer(0)]],
                             texture2d<float> scene [[texture(0)]],
                             texture2d<float> glowA [[texture(1)]], texture2d<float> glowB [[texture(2)]]) {
    constexpr sampler lin(filter::linear, address::clamp_to_zero);
    const float3 bg = float3(6.0, 4.0, 5.0) / 255.0;
    float2 px = in.pos.xy;
    float2 sp = px - u.drift;
    float3 col = bg;
    int2 ip = int2(floor(sp));
    if (ip.x >= 0 && ip.y >= 0 && ip.x < int(scene.get_width()) && ip.y < int(scene.get_height())) {
        float4 s = scene.read(uint2(ip));
        col = col * (1.0 - s.a) + s.rgb;
    }
    // halation: the blurred scene screened over itself
    float2 guv = sp / u.viewport;
    float3 g = glowA.sample(lin, guv).rgb * u.glowNear + glowB.sample(lin, guv).rgb * u.glowFar;
    g += float3(0.89, 0.11, 0.09) * u.flash * 0.10;
    col = 1.0 - (1.0 - col) * (1.0 - saturate(g));
    // soft vignette
    float2 e = (px / u.viewport - 0.5) * float2(1.0, 1.1);
    col *= 1.0 - 0.38 * saturate((length(e) - 0.48) / 0.4);
    if (u.mono > 0.5) {
        // Black and white. Plain luminance would leave the reds and blues far dimmer than the
        // greens, so it is blended with the brightest channel: saturated colours stay bright.
        float luma = dot(col, float3(0.2126, 0.7152, 0.0722));
        float peak = max(col.r, max(col.g, col.b));
        col = float3(mix(luma, peak, 0.62));
    }
    return float4(col, 1.0);
}
"""
