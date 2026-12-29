//  The Swift <-> Metal bridge: compiled by both sides, so they agree on the memory layout.

#ifndef ShaderTypes_h
#define ShaderTypes_h

#include <simd/simd.h>

/// The camera stands on the z axis and looks along -z. 1 unit is 10 cm.
typedef struct {
    simd_float4x4 viewProjection;
    simd_float3 eye;
    simd_float3 absorption;      // how much light one unit of glass swallows, per color
    simd_float2 viewportSize;    // pixels
    simd_float2 tanHalfFov;
    simd_float2 textHalfSize;    // of the text block, as a part of the screen
    float refractiveIndex;
    float dispersion;            // difference of the index between the middle of the rainbow and its ends
    float textStrength;
    simd_float2 impact;          // the point of the hit, on the pane
    float crackReach;            // how far the cracks have run from there
    float glassiness;            // 1 = glass, 0 = the pieces have melted into the background
    float bend;                  // how much the pieces shift the letters, 0 = not at all
    float air;                   // 0 = the pane is whole and only the text is there, 1 = dust and beams are visible
    float dust;
    float reflections;           // 1 = real glass
    simd_float3 lamp;            // direction to the lamp that travels around the group
    float lampStrength;
    simd_float3 sun;             // direction to the lamp above and behind the group, whose light is visible in the air
    simd_float3 sunRight;        // across its light
    simd_float3 sunUp;
    float beams;
    float wear;                  // chips and scratches
    float rough;                 // of the broken sides
    simd_float2 paneHalfSize;
    float sinceHit;              // seconds
    float clock;                 // follows the speed slider
} FrameUniforms;

/// One piece of glass in this frame.
typedef struct {
    simd_float3x3 rotation;      // shard space -> world space
    simd_float3 position;
    unsigned int firstPlane;     // its flat sides in the shared list of planes
    unsigned int planeCount;
    float seed;
    simd_float2 home;            // its place in the whole pane
    simd_uint4 neighbours;       // the nearest pieces: this one can mirror them
    simd_float4 nearness;        // 0 = just coming into the list, 1 = close
} ShardUniforms;

/// A corner of a flat side.
typedef struct {
    simd_float3 position;
    unsigned int plane;          // counted from the first plane of the shard
} GlassVertex;

typedef struct {
    simd_float3 ambient;         // the dark room
    simd_float3 glow;            // the light on the wall behind the glass
    simd_float3 keyLight;
    simd_float3 rimLight;
} StudioColors;

typedef struct {
    simd_float3 textColor;
    simd_float2 texelSize;
    float blur;                  // largest circle of confusion, pixels
    float focus;                 // sharp distance from the camera
    float glow;
    float headroom;              // how much brighter than white the screen can be
} LensUniforms;

/// Specks in the air: the first ones are glass powder from the break, the others float around all the time.
#define POWDER_COUNT 1500
#define MOTE_COUNT 420

/// Specks that are only visible where the light of the lamp comes through.
#define BEAM_DUST_COUNT 45000

/// The shadow map of the air: a box of this half size around the group.
#define AIR_REACH 17.0f

/// The wall behind the group.
#define WALL_Z -13.0f

/// Distances are stored in 8 bits, as a part of this.
#define FARTHEST 28.0f

#endif
