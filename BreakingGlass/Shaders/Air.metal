//  Light that is visible in the dusty air. A lamp stands above and a little behind the group and shines through the pieces.
//  1. The pieces are drawn as the lamp sees them, into a stack of pictures. Every picture lies deeper in the light and
//     knows how much of it is left there: that is a shadow map for glass.
//  2. Every line of sight walks through the air and collects the light on its way.

#include "Studio.h"

struct Shade {
    float4 position [[position]];
    uint slice [[render_target_array_index]];
    float3 place;                          // in shard space
    float deep;                            // 0 to 1, along the light
    float sliceDeep [[flat]];
    uint plane [[flat]];
};

vertex Shade shadeVertex(uint id [[vertex_id]], uint slice [[instance_id]],
                         constant GlassVertex *vertices [[buffer(0)]], constant ShardUniforms &shard [[buffer(1)]],
                         constant FrameUniforms &frame [[buffer(2)]], constant uint &slices [[buffer(3)]])
{
    GlassVertex corner = vertices[id];
    float3 at = inShadowMap(shard.rotation * corner.position + shard.position, frame);
    return { float4(at.x * 2 - 1, 1 - at.y * 2, 0.5, 1), slice, corner.position, at.z, (slice + 0.5) / slices, corner.plane };
}

/// The result is multiplied with what is already there, so many pieces in a row take more and more light away.
fragment float4 shadeFragment(Shade in [[stage_in]], constant ShardUniforms &shard [[buffer(1)]],
                              constant FrameUniforms &frame [[buffer(2)]], constant uint &slices [[buffer(3)]],
                              constant float4 *allPlanes [[buffer(4)]])
{
    float behind = saturate((in.sliceDeep - in.deep) * slices + 0.5);
    if (behind <= 0) return 1;
    // The lamp is large: with the distance its light reaches around the piece, and the shadow gets weaker and ends.
    float below = max(in.sliceDeep - in.deep, 0.0) * 2 * AIR_REACH;
    behind *= exp(-below / 3.6);
    constant float4 *planes = allPlanes + shard.firstPlane;
    float3 n = planes[in.plane].xyz, d = refract(-frame.sun * shard.rotation, n, 1 / frame.refractiveIndex);
    float way = 1e6;
    uint exit = 0;
    for (uint i = 0; i < shard.planeCount; i++) {
        float speed = dot(planes[i].xyz, d);
        if (speed < 1e-5) continue;
        float t = (planes[i].w - dot(planes[i].xyz, in.place)) / speed;
        if (t < way) { way = t; exit = i; }
    }
    // A broken side bends the light far away: there is a dark line in the air under it.
    float3 left = 0.0;
    if (in.plane < 2 && exit < 2) {
        // Through both flat faces the light goes straight on. The glass keeps a part and colors the rest.
        left = 0.40 * exp(-frame.absorption * way * 2.5);
        // The light that the sides have bent away lands beside their dark line. Every color a little differently.
        float rim = 1e6;
        for (uint i = 2; i < shard.planeCount; i += 3) rim = min(rim, planes[i].w - dot(planes[i].xyz, in.place));
        float3 x = (rim - float3(0.13, 0.15, 0.17)) / 0.10;
        left += 4.0 * exp(-x * x);
    }
    return float4(mix(float3(1), left, behind * frame.glassiness), 1);
}

struct AirOut {
    float4 back [[color(0)]];              // behind the middle of the group: seen through the glass. a: what the shadows leave of the wall
    float4 front [[color(1)]];
};

/// Small grains throw most of the light forward (Henyey-Greenstein). 1 = the same in all directions.
static float forward(float c)
{
    const float g = 0.5;
    return (1 - g * g) / pow(1 + g * g - 2 * g * c, 1.5);
}

fragment AirOut airFragment(ScreenVertex in [[stage_in]], constant StudioColors &colors [[buffer(0)]],
                            constant FrameUniforms &frame [[buffer(1)]], texture3d<float> shadows [[texture(0)]])
{
    const int steps = 20;
    float3 d = float3((in.uv * 2 - 1) * float2(1, -1) * frame.tanHalfFov, -1);
    // Every pixel starts at another place of the first step. The blur afterwards turns that into a smooth beam.
    float start = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715))));
    float3 light[2];
    float dark[2];
    float ends[3] = { 5.0, frame.eye.z, 25.0 };
    for (int part = 0; part < 2; part++) {
        float size = (ends[part + 1] - ends[part]) / steps;
        float3 bright = 0;
        float shadow = 0;
        for (int i = 0; i < steps; i++) {
            float3 p = frame.eye + d * (ends[part] + (i + start) * size);
            float beam = beams(p, frame);
            float3 left = throughGlass(p, frame, shadows);
            // The free beam is only a breath. What the edges of the pieces throw together is much brighter.
            bright += beam * (0.03 * min(left, 1.0) + max(left - 1, 0.0));
            shadow += (0.35 + beam) * saturate(1 - left.g);
        }
        // Many weak beams behind each other would be a grey fog. The eye looks for the strong ones.
        bright *= size;
        light[part] = bright * bright.g / (bright.g + 0.8) * 1.9;
        dark[part] = shadow * size;
    }
    float strength = frame.beams * frame.air;
    float3 color = mix(colors.rimLight, colors.keyLight, 0.3) * length(d) * forward(dot(frame.sun, normalize(d))) * 0.10 * strength;
    // The shadows also take the light away that comes from the wall.
    return { float4(light[1] * color, exp(-dark[1] * 1.15 * strength)), float4(light[0] * color, 1) };
}

fragment AirOut airBlurFragment(ScreenVertex in [[stage_in]], texture2d<float> back [[texture(0)]], texture2d<float> front [[texture(1)]])
{
    float2 px = 1 / float2(back.get_width(), back.get_height());
    float4 a = 0;
    float3 b = 0;
    float sum = 0;
    // 16 reads: every second pixel of a field of 7 x 7.
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            float2 off = float2(x, y) * 2 - 3;
            float weight = exp(-dot(off, off) * 0.10);
            a += weight * back.sample(smooth, in.uv + off * px);
            b += weight * front.sample(smooth, in.uv + off * px).rgb;
            sum += weight;
        }
    }
    return { a / sum, float4(b / sum, 1) };
}

/// The air between the glass and the camera.
fragment float4 airFrontFragment(ScreenVertex in [[stage_in]], texture2d<float> front [[texture(0)]])
{
    return float4(front.sample(smooth, in.uv).rgb, 1);
}
