#include <metal_stdlib>
using namespace metal;

// Dev mode's "Flow" background: a grid of small monospaced characters whose glyph at each cell
// is picked from a brightness ramp driven by a smooth animated flow field, so the field reads
// as ASCII-art fluid (swirls and waves), not as random letters. One full-screen triangle; the
// glyphs come from a small atlas texture made on the CPU once.
//
// Uniforms (u[]):
//  0 width (pt)   1 height (pt)   2 field time   3 strength
//  4 idle   5 scan   6 scanFlow   7 bloom   8 bloomRadius (pt)
//  9 focus.x  10 focus.y  11 pixels per point
//  12 cell width (pt)  13 cell height (pt)  14 glyph count  15 dimmed leading width (pt)
//  16..18 tint A   19..21 tint B   22 still   23 mask count   24.. masks (x, y, w, h), up to 16

struct FlowOut {
    float4 position [[position]];
};

vertex FlowOut flowVertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    FlowOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

static float flowHash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// The flow field: layered sine waves on a domain warped by more sine waves. Thin bright crests
// come from the contour bands of the warped sum; a soft base keeps the troughs faintly textured.
static float field(float2 p, float t) {
    float2 q = p / 150.0;
    q += 0.55 * float2(sin(q.y * 1.3 + t * 0.35), cos(q.x * 1.1 - t * 0.29));
    q += 0.30 * float2(sin(q.y * 2.7 - t * 0.21 + 1.7), cos(q.x * 2.3 + t * 0.26));
    float v = sin(q.x * 1.7 + t * 0.40)
            + sin(q.y * 2.1 - t * 0.33 + sin(q.x * 0.9))
            + 0.6 * sin((q.x + q.y) * 1.3 + t * 0.50);
    float crest = pow(1.0 - abs(sin(v * 1.35)), 5.0);
    float base = 0.5 + 0.5 * (v / 2.6);
    return clamp(crest * 0.85 + base * 0.22, 0.0, 1.0);
}

fragment float4 flowFragment(FlowOut in [[stage_in]], constant float *u [[buffer(0)]],
                             texture2d<float> atlas [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float scale = u[11];
    float2 pix = in.position.xy / scale;
    float2 cellSize = float2(u[12], u[13]);
    float2 cell = floor(pix / cellSize);
    float2 local = fract(pix / cellSize);
    float2 centre = (cell + 0.5) * cellSize;

    float idle = u[4], scan = u[5], scanFlow = u[6], bloom = u[7];
    float2 focus = float2(u[9], u[10]);
    // The field clock already runs faster while scanning (see ModeClock.fieldTime).
    float t = u[2];

    // While scanning, the field turns around the scan control and pours in toward it.
    float2 d = centre - focus;
    float r = length(d);
    float2 p = centre;
    float spiral = 0.0;
    if (scan > 0.001) {
        // Turn the field around the control, and lay a two-armed spiral over it whose arms
        // travel inward as the scan runs.
        float a = scan * 0.9 * exp(-r / 420.0);
        float2 rd = float2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a));
        p = focus + rd;
        float arms = sin(r / 34.0 + 2.0 * atan2(d.y, d.x) + scanFlow * 5.0);
        spiral = scan * exp(-r / 650.0) * pow(max(arms, 0.0), 6.0) * smoothstep(30.0, 110.0, r);
    }
    float b = field(p, t) + spiral * 0.75;
    b *= 0.75 + 0.25 * idle + 0.35 * scan * exp(-r / 500.0);

    // A scan's end sends one wave out from the control.
    if (bloom > 0.001) {
        float w = (r - u[8]) / 46.0;
        b += bloom * 0.9 * exp(-w * w);
    }
    b = clamp(b, 0.0, 1.0);

    // Ramp: ' ' . : - = + * # % @   (0...9), with a few code glyphs (10...16) mixed into the
    // middle levels so the texture reads as code.
    int level = clamp(int(b * 10.0), 0, 9);
    if (level == 0) return float4(0.0);
    int glyph = level;
    float h = flowHash(cell + floor(t * 0.15) * 0.37);
    if (level >= 3 && level <= 6 && h < 0.10) glyph = 10 + int(h * 70.0) % 7;

    float count = u[14];
    float2 uv = float2((float(glyph) + local.x) / count, local.y);
    float ink = atlas.sample(s, uv).r;

    float3 tintA = float3(u[16], u[17], u[18]);
    float3 tintB = float3(u[19], u[20], u[21]);
    float3 rgb = mix(tintA, tintB, smoothstep(0.35, 1.0, b));
    float alpha = ink * u[3] * (0.25 + 0.75 * b);
    // Quieter under the sidebar so its labels stay clear.
    if (pix.x < u[15]) alpha *= 0.35;
    // And much quieter under panels and cards, with a soft edge.
    int masks = int(u[23]);
    float under = 0.0;
    for (int i = 0; i < 16; i++) {
        if (i >= masks) break;
        float2 o = float2(u[24 + i * 4], u[25 + i * 4]);
        float2 hs = float2(u[26 + i * 4], u[27 + i * 4]) * 0.5;
        float2 q = abs(pix - (o + hs)) - hs;
        float sd = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
        under = max(under, 1.0 - smoothstep(-14.0, 10.0, sd));
    }
    alpha *= mix(1.0, 0.1, under);
    return float4(rgb * alpha, alpha);
}
