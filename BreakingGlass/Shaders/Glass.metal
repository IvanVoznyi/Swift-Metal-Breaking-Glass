//  Light in a solid piece of glass, followed from side to side.

#include "Studio.h"
#include "Optics.h"

struct GlassPoint {
    float4 position [[position]];
    float3 place;                          // in shard space
    uint plane [[flat]];
};

struct SceneOut {
    float4 light [[color(0)]];
    float4 text [[color(1)]];
};

vertex GlassPoint glassVertex(uint id [[vertex_id]],
                              constant GlassVertex *vertices [[buffer(0)]],
                              constant ShardUniforms &shard [[buffer(1)]],
                              constant FrameUniforms &frame [[buffer(2)]])
{
    float3 place = vertices[id].position;
    return { frame.viewProjection * float4(shard.rotation * place + shard.position, 1), place, vertices[id].plane };
}

/// Everything a ray can meet after it left the glass.
struct Outside {
    constant FrameUniforms &frame;
    texture2d<float> behind;               // the finished picture of everything behind this piece
    texture2d<float> room;
    texture2d<float> letters;
    float3 lampColor;

    /// The room and the lamp that travels through it: a tall strip, so it wipes over every face it meets.
    /// - Parameter blur: 0 = sharp, every step doubles the blur.
    float3 around(float3 d, float blur = 0) const {
        float3 light = room.sample(aroundSampler, aroundUV(d), level(blur)).rgb;
        float facing = dot(d, frame.lamp);
        if (facing > 0.5) {
            float3 across = normalize(cross(float3(0.35, 1, 0), frame.lamp));
            float wide = 0.13 + 0.02 * blur * blur, x = dot(d, across) / facing / wide;
            light += lampColor * exp(-x * x) * (0.13 / wide) * smoothstep(0.5, 1.0, facing);
        }
        return light;
    }

    /// Place on the screen (0 to 1) where the ray is after `distance`. z is 0 if the camera cannot see it.
    float3 onScreen(float3 p, float3 d, float distance) const {
        float3 v = p + d * distance - frame.eye;
        float2 q = v.xy / (max(-v.z, 0.01) * frame.tanHalfFov);
        float2 inside = 1 - smoothstep(0.86, 1.0, abs(q));
        return float3(q * float2(0.5, -0.5) + 0.5, inside.x * inside.y * smoothstep(0.05, 0.35, -d.z) * step(0.3, -v.z));
    }

    float3 light(float3 p, float3 d, float blur = 0) const {
        float3 around = this->around(d, blur);
        // Only rays that go almost straight on may use the picture. Pieces farther aside can still be missing in it,
        // and a reflection would show them appear from one frame to the next.
        float straight = smoothstep(0.88, 0.97, dot(d, normalize(p - frame.eye)));
        if (straight == 0) return around;
        float3 place = onScreen(p, d, 5);
        place.z *= straight;
        return place.z > 0 ? mix(around, behind.sample(smooth, place.xy, level(0)).rgb, place.z) : around;
    }

    /// The text stands in the middle of the group, but only rays that went through glass ask for it.
    /// A piece behind that place looks at a copy a little further back, so it shows the text too.
    float text(float3 p, float3 d) const {
        // Thin glass moves things behind it only a little. The text gets four times that, so every piece
        // breaks the letters its own way.
        float3 straight = normalize(p - frame.eye);
        d = normalize(straight + (d - straight) * mix(1.0, 4 * frame.bend, smoothstep(0.80, 0.97, dot(d, straight))));
        if (d.z > -0.12) return 0;
        float distance = clamp(p.z / -d.z, 2.5, 16.0);
        float3 v = p + d * distance - frame.eye;
        if (v.z > -0.3) return 0;
        return textAt(v.xy / (-v.z * frame.tanHalfFov) * float2(0.5, -0.5) + 0.5, frame, letters);
    }
};

/// What the neighbours do to a ray: they take a part of its light and add their own reflection.
struct Meeting { float3 keeps, adds; };

static Meeting meet(float3 p, float3 d, constant ShardUniforms &shard, constant ShardUniforms *shards,
                    constant float4 *allPlanes, thread const Outside &outside)
{
    Meeting result = { 1, 0 };
    float nearest = 1e6;
    for (int k = 0; k < 4; k++) {
        if (shard.nearness[k] <= 0) continue;
        constant ShardUniforms &other = shards[shard.neighbours[k]];
        float3 from = (p - other.position) * other.rotation, way = d * other.rotation;
        float enter = -1e6, leave = 1e6;
        uint side = 0;
        for (uint i = 0; i < other.planeCount; i++) {
            float4 plane = allPlanes[other.firstPlane + i];
            float speed = dot(plane.xyz, way), gap = plane.w - dot(plane.xyz, from);
            if (speed < -1e-5) { float t = gap / speed; if (t > enter) { enter = t; side = i; } }
            else if (speed > 1e-5) leave = min(leave, gap / speed);
            else if (gap < 0) leave = -1e6;
            if (enter > leave) break;
        }
        if (enter > leave || enter <= 0 || enter > nearest) continue;
        nearest = enter;
        float3 n = other.rotation * allPlanes[other.firstPlane + side].xyz;
        float mirrored = 0.04 + 0.96 * pow(1 - saturate(-dot(d, n)), 5.0);
        // A broad face lets the room shine through. A broken edge collects light from the side.
        float isEdge = side < 2 ? 0 : 1;
        float3 adds = mirrored * outside.around(reflect(d, n)) + isEdge * 0.35 * outside.around(normalize(d - n * 0.7));
        float3 keeps = (1 - mirrored) * (1 - 0.6 * isEdge) * exp(-outside.frame.absorption * (leave - enter));
        // In the closed pane the neighbours touch. There this must be gone.
        float weight = shard.nearness[k] * smoothstep(0.0, 0.25, enter);
        result = { mix(float3(1), keeps, weight), adds * weight };
    }
    return result;
}

/// Seven colors of the rainbow, evenly spaced by how strongly the glass bends them, from red (640 nm) to violet (440 nm).
/// Every column adds up to 1, so without a split white stays white.
constant float3 rainbow[7] = {
    { 0.38, 0.00, 0.00 }, { 0.40, 0.10, 0.00 }, { 0.14, 0.34, 0.00 }, { 0.00, 0.34, 0.05 },
    { 0.00, 0.17, 0.22 }, { 0.00, 0.05, 0.38 }, { 0.08, 0.00, 0.35 }
};

/// A scratch scatters the light that comes from its two flanks.
static float3 scatter(float4 scratch, float3 p, float3 view, float3 normal, float3x3 toWorld, thread const Outside &outside)
{
    float3 one = reflect(view, normalize(normal + scratch.xyz * 0.55)), other = reflect(view, normalize(normal - scratch.xyz * 0.55));
    return (outside.around(toWorld * one) + outside.around(toWorld * other)) * scratch.w * 0.055;
}

fragment SceneOut glassFragment(GlassPoint in [[stage_in]],
                                constant ShardUniforms &shard [[buffer(1)]],
                                constant FrameUniforms &frame [[buffer(2)]],
                                constant float4 *allPlanes [[buffer(3)]],
                                constant ShardUniforms *shards [[buffer(4)]],
                                constant StudioColors &colors [[buffer(5)]],
                                texture2d<float> behind [[texture(0)]],
                                texture2d<float> room [[texture(1)]],
                                texture2d<float> letters [[texture(2)]])
{
    // Glass that is not cracked yet is invisible.
    if (!isCracked(in.place.xy + shard.home, frame)) discard_fragment();

    Outside outside = { frame, behind, room, letters, (colors.keyLight * 0.7 + colors.rimLight * 0.3) * 5 * frame.lampStrength * frame.air };
    constant float4 *planes = allPlanes + shard.firstPlane;
    float3x3 toWorld = shard.rotation;

    float3 eye = (frame.eye - shard.position) * toWorld;           // vector * matrix = the inverse rotation
    float3 view = normalize(in.place - eye);
    float3 normal = bumpy(planes[in.plane].xyz, in.place, in.plane, shard.seed);
    float pixel = 2 * length(in.place - eye) * frame.tanHalfFov.y / frame.viewportSize.y;      // its size on the glass
    float chip = 0;
    if (in.plane < 2 && frame.wear > 0) normal = chipped(normal, in.place, in.plane, planes, shard.planeCount, shard.seed, frame.wear, pixel, chip);
    float2 fromHit = shard.home - frame.impact;
    float frost = roughness(in.place, in.plane, shard.seed, in.place.xy + fromHit, frame.rough);
    if (frost > 0.02) normal = ridged(normal, in.place, planes[in.plane].xyz, shard.seed, frost);
    float cosIn = max(-dot(view, normal), 0.02);

    float index = frame.refractiveIndex;
    float cosOut = sqrt(1 - (1 - cosIn * cosIn) / (index * index));
    float mirrored = fresnel(cosIn, cosOut, 1, index);

    // The first border: a part is reflected, the rest goes in.
    float3 start = toWorld * in.place + shard.position, bounced = toWorld * reflect(view, normal);
    Meeting meeting = meet(start, bounced, shard, shards, allPlanes, outside);
    float3 light = mirrored * frame.reflections * (outside.light(start, bounced, frost * 3) * meeting.keeps + meeting.adds);
    float3 text = 0;
    if (in.plane < 2 && frame.wear > 0) {
        float4 scratch = scratched(in.place, in.plane, shard.seed, pixel);
        if (scratch.w > 0) light += scatter(scratch, start, view, normal, toWorld, outside) * frame.wear * (1 - chip);
        light += chip * 0.05 * outside.around(toWorld * normal);                       // a chip is a little rough
    }

    // Every color bends differently. Green decides the way; red and violet, the ends of the rainbow, only keep their direction.
    float3 indices = index + float3(-1, 0, 1) * frame.dispersion;
    float3 red = refract(view, normal, 1 / indices.r), green = refract(view, normal, 1 / index), blue = refract(view, normal, 1 / indices.b);
    float3 p = in.place, left = 1 - mirrored;                      // how much light is still on its way

    for (int bounce = 0; bounce < 6; bounce++) {
        // The nearest plane that the ray leaves through. This simple search works because the piece is convex.
        float way = 1e6;
        uint hit = 0;
        for (uint i = 0; i < shard.planeCount; i++) {
            float speed = dot(planes[i].xyz, green);
            if (speed > 1e-5) {
                float t = (planes[i].w - dot(planes[i].xyz, p)) / speed;
                if (t < way) { way = t; hit = i; }
            }
        }
        way = max(way, 0.0);
        p += green * way;
        left *= exp(-frame.absorption * way);

        float3 n = bumpy(planes[hit].xyz, p, hit, shard.seed);
        float dull = roughness(p, hit, shard.seed, p.xy + fromHit, frame.rough);
        if (dull > 0.02) {
            // A frosted side spreads the light in all directions: it glows softly, and less light goes on as a clear ray.
            n = ridged(n, p, planes[hit].xyz, shard.seed, dull);
            float3 out = toWorld * planes[hit].xyz;
            light += left * dull * 0.35 * (outside.around(out, 5.5) * 0.6 + outside.around(normalize(toWorld * green + out * 0.4), 4.5) * 0.4);
            left *= 1 - 0.35 * dull;
        }
        if (bounce == 0 && hit < 2 && frame.wear > 0) {
            // The far side has its own scratches. They are seen through the glass.
            float4 scratch = scratched(p, hit, shard.seed, pixel);
            if (scratch.w > 0) light += left * scatter(scratch, p, green, -n, toWorld, outside) * frame.wear * 0.7;
        }
        float c = saturate(dot(green, n));
        float outSquared = 1 - index * index * (1 - c * c);
        float back = 1;                                            // 1: total reflection, nothing gets out
        if (outSquared > 0) {
            back = fresnel(c, sqrt(outSquared), index, 1);
            float3 world = toWorld * p + shard.position;
            float3 g = toWorld * refract(green, -n, index);
            float3 part = left * (1 - back);
            if (bounce < 3) {
                float3 r = refract(red, -n, indices.r), b = refract(blue, -n, indices.b);
                r = any(r != 0) ? toWorld * r : g;                 // refract gives 0 for total reflection
                b = any(b != 0) ? toWorld * b : g;
                float3 seen = 0, words = 0;
                if (metal::distance(r, b) > 0.0005) {
                    for (int i = 0; i < 7; i++) {
                        float t = i / 3.0 - 1;                     // -1 red, 0 green, 1 violet
                        float3 way = normalize(t < 0 ? mix(g, r, -t) : mix(g, b, t));
                        seen += rainbow[i] * outside.light(world, way, dull * 2.5);
                        words += rainbow[i] * outside.text(world, way);
                    }
                } else {
                    seen = outside.light(world, g, dull * 2.5);
                    words = outside.text(world, g);
                }
                // Light that leaves to the side can meet a neighbour too. Straight on, the picture behind already has it.
                if (bounce < 2 && dot(g, normalize(world - frame.eye)) < 0.88 && max3(part.r, part.g, part.b) > 0.05) {
                    float aside = smoothstep(0.88, 0.7, dot(g, normalize(world - frame.eye)));
                    Meeting m = meet(world, g, shard, shards, allPlanes, outside);
                    seen = seen * mix(float3(1), m.keeps, aside) + m.adds * aside;
                }
                light += part * seen;
                text += part * words;
            } else {
                light += part * outside.light(world, g);
            }
        }
        left *= back;
        if (max3(left.r, left.g, left.b) < 0.015) break;
        red = reflect(red, n);
        green = reflect(green, n);
        blue = reflect(blue, n);
        // A bump must not send the light through the wall.
        if (dot(green, planes[hit].xyz) > -0.01) green = normalize(green - planes[hit].xyz * (dot(green, planes[hit].xyz) + 0.02));
    }
    light += left * outside.around(toWorld * green) * 0.5;     // the rest that is still trapped

    if (frost > 0) {
        // The side that faces the camera is frosted too: a part of what is seen is only soft light.
        float3 out = toWorld * planes[in.plane].xyz;
        float3 soft = outside.around(out, 5.5) * 0.45 + outside.around(toWorld * view, 5.5) * 0.35;
        light = mix(light, soft * exp(-frame.absorption * 1.2), 0.28 * frost);
        text *= 1 - 0.35 * frost;
    }

    float distance = frame.eye.z - (toWorld * in.place + shard.position).z;
    light = min(light, 60.0);
    if (frame.glassiness < 1) {
        // The pieces are home again and fade into what is behind them: the wall and the plain text.
        float2 uv = in.position.xy / frame.viewportSize;
        light = mix(behind.sample(smooth, uv, level(0)).rgb, light, frame.glassiness);
        text = mix(float3(textAt(uv, frame, letters)), text, frame.glassiness);
    }
    return { float4(light, 1), float4(text * frame.textStrength, distance / FARTHEST) };
}
