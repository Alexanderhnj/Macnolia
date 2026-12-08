#include <metal_stdlib>
using namespace metal;

// The particle field, drawn entirely on the GPU. Every mote is found by hashing grid cells
// around the pixel, so the cost per pixel is fixed (a few dozen cheap evaluations) whatever
// the number of motes, and the CPU only sends a handful of numbers per frame.

static float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float2 hash22(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

// A soft round glow with no hard core.
static float mote(float d, float r) {
    float x = d / r;
    return exp(-x * x * 1.6);
}

// One depth layer of drifting motes. `vel` is the drift in points per second.
static float driftLayer(float2 p, float t, float cell, float2 vel, float radius, float seed, float density) {
    float2 q = p - vel * t;
    float2 base = floor(q / cell);
    float acc = 0.0;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            float2 id = base + float2(i, j);
            if (hash12(id + seed * 1.7) > density) continue;
            float2 h = hash22(id + seed);
            float ph = hash12(id + seed * 3.1) * 6.2831;
            float2 pos = (id + 0.15 + 0.7 * h) * cell
                       + float2(sin(t * 0.31 + ph), cos(t * 0.23 + ph * 1.3)) * cell * 0.18;
            float twinkle = 0.65 + 0.35 * sin(t * (0.7 + h.x) + ph);
            acc += mote(length(q - pos), radius) * twinkle;
        }
    }
    return acc;
}

// Motes on a log-polar grid around `focus`. As `flow` grows they move inward; as it shrinks,
// outward. Near the centre the cells shrink, so the stream gathers like water into a drain.
// `twist` bends the grid into logarithmic spirals (0 is straight spokes), `spin` turns it, and
// `arms` (0...1) gathers the motes into two spiral arms, as in a galaxy.
static float polarLayer(float2 p, float2 focus, float flow, float radius, float seed, float rmin, float rmax, float density,
                        float stretch, float twist, float spin, float arms) {
    const float sectors = 44.0;
    const float k = 5.5;
    float2 d = p - focus;
    float r = max(length(d), 1.0);
    float lr = log(r);
    float theta = atan2(d.y, d.x) + twist * lr + spin;
    float u = (theta / 6.2831 + 0.5) * sectors;
    float v = lr * k + flow;
    float2 base = floor(float2(u, v));
    float acc = 0.0;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            float2 id = base + float2(i, j);
            float2 key = float2(fmod(fmod(id.x, sectors) + sectors, sectors), id.y);
            if (hash12(key + seed * 1.9) > density) continue;
            float2 h = hash22(key + seed);
            float spiral = ((id.x + 0.2 + 0.6 * h.x) / sectors - 0.5) * 6.2831;
            float pr = exp((id.y + 0.2 + 0.6 * h.y - flow) / k);
            float ang = spiral - twist * log(pr) - spin;
            float2 pos = focus + float2(cos(ang), sin(ang)) * pr;
            float fade = smoothstep(rmin, rmin * 2.2, pr) * (1.0 - smoothstep(rmax * 0.65, rmax, pr));
            float arm = mix(1.0, 1.8 * pow(0.5 + 0.5 * cos(2.0 * spiral), 4.0), arms);
            // Stretched along the spiral's path, so the motes read as streaks in motion.
            float2 radial = normalize(pos - focus);
            float2 dir = normalize(radial - twist * float2(-radial.y, radial.x));
            float2 dv = p - pos;
            float along = dot(dv, dir);
            float2 across = dv - along * dir;
            float dist = sqrt(along * along / (stretch * stretch) + dot(across, across));
            acc += mote(dist, radius * (0.6 + 0.4 * smoothstep(rmin, rmax * 0.5, pr))) * fade * arm;
        }
    }
    return acc;
}

// A 3 by 5 dot font for 0-9 and A-F, one row of three bits per line, top row first.
constant ushort hexFont[16] = {
    0x7B6F, 0x2C97, 0x73E7, 0x73CF, 0x5BC9, 0x79CF, 0x79EF, 0x7249,
    0x7BEF, 0x7BCF, 0x2BED, 0x6BAE, 0x7927, 0x6B6E, 0x79E7, 0x79E4
};

// Falling columns of dot-matrix hex digits. Each column has its own speed and trail; the
// digits under a trail change now and then. Returns the light and, in `head`, how much of it
// is the bright leading digit.
static float rain(float2 p, float2 size, float t, float density, float boost, thread float &head) {
    const float cw = 15.0;
    const float ch = 20.0;
    const float pitch = 3.4;
    float col = floor(p.x / cw);
    float cs = hash12(float2(col, 7.0));
    if (cs > density * 0.75) { head = 0.0; return 0.0; }
    float rows = ceil(size.y / ch);
    // `t` is rain's own clock, which already runs faster while scanning.
    float speed = 2.2 + 5.0 * hash12(float2(col, 19.0));
    float trail = 7.0 + 14.0 * hash12(float2(col, 31.0));
    float cycle = rows + trail + 10.0 + 30.0 * hash12(float2(col, 43.0));
    float row = floor(p.y / ch);
    float headRow = fmod(t * speed + cs * 977.0, cycle) - trail;
    float behind = headRow - row;
    if (behind < 0.0 || behind > trail) { head = 0.0; return 0.0; }
    float fade = pow(1.0 - behind / trail, 1.6);
    float g = floor(hash12(float2(col * 3.1 + row, floor(t * (1.5 + 3.0 * cs) + row * 0.37))) * 16.0);
    float2 local = p - float2(col * cw, row * ch) - float2((cw - pitch * 3.0) * 0.5, (ch - pitch * 5.0) * 0.5);
    float2 cell = floor(local / pitch);
    if (cell.x < 0.0 || cell.x > 2.0 || cell.y < 0.0 || cell.y > 4.0) { head = 0.0; return 0.0; }
    int bit = 14 - int(cell.y) * 3 - int(cell.x);
    if (((hexFont[int(g)] >> bit) & 1) == 0) { head = 0.0; return 0.0; }
    float2 c = (cell + 0.5) * pitch;
    float lit = exp(-pow(length(local - c) / (pitch * 0.42), 2.0) * 1.4);
    head = behind < 1.0 ? 1.0 : 0.0;
    return lit * fade * (behind < 1.0 ? 1.6 : 0.75);
}

// Uniforms, as a flat array of floats (see ParticleRenderer.swift for the order).
// 0 size.x, 1 size.y, 2 time, 3 density, 4 idle, 5 scan, 6 scanFlow, 7 bloom, 8 bloomFlow,
// 9 strength, 10 focus.x, 11 focus.y, 12 scale, 13 sparkCount, 14..17 tintA, 18..21 tintB,
// 22.. sparks as (x, y, age) triples, at most 6, padded to 40; 40 style (0 pollen, 1 galaxy,
// 2 rain), 41 bloom spin, 42 galaxy centre x, 43 galaxy centre y, 44 pointer x, 45 pointer y,
// 46 pointer presence (0...1).

struct VertexOut {
    float4 position [[position]];
};

vertex VertexOut particleVertex(uint vid [[vertex_id]]) {
    // One triangle that covers the whole view.
    float2 p = float2((vid << 1) & 2, vid & 2);
    VertexOut out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment float4 particleFragment(VertexOut in [[stage_in]], constant float *u [[buffer(0)]]) {
    float2 position = in.position.xy / u[12];
    float2 size = float2(u[0], u[1]);
    float time = u[2];
    float density = u[3];
    float idleWeight = u[4], scanWeight = u[5], scanFlow = u[6], bloomWeight = u[7], bloomFlow = u[8];
    float strength = u[9];
    float2 focus = float2(u[10], u[11]);
    int sparkCount = int(u[13]);
    float3 tintA = float3(u[14], u[15], u[16]);
    float3 tintB = float3(u[18], u[19], u[20]);

    int style = int(u[40]);
    float bloomSpin = u[41];
    float2 core = float2(u[42], u[43]);
    float2 pointer = float2(u[44], u[45]);
    float presence = u[46];

    // The pointer parts the idle motes like a hand through still air, and warms them a little.
    float2 toP = position - pointer;
    float dP = length(toP);
    float near = presence * exp(-dP * dP / (130.0 * 130.0));
    float2 parted = position - (dP > 0.5 ? toP / dP : float2(0.0)) * near * 34.0;

    float a = 0.0;
    float mixB = 0.0;
    float rmax = length(size) * 0.62;

    if (style == 2) {
        // Rain: dot-matrix digits fall; faster and brighter while scanning.
        float head = 0.0;
        float r = rain(position, size, time, density, scanWeight, head);
        a += r * (0.55 + 0.45 * scanWeight + 0.3 * bloomWeight);
        mixB += r * head;
    } else if (style == 1) {
        if (idleWeight > 0.001) {
            // A slow spiral galaxy: dust in two arms turning around a soft core, faint stars behind.
            float spin = time * 0.04;
            float dust = polarLayer(parted, core, time * 0.075, 1.7, 13.0, 18.0, rmax * 1.25, min(1.0, density * 1.4), 2.2, 1.15, spin, 1.0);
            float glow = polarLayer(parted, core, time * 0.055, 4.2, 29.0, 30.0, rmax, density * 0.5, 1.6, 1.15, spin, 0.7);
            float stars = driftLayer(parted, time, 90.0, float2(1.6, -3.4), 1.4, 41.0, density * 0.5);
            float2 dc = position - core;
            float rc = length(dc);
            float coreGlow = exp(-pow(rc / 120.0, 2.0)) * 0.35;
            // A soft nebula along the same two arms as the dust.
            float th = atan2(dc.y, dc.x) + 1.15 * log(max(rc, 1.0)) + spin;
            float nebula = pow(0.5 + 0.5 * cos(2.0 * th), 4.0) * exp(-rc / (rmax * 0.3)) * smoothstep(10.0, 70.0, rc) * 0.32;
            a += idleWeight * (dust * 0.6 + glow * 0.4 + stars * 0.3 + coreGlow + nebula);
            mixB += idleWeight * (glow * 0.4 + coreGlow + nebula);
        }
        if (scanWeight > 0.001) {
            // The stream curves in toward the scan control like water round a drain.
            float s = polarLayer(position, focus, scanFlow, 2.6, 51.0, 70.0, rmax, density * 0.55, 2.8, 0.85, 0.0, 0.0);
            a += scanWeight * s;
            mixB += scanWeight * s * 0.4;
        }
        if (bloomWeight > 0.001) {
            // Swirl and bloom: the motes spiral outward and fade.
            float b = polarLayer(position, focus, bloomFlow, 3.4, 77.0, 40.0, rmax * 1.2, min(1.0, density * 1.3), 1.8, 0.9, bloomSpin, 0.0);
            a += bloomWeight * b * 1.3;
            mixB += bloomWeight * b * 1.3;
        }
    } else {
        if (idleWeight > 0.001) {
            float far = driftLayer(parted, time, 70.0, float2(3.0, -8.0), 1.9, 11.0, density * 0.75);
            float mid = driftLayer(parted, time, 118.0, float2(-4.0, -13.0), 3.2, 23.0, density);
            float close = driftLayer(parted, time, 210.0, float2(6.0, -19.0), 9.0, 37.0, density * 0.7);
            a += idleWeight * (far * 0.35 + mid * 0.75 + close * 0.32);
            mixB += idleWeight * (mid * 0.75 + close * 0.32);
        }
        if (scanWeight > 0.001) {
            float s = polarLayer(position, focus, scanFlow, 2.6, 51.0, 70.0, rmax, density * 0.55, 2.6, 0.0, 0.0, 0.0);
            a += scanWeight * s;
            mixB += scanWeight * s * 0.4;
        }
        if (bloomWeight > 0.001) {
            float b = polarLayer(position, focus, bloomFlow, 3.4, 77.0, 40.0, rmax * 1.2, min(1.0, density * 1.3), 1.8, 0.0, 0.0, 0.0);
            a += bloomWeight * b * 1.3;
            mixB += bloomWeight * b * 1.3;
        }
    }

    for (int n = 0; n < sparkCount && n < 6; n++) {
        float2 o = float2(u[22 + n * 3], u[23 + n * 3]);
        float age = u[24 + n * 3];
        if (age < 0.0 || age > 0.9) continue;
        if (length(position - o) > 60.0) continue;
        float k = age / 0.9;
        float travel = 4.0 + (1.0 - pow(1.0 - k, 3.0)) * 34.0;
        float seedAngle = hash12(o) * 6.2831;
        for (int j = 0; j < 7; j++) {
            float ang = seedAngle + float(j) * 0.8976;
            float2 pt = o + float2(cos(ang), sin(ang)) * travel;
            a += mote(length(position - pt), 2.6 * (1.0 - k * 0.5)) * (1.0 - k) * 1.6;
        }
    }

    a *= 1.0 + near * 0.45 * idleWeight;
    mixB += near * a * 0.3;
    float alpha = clamp(a * strength, 0.0, 1.0);
    float t = clamp(mixB / max(a, 0.0001), 0.0, 1.0);
    float3 rgb = mix(tintA, tintB, t);
    return float4(rgb * alpha, alpha);
}
