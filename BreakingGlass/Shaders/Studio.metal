#include "Studio.h"

vertex ScreenVertex screenVertex(uint id [[vertex_id]])
{
    float2 uv = float2((id << 1) & 2, id & 2);
    return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv };
}

/// Place of a direction on a flat panel that faces the glass: -1 to 1 inside. z is 0 if the panel is behind it.
static float3 onPanel(float3 d, float3 toPanel, float2 size, float turn)
{
    float3 c = normalize(toPanel);
    float facing = dot(d, c);
    if (facing < 0.05) return 0;
    float3 right = normalize(cross(float3(0, 1, 0.001), c)), up = cross(c, right);
    float2 p = float2(dot(d, right), dot(d, up)) / facing;
    return float3(float2(cos(turn) * p.x - sin(turn) * p.y, sin(turn) * p.x + cos(turn) * p.y) / size, 1);
}

/// A lamp behind a large cloth: bright near one side, fading to nothing at the other. A flat piece that mirrors it
/// shows a soft gradient and never an even grey area.
static float softLamp(float3 d, float3 toLamp, float2 size, float turn, float2 brightSide)
{
    float3 p = onPanel(d, toLamp, size, turn);
    float2 edge = 1 - smoothstep(0.55, 1.0, abs(p.xy));
    float gradient = saturate(0.5 + 0.5 * dot(p.xy, brightSide));
    return p.z * edge.x * edge.y * gradient * gradient;
}

/// A black card takes light away. Next to a lamp it draws the dark line that shows the shape of an edge.
static float card(float3 d, float3 toCard, float2 size, float turn)
{
    float3 p = onPanel(d, toCard, size, turn);
    float2 edge = 1 - smoothstep(0.85, 1.0, abs(p.xy));
    return 1 - 0.94 * p.z * edge.x * edge.y;
}

/// Baked once per theme into a picture of the whole room, so a reflection costs one texture read.
/// No lamp stands in front of the camera.
fragment float4 studioFragment(ScreenVertex in [[stage_in]], constant StudioColors &colors [[buffer(0)]])
{
    float longitude = (in.uv.x - 0.5) * 2 * M_PI_F, latitude = in.uv.y * M_PI_F;
    float3 d = float3(sin(longitude) * sin(latitude), cos(latitude), -cos(longitude) * sin(latitude));

    float3 light = wall(d, colors) + (colors.ambient * 5 + colors.glow * 1.1 * saturate(0.4 + d.y)) * smoothstep(-0.5, 0.9, d.z);
    // The cards stand in the dark room, in front of the wall and beside the lamps.
    light *= card(d, float3(0.25, 0.35, 1.0), float2(0.30, 0.55), 0.1) * card(d, float3(-0.25, -0.75, 0.7), float2(0.7, 0.25), 0.2)
           * card(d, float3(1.0, 0.1, 0.32), float2(0.13, 1.0), 0.08) * card(d, float3(-1.0, -0.1, 0.24), float2(0.13, 1.0), -0.1);

    // The main lamp stands at the upper left. The light in the air comes from the same side.
    light += colors.keyLight * 10 * softLamp(d, float3(-0.85, 0.85, 0.85), float2(0.55, 0.42), 0.12, float2(-0.5, 0.85));
    light += colors.keyLight * 9 * softLamp(d, float3(1.0, 0.35, 0.75), float2(0.09, 0.75), -0.18, float2(0.2, 0.8));      // thin strip at the right
    // Two tall strips beside and a little behind the glass: only edges and turned pieces catch them.
    light += colors.rimLight * 44 * softLamp(d, float3(1.0, 0.1, -0.22), float2(0.22, 0.95), 0.08, float2(-0.8, 0.3));
    light += colors.rimLight * 44 * softLamp(d, float3(-1.0, 0.0, -0.30), float2(0.20, 0.95), -0.1, float2(0.8, 0.3));
    light += colors.keyLight * 20 * softLamp(d, float3(0.1, 1.0, -0.30), float2(1.0, 0.16), 0.0, float2(-0.3, 0.6));        // from above
    light += colors.rimLight * 3 * softLamp(d, float3(0.2, -1.0, 0.35), float2(1.0, 0.4), 0.3, float2(0.5, 0.0));           // weak, from the floor
    return float4(light, 1);
}

struct SceneOut {
    float4 light [[color(0)]];
    float4 text [[color(1)]];      // rgb: the text as seen through the glass, a: distance
};

fragment SceneOut wallFragment(ScreenVertex in [[stage_in]],
                               constant StudioColors &colors [[buffer(0)]], constant FrameUniforms &frame [[buffer(1)]],
                               texture2d<float> letters [[texture(0)]], texture2d<float> air [[texture(1)]])
{
    float2 p = (in.uv * 2 - 1) * float2(1, -1) * frame.tanHalfFov;
    // Unbroken glass is invisible: only the text is there. Where the cracks have been, the pieces take it over,
    // and they give it back when they melt together again.
    float alone = isCracked(p * frame.eye.z, frame) ? 1 - frame.glassiness : 1;
    float text = alone * textAt(in.uv, frame, letters) * frame.textStrength;
    float3 light = wall(normalize(float3(p, -1)), colors);
    if (frame.air * frame.beams > 0) {
        float4 through = air.sample(smooth, in.uv);
        light = light * through.a + through.rgb;
    }
    return { float4(light, 1), float4(float3(text), 1) };
}
