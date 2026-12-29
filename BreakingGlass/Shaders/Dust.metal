//  Specks in the air. They have no state: the number of a speck and the time decide where it is.
//  Real dust is not round: it is made of flakes, of fibers from cloth and, after the break, of tiny slivers of glass.

#include "Studio.h"
#include "Optics.h"

struct Speck {
    float4 position [[position]];
    float2 place;                          // from the middle of the speck, pixels; x runs along it
    float3 light [[flat]];
    float2 half_ [[flat]];                 // half of the length and of the width, pixels
    float soft [[flat]];                   // width of the soft edge, pixels
    float bow [[flat]];                    // how far a fiber is bent, pixels
    float tilt [[flat]];                   // a flake seen from the side is narrow
    float key [[flat]];                    // its own shape
    bool isFiber [[flat]];
};

/// A direction that turns slowly around an axis.
static float3 tumble(float3 v, float3 axis, float angle)
{
    return v * cos(angle) + cross(axis, v) * sin(angle) + axis * dot(axis, v) * (1 - cos(angle));
}

vertex Speck dustVertex(uint corner [[vertex_id]], uint id [[instance_id]],
                        constant FrameUniforms &frame [[buffer(0)]], constant LensUniforms &lens [[buffer(1)]],
                        constant StudioColors &colors [[buffer(2)]], texture2d<float> texts [[texture(0)]],
                        texture3d<float> shadows [[texture(1)]])
{
    Speck speck;
    speck.position = float4(0, 0, -2, 1);          // outside of the picture: hidden
    float4 a = dice(id * 4), b = dice(id * 4 + 1), c = dice(id * 4 + 2), e = dice(id * 4 + 3);
    float3 p, velocity = 0;
    float size, strength, turnSpeed;               // size: half of the length
    bool inBeam = false, isFiber = false;
    if (id < POWDER_COUNT) {
        // Glass powder. Most of it comes from the point of the hit, the rest from the cracks everywhere.
        float angle = a.x * 2 * M_PI_F;
        float2 out = float2(cos(angle), sin(angle));
        bool isCenter = a.y < 0.6;
        float2 start = isCenter ? frame.impact + out * 1.6 * a.z * a.z : (a.zw * 2 - 1) * frame.paneHalfSize;
        float t = frame.sinceHit - distance(start, frame.impact) / 154, life = 2.5 + 5 * b.w * b.w;
        if (t <= 0 || t > life) return speck;
        float3 speed = isCenter ? float3(out * (0.6 + 7 * b.x * b.x), mix(-5.0, 12.0, b.y)) : float3(out * 0.9 * b.x, mix(-1.5, 2.5, b.y));
        // The air stops small grains quickly. Then they hang there and sink slowly. Large ones fly farther and fall faster.
        float large = c.w * c.w * c.w * c.w;
        float drag = 1.4 + 1.6 * b.z - 0.7 * large;
        p = float3(start, 0) + speed * (1 - exp(-drag * t)) / drag;
        velocity = speed * exp(-drag * t);
        p += 0.10 * float3(sin(t * 0.9 + a.w * 40), sin(t * 0.7 + c.x * 40), sin(t * 0.8 + c.y * 40)) * saturate(t);
        p.y -= (0.06 + 0.22 * c.z + 0.5 * large) * t;
        size = 0.0045 + 0.030 * large;
        strength = smoothstep(0.0, 0.05, t) * (1 - smoothstep(0.45, 1.0, t / life)) * 1.6;
        turnSpeed = 1.5 + 7 * b.w * exp(-t * 0.6);
    } else {
        // Dust that is always in the room. It drifts through a box, sinks a little and fades at the sides of the box.
        float3 box = fract(a.xyz + frame.sinceHit * ((b.xyz - 0.5) * float3(0.014, 0.016, 0.014) - float3(0, 0.004, 0)));
        p = (box - 0.5) * float3(28, 17, 23) + float3(0, 0, 0.5);
        float3 side = smoothstep(0.0, 0.12, box) * smoothstep(0.0, 0.12, 1 - box);
        strength = side.x * side.y * side.z;
        inBeam = id >= POWDER_COUNT + MOTE_COUNT;
        // Very many tiny grains, few large flakes, and here and there a fiber.
        isFiber = e.x < (inBeam ? 0.05 : 0.30);
        float large = c.w * c.w * c.w;
        size = isFiber ? 0.024 + 0.060 * e.y * e.y : 0.0035 + 0.013 * large;
        if (inBeam) { p.z *= 0.55; size *= 0.85; }          // the beams are strongest around the group
        // Slow swirls that neighbors share: the dust drifts in veils and not each grain for itself.
        float time = frame.sinceHit;
        p += float3(sin(time * 0.23 + p.y * 0.7) + 0.4 * sin(time * 0.41 + p.z * 1.3 + p.y), 0.6 * sin(time * 0.19 + p.x * 0.6) + 0.3 * sin(time * 0.37 + p.x * 1.4),
                    cos(time * 0.21 + p.y * 0.8)) * 0.40;
        // Veils: more dust in one place, less in another.
        float veil = sin(p.x * 0.9 + 1.3 * sin(p.y * 0.7 + time * 0.05)) * sin(p.y * 1.1 + p.z * 0.6 + 2.0);
        strength *= 0.45 + 0.85 * smoothstep(-0.5, 0.8, veil);
        turnSpeed = 0.25 + 1.6 * b.w * b.w;
    }
    float far = frame.eye.z - p.z;
    if (far < 1.2) return speck;

    // Every speck tumbles. `flat_` is the normal of a flake, `along` the direction of a fiber.
    float3 axis = normalize(e.yzw - 0.5 + 0.001);
    float turning = frame.sinceHit * turnSpeed + c.x * 2 * M_PI_F;
    float3 flat_ = tumble(normalize(b.zxy - 0.5 + 0.002), axis, turning), along = tumble(normalize(a.wxz - 0.5 + 0.002), axis, turning);
    // A flake is a tiny mirror and flashes when it stands exactly between the lamp and the eye. A fiber shines more often, but weaker.
    float3 between = normalize(frame.sun + normalize(frame.eye - p));
    float mirror = dot(flat_, between), across = dot(along, between);
    float flash = isFiber ? 0.07 * pow(1 - across * across, 12.0) : pow(abs(mirror), 60.0) * 1.6;

    float2 middle = p.xy / (far * frame.tanHalfFov);
    // The same light as in the air: a speck shines in a beam, gets the color of the glass above it and goes dark in its shadow.
    float3 left = throughGlass(p, frame, shadows);
    // The dust of the beams shows only what the glass throws together, the other dust the whole light.
    float3 beam = min(beams(p, frame) * frame.beams * (inBeam ? max(left - 1, 0.0) : left), 2.5);
    float3 lit = inBeam ? 34 * beam * (0.4 + 2.6 * c.y * c.y) : 0.55 + 5 * beam;
    if (inBeam) flash *= saturate(beam.g * 1.5);
    // Seen from the broad side it catches more light.
    lit *= isFiber ? 1.7 : 0.45 + 0.9 * abs(mirror);

    float scale = frame.viewportSize.y / (2 * far * frame.tanHalfFov.y);          // pixels for one unit
    float blur = circle(far / FARTHEST, lens);
    float2 half_;
    float angle;
    speck.tilt = 1;
    speck.bow = 0;
    if (isFiber) {
        float flatLength = max(length(along.xy), 0.25);
        half_ = float2(size * flatLength, 0.0011 + 0.0008 * e.z) * scale;
        angle = atan2(along.y, along.x);
        speck.bow = (e.w - 0.5) * 0.7 * half_.x;
    } else {
        half_ = float2(size * scale);
        // A tilted disc looks like an ellipse. Its short side points where the normal points.
        speck.tilt = max(abs(flat_.z), 0.22);
        angle = atan2(flat_.y, flat_.x) + M_PI_F / 2;
    }
    // While a grain is fast, the camera sees a short line.
    float2 streak = (velocity.xy + p.xy * velocity.z / far) * scale / 110;
    if (length(streak) > half_.x * 1.2) {
        isFiber = true;
        half_ = float2(length(streak) * 0.5 + half_.x * 0.8, half_.x * 0.35);
        angle = atan2(streak.y, streak.x);
        speck.bow = 0;
    }
    // Light is spread over the area that the blur and the pixels make out of the speck.
    float soft = blur * 1.25 + 0.6;
    float2 own = half_ * float2(1, speck.tilt), wide = max(own, 0.45) + blur * 0.8;
    strength *= min(own.x * own.y / (wide.x * wide.y), 1.0) * 5;
    // Glass in front swallows and bends most of the light of a speck.
    float front = texts.sample(smooth, middle * float2(0.5, -0.5) + 0.5, level(0)).a * FARTHEST;
    if (front < far - 0.3) strength *= 0.4;
    strength *= frame.dust * frame.air * smoothstep(1.2, 3.0, far);
    if (strength < 0.002) return speck;

    speck.half_ = float2(max(half_.x, 0.45), max(half_.y, 0.45));
    speck.soft = soft;
    speck.key = fract(a.w * 7 + e.z);
    speck.isFiber = isFiber;
    speck.light = strength * (0.35 * lit + 5 * flash) * mix(colors.keyLight, colors.rimLight, 0.35 * a.w);
    float2 reach = float2(speck.half_.x * (isFiber ? 1.0 : 1.25), (isFiber ? speck.half_.y + abs(speck.bow) : speck.half_.y * 1.25)) + soft + 1;
    speck.place = (float2(corner & 1, corner >> 1) * 2 - 1) * reach;
    float2 turned = float2(cos(angle) * speck.place.x - sin(angle) * speck.place.y, sin(angle) * speck.place.x + cos(angle) * speck.place.y);
    speck.position = float4(middle + turned * 2 / frame.viewportSize, 0, 1);
    return speck;
}

fragment float4 dustFragment(Speck in [[stage_in]])
{
    float gap, body = 1;                           // gap: pixels to the edge, negative inside
    if (in.isFiber) {
        // A thin thread with a bow and a small wave in it, thinner at its ends.
        float s = in.place.x / in.half_.x;
        float bend = in.bow * (s * s - 0.4 + 0.22 * sin(s * 3 + in.key * 20));
        float past = max(abs(in.place.x) - in.half_.x, 0.0);
        gap = length(float2(past, in.place.y - bend)) - in.half_.y * (1 - 0.5 * s * s);
        body = 0.7 + 0.3 * sin(s * 7 + in.key * 40);
    } else {
        // A crumb with five straight breaks, no two are alike.
        float2 q = float2(in.place.x, in.place.y / in.tilt);
        gap = -1e6;
        for (int i = 0; i < 5; i++) {
            float2 r = float2(hash(float2(in.key * 91, i + 1.0)), hash(float2(i * 3.0 + 5, in.key * 57)));
            float angle = (i + 0.8 * r.x) * 2 * M_PI_F / 5;
            float2 n = float2(cos(angle), sin(angle));
            gap = max(gap, (dot(q, n) - in.half_.x * mix(0.35, 1.0, r.y)) / length(n * float2(1, 1 / in.tilt)));
        }
        // Thin places let more light through than thick ones.
        body = 0.75 + 0.45 * hills(q / in.half_.x * 1.6 + in.key * 30);
    }
    float cover = 1 - smoothstep(-in.soft, in.soft, gap);
    return float4(in.light * cover * max(body, 0.1), 1);
}
