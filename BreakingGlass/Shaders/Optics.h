//  What the surface of the glass does to light. Chips, scratches and rough breaks are here too.

#ifndef Optics_h
#define Optics_h

#include <metal_stdlib>
using namespace metal;

/// Four random numbers from 0 to 1.
static inline float4 dice(uint n)
{
    uint4 v = uint4(n, n + 71, n + 1009, n + 40503) * 747796405u + 2891336453u;
    v = ((v >> ((v >> 28) + 4)) ^ v) * 277803737u;
    return float4((v >> 22) ^ v) / 4294967295.0;
}

static inline float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

/// The small bumps of a side. They only bend light; the shape stays flat.
static inline float3 bumpy(float3 normal, float3 p, uint plane, float seed)
{
    if (plane < 2) {
        // Float glass is almost perfect. A trace of waviness makes long reflections swim.
        float3 q = p * 2.1 + seed * 17;
        return normalize(normal + 0.0035 * float3(sin(q.x + 1.7 * q.y), sin(q.y * 1.3 - q.x), 0));
    }
    if ((plane - 2) % 3 != 0) return normal;
    // A break runs through glass in arcs, like the lines on a shell. All arcs of a side share one middle.
    float2 dice = float2(hash(float2(plane, seed)), hash(float2(seed, plane + 7.0)));
    float3 away = p - float3((dice - 0.5) * 2.4, dice.x > 0.5 ? 0.35 : -0.35);
    float r = length(away);
    float3 across = away / r;
    across -= normal * dot(across, normal);
    float ripple = 0.11 * sin(r * 17 + 4 * sin(r * 3.1 + seed * 9)) + 0.03 * sin(r * 47 + seed * 31);
    return normalize(normal + across * ripple);
}

/// How rough a broken side is here. A break starts like a mirror. As it gets faster it leaves a frosted band ("mist")
/// and then fine ridges ("hackle"). 0 = mirror, 1 = fully frosted.
static inline float roughness(float3 p, uint plane, float seed, float2 fromHit, float amount)
{
    if (plane < 2 || (plane - 2) % 3 != 0) return 0;
    float2 dice = float2(hash(float2(plane * 1.7, seed + 3.0)), hash(float2(seed * 5.0, plane + 19.0)));
    // The border between smooth and frosted is curved, and one face of the glass always breaks rougher.
    float r = length(fromHit), z = dice.y > 0.5 ? p.z : -p.z;
    float way = dice.x * 1.3 + min(r * 0.06, 0.4) + 4.5 * z + 0.16 * sin(r * 5 + dice.y * 20) + 0.07 * sin(r * 17 + dice.x * 50);
    return smoothstep(0.85, 1.75, way) * amount;
}

/// Soft random hills, about one per unit.
static inline float hills(float2 p)
{
    float2 cell = floor(p), f = p - cell;
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(cell), hash(cell + float2(1, 0)), f.x), mix(hash(cell + float2(0, 1)), hash(cell + 1), f.x), f.y) * 2 - 1;
}

/// The ridges run along the way of the break, so they are stretched along the edge.
static inline float3 ridged(float3 normal, float3 p, float3 edge, float seed, float rough)
{
    float3 along = normalize(float3(-edge.y, edge.x, 0)), across = cross(edge, along);
    float s = dot(p, along), t = dot(p, across);
    // They lean a little, and no two are alike.
    float2 place = float2(s * 3.1 + seed * 50, (t + 0.05 * sin(s * 2.3 + seed * 30)) * 42);
    float ridge = hills(place) * 0.65 + hills(place * float2(2.7, 2.3) + 9) * 0.35;
    return normalize(normal + across * ridge * 0.30 * rough);
}

/// The part of the light that a border between air and glass reflects, for light without polarization.
static inline float fresnel(float cosIn, float cosOut, float from, float to)
{
    float a = (from * cosIn - to * cosOut) / (from * cosIn + to * cosOut);
    float b = (from * cosOut - to * cosIn) / (from * cosOut + to * cosIn);
    return saturate((a * a + b * b) * 0.5);
}

/// Small chips along the rim of a flat side: shallow shells where the break took a bit more glass with it.
/// Returns the normal there. `inside` becomes 1 in a chip.
static inline float3 chipped(float3 normal, float3 p, uint side, constant float4 *planes, uint planeCount,
                             float seed, float wear, float pixel, thread float &inside)
{
    float3 result = normal;
    for (uint k = 2; k < planeCount; k += 3) {
        float4 edge = planes[k];
        float gap = edge.w - dot(edge.xyz, p);
        if (gap > 0.13) continue;
        float3 along = normalize(cross(planes[side].xyz, edge.xyz));
        float s = dot(along, p) / 0.26, cell = floor(s);
        float2 key = float2(cell * 3.7 + k, seed * 53 + side * 11.0);
        float a = hash(key), b = hash(key + 17.3), c = hash(key + 41.9);
        if (a > 0.42 * wear) continue;
        float radius = mix(0.018, 0.105, b * b * b);
        float2 q = float2((s - cell - 0.5 - (c - 0.5) * 0.2) * 0.26, gap * 1.35);
        float angle = atan2(q.y, q.x);
        float r = length(q) * (1 + 0.16 * sin(angle * 3 + a * 60) + 0.09 * sin(angle * 7 + b * 60)) / radius;
        float cover = 1 - smoothstep(1 - min(pixel * 1.5 / radius, 0.9), 1.0, r);
        if (cover <= 0) continue;
        // The shell gets steeper towards the edge, with the fine arcs of every break in glass.
        float3 shell = normalize(normal + edge.xyz * (1.15 - 0.75 * r) + along * (q.x / radius) * 0.55
                                 + (edge.xyz * q.y - along * q.x) / radius * 0.22 * sin(r * 21 + c * 6));
        result = normalize(mix(result, shell, cover));
        inside = max(inside, cover);
    }
    return result;
}

/// Hair-thin scratches on a flat side. xyz: across the scratch, w: how much of the pixel it covers.
static inline float4 scratched(float3 p, uint side, float seed, float pixel)
{
    float4 result = 0;
    float family = hash(float2(seed * 91, side + 3.0)) * M_PI_F;                 // most of them come from the same rubbing
    for (int i = 0; i < 9; i++) {
        float4 r = dice(uint(seed * 97 + 0.5) * 18 + side * 9 + i);
        float a = r.x, b = r.y, c = r.z, long_ = mix(0.12, 0.85, r.w * r.w);
        float2 q = p.xy - (r.yz - 0.5) * 2.4;
        if (length_squared(q) > long_ * long_ + 0.01) continue;
        float angle = i < 6 ? family + (a - 0.5) * 0.35 : a * M_PI_F * 2;
        float2 way = float2(cos(angle), sin(angle));
        float s = dot(q, way);
        if (abs(s) > long_) continue;
        float x = dot(q, float2(-way.y, way.x)) + (c - 0.5) * 0.25 * s * s;      // slightly curved
        float width = mix(0.0016, 0.0045, a);
        // Thinner than a pixel means fainter, not broken into dots.
        float cover = (1 - smoothstep(0.5, 1.5, abs(x) / max(width, pixel * 0.7))) * min(width / (pixel * 0.7), 1.0);
        cover *= (1 - pow(abs(s) / long_, 3.0)) * (0.6 + 0.4 * sin(s * 40 + b * 50));
        if (cover > result.w) result = float4(-way.y, way.x, 0, cover);
    }
    return result;
}

#endif
