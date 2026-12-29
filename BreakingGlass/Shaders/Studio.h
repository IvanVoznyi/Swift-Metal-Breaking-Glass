//  The dark photo studio around the glass. Glass has no color of its own: what makes it visible is this room.

#ifndef Studio_h
#define Studio_h

#include <metal_stdlib>
#include "ShaderTypes.h"
using namespace metal;

constexpr sampler smooth(filter::linear, address::clamp_to_edge);
constexpr sampler aroundSampler(filter::linear, mip_filter::linear, s_address::repeat, t_address::clamp_to_edge);

struct ScreenVertex {
    float4 position [[position]];
    float2 uv;
};

/// The room without the lamps. The camera sees this directly.
static inline float3 wall(float3 d, constant StudioColors &colors)
{
    float ahead = saturate(-d.z);
    float spot = exp(-10.0 * length_squared(d.xy * float2(0.75, 1.1) - float2(0, 0.03)) ) * ahead;
    return colors.ambient * (0.55 + 0.45 * d.y) + colors.glow * spot;
}

/// True where the cracks have already arrived. They do not run equally fast in all directions.
static inline bool isCracked(float2 onPane, constant FrameUniforms &frame)
{
    float2 away = onPane - frame.impact;
    float angle = atan2(away.y, away.x);
    float speed = 1 + 0.16 * sin(angle * 3 + 1) + 0.12 * sin(angle * 7 + 4) + 0.07 * sin(angle * 17);
    return length(away) < frame.crackReach * speed;
}

/// The text at a place of the screen (0 to 1).
static inline float textAt(float2 uv, constant FrameUniforms &frame, texture2d<float> letters)
{
    float2 q = (uv - 0.5) / frame.textHalfSize;
    return any(abs(q) > 1) ? 0 : letters.sample(smooth, q * 0.5 + 0.5, level(0)).r;
}

/// Radius of the blur circle in pixels. There is a wide sharp zone around the focus.
static inline float circle(float depth, constant LensUniforms &lens)
{
    float distance = depth * FARTHEST;
    float near = (lens.focus - 5.0 - distance) / 4.0, far = (distance - lens.focus - 2.5) / 7.0;
    return lens.blur * saturate(max(near, far * 0.6));
}

/// Place in the shadow map of the air: x and y across the light, z along it (0 = at the lamp).
static inline float3 inShadowMap(float3 p, constant FrameUniforms &frame)
{
    float3 q = float3(dot(p, frame.sunRight), -dot(p, frame.sunUp), -dot(p, frame.sun)) / AIR_REACH;
    return q * 0.5 + 0.5;
}

/// The light of the lamp above before it meets any glass: a few beams that drift slowly, strongest around the group.
static inline float beams(float3 p, constant FrameUniforms &frame)
{
    const float4 middles = { -7.0, -2.2, 2.6, 7.6 }, widths = { 1.5, 2.1, 1.3, 1.8 }, strengths = { 0.7, 1.0, 0.75, 0.6 };
    float4 x = (dot(p, frame.sunRight) - middles - 0.7 * sin(frame.clock * float4(0.11, 0.08, 0.13, 0.09) + float4(0, 2, 4, 5))) / widths;
    float deep = (p.z + 0.5) / 4.5;
    return dot(exp(-x * x), strengths) * exp(-deep * deep) * smoothstep(-9.0, 3.0, p.y);
}

/// How much of it is left after all the glass on its way.
static inline float3 throughGlass(float3 p, constant FrameUniforms &frame, texture3d<float> shadows)
{
    constexpr sampler soft(filter::linear, address::clamp_to_edge);
    return shadows.sample(soft, inShadowMap(p, frame)).rgb;
}

/// Direction <-> place in the baked picture of the room (longitude, latitude).
static inline float2 aroundUV(float3 d)
{
    return float2(atan2(d.x, -d.z) / (2 * M_PI_F) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / M_PI_F);
}

#endif
