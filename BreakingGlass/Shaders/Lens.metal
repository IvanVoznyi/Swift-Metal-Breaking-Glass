//  From the finished scene to the screen: depth blur, glow, tone curve, smooth edges.

#include "Studio.h"

fragment float4 lensFragment(ScreenVertex in [[stage_in]], constant LensUniforms &lens [[buffer(0)]],
                             texture2d<float> scene [[texture(0)]], texture2d<float> texts [[texture(1)]])
{
    float3 sum = scene.sample(smooth, in.uv).rgb;
    float4 text = texts.sample(smooth, in.uv);
    float depth = text.a;
    if (lens.blur > 0.5) {
        float own = circle(depth, lens), weights = 1;
        for (int i = 1; i <= 44; i++) {
            // A sunflower: the golden angle fills the disc evenly.
            float r = sqrt(i / 44.0) * lens.blur, a = i * 2.39996;
            float2 uv = in.uv + float2(cos(a), sin(a)) * r * lens.texelSize;
            float other = texts.sample(smooth, uv).a;
            float size = circle(other, lens);
            if (other > depth) size = min(size, own);              // what is behind must not leak over what is in front
            float weight = smoothstep(r - 1, r + 1, size) * step(0.3, size);
            sum += min(scene.sample(smooth, uv).rgb, 12.0) * weight;
            weights += weight;
        }
        sum /= weights;
    }
    return float4(sum + text.rgb * lens.textColor, 1);
}

/// Reads the picture next to `uv`; the distance is in pixels.
struct Tap {
    texture2d<float> source;
    float2 uv, texelSize;
    float3 operator()(float x, float y) const { return source.sample(smooth, uv + texelSize * float2(x, y)).rgb; }
};

fragment float4 shrinkFragment(ScreenVertex in [[stage_in]], constant LensUniforms &lens [[buffer(0)]], texture2d<float> source [[texture(0)]])
{
    // 13 reads instead of 4: small sparks do not flicker in the glow.
    Tap tap = { source, in.uv, lens.texelSize };
    float3 color = tap(0, 0) * 0.125;
    color += (tap(-1, -1) + tap(1, -1) + tap(-1, 1) + tap(1, 1)) * 0.125;
    color += (tap(-2, 0) + tap(2, 0) + tap(0, -2) + tap(0, 2)) * 0.0625;
    color += (tap(-2, -2) + tap(2, -2) + tap(-2, 2) + tap(2, 2)) * 0.03125;
    return float4(color, 1);
}

fragment float4 growFragment(ScreenVertex in [[stage_in]], constant LensUniforms &lens [[buffer(0)]], texture2d<float> source [[texture(0)]])
{
    Tap tap = { source, in.uv, lens.texelSize };
    float3 color = tap(0, 0) * 4 + (tap(-1, 0) + tap(1, 0) + tap(0, -1) + tap(0, 1)) * 2 + tap(-1, -1) + tap(1, -1) + tap(-1, 1) + tap(1, 1);
    return float4(color / 16 * 0.74, 1);
}

fragment float4 developFragment(ScreenVertex in [[stage_in]], constant LensUniforms &lens [[buffer(0)]],
                                texture2d<float> sharp [[texture(0)]], texture2d<float> glow [[texture(1)]])
{
    float3 light = sharp.sample(smooth, in.uv).rgb + glow.sample(smooth, in.uv).rgb * lens.glow;
    float2 corner = in.uv - 0.5;
    light *= 1 - 0.55 * dot(corner, corner);

    // Strong colored light turns white, as in the eye and on film. Otherwise it would stick to pure red, green or blue.
    float strongest = max3(light.r, light.g, light.b);
    light = mix(light, float3(dot(light, float3(0.2126, 0.7152, 0.0722)) * 0.5 + strongest * 0.5), 0.75 * strongest / (strongest + 9));

    // Up to 1 every screen shows the same picture. Only stronger light uses the extra brightness of an HDR screen.
    float3 over = max(light - 1, 0);
    float3 color = 1 - exp(-light * 1.25) + (lens.headroom - 1) * over * over / (over * over + 9);
    return float4(color, sqrt(min(dot(color, float3(0.299, 0.587, 0.114)), 1.0)));
}

/// Finds steps in brightness and blurs along them (a small FXAA). It also smooths the edges that are only visible
/// inside the glass, which multisampling cannot do.
fragment float4 smoothFragment(ScreenVertex in [[stage_in]], constant LensUniforms &lens [[buffer(0)]], texture2d<float> picture [[texture(0)]])
{
    float2 px = lens.texelSize;
    float4 middle = picture.sample(smooth, in.uv);
    float nw = picture.sample(smooth, in.uv + px * float2(-0.5, -0.5)).a, ne = picture.sample(smooth, in.uv + px * float2(0.5, -0.5)).a;
    float sw = picture.sample(smooth, in.uv + px * float2(-0.5, 0.5)).a, se = picture.sample(smooth, in.uv + px * float2(0.5, 0.5)).a;
    float low = min(middle.a, min(min(nw, ne), min(sw, se))), high = max(middle.a, max(max(nw, ne), max(sw, se)));
    float3 color = middle.rgb;
    if (high - low > max(0.02, high * 0.07)) {
        float2 along = float2(-((nw + ne) - (sw + se)), (nw + sw) - (ne + se));
        float least = min(abs(along.x), abs(along.y)) + max((nw + ne + sw + se) * 0.03, 0.008);
        along = clamp(along / least, -8.0, 8.0) * px;
        float4 a = 0.5 * (picture.sample(smooth, in.uv - along / 6) + picture.sample(smooth, in.uv + along / 6));
        float4 b = a * 0.5 + 0.25 * (picture.sample(smooth, in.uv - along / 2) + picture.sample(smooth, in.uv + along / 2));
        color = b.a < low || b.a > high ? a.rgb : b.rgb;
    }
    // Half a display step of noise hides bands in the dark wall.
    float noise = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715))));
    color += (noise - 0.5) * max(2.2 * pow(max(color, 0.0), 0.545), 0.077) / 255.0;
    return float4(max(color, 0.0), 1);
}
