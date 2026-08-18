// Water Reflection Shader (MTA:SA) - Blue Eagle
// MTA uses Z-up. toCamera points from the water toward the camera.

#include "mta-helper.fx"

float4 gFogColor                    < string renderState="FOGCOLOR"; >;
int    gFogEnable                   < string renderState="FOGENABLE"; >;
float  gFogStart                    < string renderState="FOGSTART"; >;
float  gFogEnd                      < string renderState="FOGEND"; >;
int    gCapsMaxAnisotropy           < string deviceCaps="MaxAnisotropy"; >;

texture sReflection;
texture sWater;                     // caustic texture (shallow water only)
texture sWaterNormal;
texture gDepthBuffer : DEPTHBUFFER;

//---------------------------------------------------------------------
// Exposed parameters (set from Lua)
//---------------------------------------------------------------------

// Separate switches let each quality preset skip expensive samples.
bool   gWaveLayer2      = true;
bool   gWaveLayer3      = true;
bool   gReflectionBlur  = true;
bool   gEnableCaustics  = true;
bool   gTraceReflection = true;
bool   useDepth         = true;

// Reflection ray march
float  gSSRStepSize   = 2.5;    // first step, world units
float  gSSRStepGrowth = 1.55;   // each step is this much longer than the last
float  gSSRThickness  = 60.0;   // how far behind a surface still counts as a hit
float  gSSRForegroundBias = 3.0;// tolerance before a hit counts as foreground

// Lighting / environment
float3 gSkyColor;                   // average sky, used as ambient tint

float  gSkyTint = 0.25;             // how much sky HUE tints the water body
float3 gSkyColorTop;                // zenith, used for steep reflections
float3 gSkyColorBottom;             // horizon, used for grazing reflections
float3 gSunDirection = float3(0, 0, 1);  // normalised, points TOWARDS the sun
float3 gSunColor     = float3(1, 1, 1);
float  gSunIntensity = 1.0;         // 0 at night, dampened by rain

// Water body
float3 gShallowWater;
float3 gDeepWater;
float  gDepthBlendRange   = 15.0;   // depth over which shallow colour -> deep colour
float  gAlphaDepthRange   = 3.0;    // depth over which the surface becomes opaque
float  gEdgeFadeRange     = 1.0;    // world units of shoreline softening
float  gOccluderBias      = 2.0;    // how far in front counts as an occluder, not a shore
float  gMaxWaterTransparency;
float  gWaterBrightness   = 1.0;    // overall exposure of the surface
float  gMinWaterTransparency = 0.15;

// Surface
float  gUVScale;
float  gNormalScale;
float2 gWaveOffset1;                // pre-wrapped scroll offsets (see water.lua)
float2 gWaveOffset2;
float2 gWaveOffset3;
float  gLayerScale2  = 2.17;        // relative tiling of the detail layers
float  gLayerScale3  = 0.43;
float  gLayerWeight2 = 0.45;        // how much slope each detail layer adds
float  gLayerWeight3 = 0.35;
float  gDetailFadeStart = 90.0;     // flatten waves with distance to kill shimmer
float  gDetailFadeEnd   = 700.0;
float  gDetailFadeFloor  = 0.25;

float  gGrazingFadeFloor = 0.30;    // wave detail left when viewed edge-on

// Reflection
float  gRefractionStrength;
float  gReflectionScale;
float  gReflectionFadeStart = 100.0;
float  gReflectionFadeEnd   = 250.0;
float  gReflectionRayLength = 1500.0;
float  gReflectionEdge      = 0.15; // screen-edge fade width for the SSR term
float  gReflectionDistort   = 0.30; // how much wave normal steers the reflection ray

// BRDF
float  gFresnelPower;
float  gFresnelScale;
float  gFresnelBias;
float  gSpecularPower;
float  gSpecularIntensity;

// Caustics
float2 gCausticOffset;
float  gCausticScale     = 0.06;
float  gCausticIntensity = 0.25;
float  gCausticDepth     = 4.0;     // world units before caustics fade out

float  gFarPlane;
float2 sPixelSize = float2(0, 0);

//---------------------------------------------------------------------
// Samplers
//---------------------------------------------------------------------
sampler2D SamplerReflection = sampler_state {
    Texture   = (sReflection);
    MinFilter = Linear;
    MagFilter = Linear;
    MipFilter = Linear;
    AddressU  = Clamp;
    AddressV  = Clamp;
};
// Anisotropic filtering keeps angled waves sharp and stable.
sampler2D SamplerWaterNormal = sampler_state {
    Texture       = (sWaterNormal);
    MinFilter     = Anisotropic;
    MagFilter     = Linear;
    MipFilter     = Linear;
    MaxAnisotropy = (gCapsMaxAnisotropy);
    AddressU      = Wrap;
    AddressV      = Wrap;
};
sampler2D SamplerWater = sampler_state {
    Texture   = (sWater);
    MinFilter = Linear;
    MagFilter = Linear;
    MipFilter = Linear;
    AddressU  = Wrap;
    AddressV  = Wrap;
};
sampler2D SamplerDepth = sampler_state {
    Texture   = (gDepthBuffer);
    MinFilter = Point;
    MagFilter = Point;
    MipFilter = None;
    AddressU  = Clamp;
    AddressV  = Clamp;
};

//---------------------------------------------------------------------
// Vertex structures
//---------------------------------------------------------------------
struct VSInput {
    float4 Position : POSITION0;
    float2 TexCoord : TEXCOORD0;
};
struct PSInput {
    float4 Position  : POSITION0;
    float4 WorldPos  : TEXCOORD0;
    float4 ScreenPos : TEXCOORD1;
};

PSInput VS(VSInput input) {
    PSInput output;
    output.Position  = mul(input.Position, gWorldViewProjection);
    output.WorldPos  = mul(input.Position, gWorld);
    output.ScreenPos = output.Position;
    return output;
}

//---------------------------------------------------------------------
// Helpers
//---------------------------------------------------------------------
float SampleSceneDepth(float2 uv) {
    float4 texel = tex2D(SamplerDepth, uv);
#if IS_DEPTHBUFFER_RAWZ
    float3 rawval = floor(255.0 * texel.rgb + 0.5);
    float3 valueScaler = float3(
        0.9960938093718177,
        0.0038909914428587,
        1.519918532366665e-5
    );
    return dot(rawval, valueScaler / 255.0);
#else
    return texel.r;
#endif
}

float2 ScreenUV(float4 projPos) {
    float2 uv = projPos.xy / projPos.w * 0.5 + 0.5;
    uv.y = 1.0 - uv.y;
    return uv;
}

float2 Rotate2D(float2 v, float2 sinCos) {
    return float2(v.x * sinCos.y - v.y * sinCos.x,
                  v.x * sinCos.x + v.y * sinCos.y);
}

float3 SampleWaveNormal(float2 uv) {
    return tex2D(SamplerWaterNormal, uv).xyz * 2.0 - 1.0;
}

// Small reflection blur for the medium and high presets.
float3 SampleReflection(float2 uv, float strength) {
    float3 col = tex2D(SamplerReflection, uv).rgb;
    if (gReflectionBlur) {
        col += tex2D(SamplerReflection, saturate(uv + float2( strength, 0.0))).rgb;
        col += tex2D(SamplerReflection, saturate(uv + float2(-strength, 0.0))).rgb;
        col += tex2D(SamplerReflection, saturate(uv + float2( 0.0,  strength))).rgb;
        col += tex2D(SamplerReflection, saturate(uv + float2( 0.0, -strength))).rgb;
        col *= 0.2;
    }
    return col;
}

// Fixed loop counts keep the ray march friendly to D3D9.
#define SSR_STEPS  7
#define SSR_REFINE 4

// Project one point on the ray into screen space.
void ProjectRay(float4 clipStart, float4 clipDir, float t,
                out float2 uv, out float rayLin, out float onScreen) {
    float4 clipP = clipStart + clipDir * t;
    float  invW  = 1.0 / max(clipP.w, 1e-4);

    uv = clipP.xy * invW * 0.5 + 0.5;
    uv.y = 1.0 - uv.y;

    // Match the depth conversion used by the water surface.
    rayLin = 1.0 / max(1.0 - clipP.z * invW, 1e-5);

    onScreen = step(0.0001, clipP.w)
             * step(0.0, uv.x) * step(uv.x, 1.0)
             * step(0.0, uv.y) * step(uv.y, 1.0);
}

// Walk the reflected ray through the depth buffer to find nearby geometry.
// Stepping in clip space avoids extra matrix work inside the loop.
float TraceReflection(float3 startPos, float3 dir, float surfaceLin, out float2 hitUV) {
    float4 clipStart = mul(mul(float4(startPos, 1.0), gView), gProjection);
    float4 clipDir   = mul(mul(float4(dir,      0.0), gView), gProjection);

    float hitWeight = 0.0;
    float tHit = 0.0, tMiss = 0.0;
    float t = 0.0, stepLen = gSSRStepSize;

    // Coarse pass: keep the first valid hit.
    [unroll]
    for (int i = 0; i < SSR_STEPS; i++) {
        float tNext = t + stepLen;
        stepLen *= gSSRStepGrowth;

        float2 uv; float rayLin, onScreen;
        ProjectRay(clipStart, clipDir, tNext, uv, rayLin, onScreen);

        float sceneLin = 1.0 / max(1.0 - SampleSceneDepth(uv), 1e-5);
        float diff     = rayLin - sceneLin;

        // Ignore objects sitting between the camera and the water.
        float notForeground = step(surfaceLin - gSSRForegroundBias, sceneLin);

        // Accept surfaces just behind the ray and soften uncertain hits.
        float hit = onScreen * notForeground * step(0.0, diff)
                  * (1.0 - smoothstep(gSSRThickness * 0.5, gSSRThickness, diff))
                  * (1.0 - hitWeight);

        tHit  = lerp(tHit,  tNext, hit);
        tMiss = lerp(tMiss, t,     hit);
        hitWeight = saturate(hitWeight + hit);
        t = tNext;
    }

    // Refine the hit to avoid visible step bands.
    float lo = tMiss, hi = tHit;
    [unroll]
    for (int j = 0; j < SSR_REFINE; j++) {
        float mid = (lo + hi) * 0.5;

        float2 uv; float rayLin, onScreen;
        ProjectRay(clipStart, clipDir, mid, uv, rayLin, onScreen);

        float sceneLin = 1.0 / max(1.0 - SampleSceneDepth(uv), 1e-5);
        float behind   = step(0.0, rayLin - sceneLin);

        hi = lerp(hi, mid, behind);
        lo = lerp(mid, lo, behind);
    }

    float rayLin, onScreen;
    ProjectRay(clipStart, clipDir, hi, hitUV, rayLin, onScreen);
    return hitWeight * onScreen;
}

//---------------------------------------------------------------------
// Pixel Shader
//---------------------------------------------------------------------
float4 PS(PSInput input) : COLOR0 {
    float3 worldPos = input.WorldPos.xyz;

    // Reuse one square-root result for direction and distance.
    float3 camDelta       = gCameraPosition - worldPos;
    float  distSq         = dot(camDelta, camDelta);
    float  invDist        = rsqrt(max(distSq, 1e-6));
    float3 toCamera       = camDelta * invDist;
    float  cameraDistance = distSq * invDist;

    //-----------------------------------------------------------------
    // Rotated wave layers hide the normal map's repeating pattern.
    //-----------------------------------------------------------------
    float3 waveNormal = SampleWaveNormal(worldPos.xy * gUVScale + gWaveOffset1);

    // Detail layers break up tiling without overpowering the main waves.
    if (gWaveLayer2) {
        float2 uv2 = Rotate2D(worldPos.xy, float2(0.5446, 0.8387))     // ~33 deg
                   * (gUVScale * gLayerScale2) + gWaveOffset2;
        float3 n2 = SampleWaveNormal(uv2);
        waveNormal = float3(waveNormal.xy + n2.xy * gLayerWeight2, waveNormal.z * n2.z);
    }
    if (gWaveLayer3) {
        float2 uv3 = Rotate2D(worldPos.xy, float2(-0.9205, 0.3907))    // ~-67 deg
                   * (gUVScale * gLayerScale3) + gWaveOffset3;
        float3 n3 = SampleWaveNormal(uv3);
        waveNormal = float3(waveNormal.xy + n3.xy * gLayerWeight3, waveNormal.z * n3.z);
    }

    // Flatten distant waves to reduce shimmer.
    float detailFade = 1.0 - saturate((cameraDistance - gDetailFadeStart)
                                    / max(gDetailFadeEnd - gDetailFadeStart, 1e-3));
    detailFade = lerp(gDetailFadeFloor, 1.0, detailFade);

    // Also soften waves near the horizon, where they alias the most.
    float grazing = saturate(toCamera.z);
    detailFade *= lerp(gGrazingFadeFloor, 1.0, sqrt(grazing));

    // Scale the slope, then return to a unit normal.
    waveNormal.xy *= gNormalScale * detailFade;
    waveNormal = normalize(waveNormal);

    float2 refractionOffset = waveNormal.xy * gRefractionStrength;

    //-----------------------------------------------------------------
    // Depth
    //-----------------------------------------------------------------
    float2 screenUV = ScreenUV(input.ScreenPos) + 0.5 * sPixelSize;

    // The reflection trace also needs the water surface depth.
    float projectedDepth = input.ScreenPos.z / input.ScreenPos.w;
    float surfaceLin     = 1.0 / max(1.0 - projectedDepth, 1e-5);

    float waterPixelDepth = 1.0;
    if (useDepth) {
        // Use the wavy depth near shore, but fall back when it hits a foreground
        // object. This prevents halos around players, posts, and boats.
        float2 depthUV = saturate(screenUV + refractionOffset * 0.5);
        float  offsetZ = SampleSceneDepth(depthUV);
        float  centerZ = SampleSceneDepth(screenUV);

        float useOffset = step(projectedDepth, offsetZ);
        float sampledSceneDepth = saturate(max(0.915, lerp(centerZ, offsetZ, useOffset)));

        // This is accurate enough for GTA's projection.
        float linearSceneDepth = 1.0 / (1.0 - sampledSceneDepth);

        float waterHeightOffset = worldPos.z / 20.0;
        float rawDepth = (linearSceneDepth - surfaceLin) + waterHeightOffset;

        // Foreground objects should not make the water transparent.
        float occluded = step(rawDepth, -gOccluderBias);
        waterPixelDepth = lerp(min(10.0, rawDepth), 10.0, occluded);
    }

    float edgeFade   = smoothstep(0.0, gEdgeFadeRange, waterPixelDepth);
    float depthBlend = smoothstep(0.0, gDepthBlendRange, waterPixelDepth);

    //-----------------------------------------------------------------
    // Reflection
    //-----------------------------------------------------------------
    // Use a calmer normal for tracing so reflections do not turn into speckles.
    // The detailed normal is still used for lighting.
    float3 reflectNormal = normalize(lerp(float3(0.0, 0.0, 1.0),
                                          waveNormal, gReflectionDistort));
    float3 reflectionDir = reflect(-toCamera, reflectNormal);

    // Sky fallback: pick between horizon and zenith by how steeply we bounce.
    float3 skyReflection = lerp(gSkyColorBottom, gSkyColorTop,
                                saturate(reflectionDir.z)) * gReflectionScale;

    // Sample every pixel because D3D9 needs stable texture derivatives.
    float3 reflectionPos = worldPos + reflectionDir * gReflectionRayLength;

    // Use the separate matrices because MTA may leave gViewProjection empty
    // for world-texture shaders.
    float4 reflectedProj = mul(mul(float4(reflectionPos, 1.0), gView), gProjection);

    // Reject points behind the camera.
    float behindCamera = step(0.0001, reflectedProj.w);
    float2 reflectionUV = ScreenUV(float4(reflectedProj.xy,
                                          reflectedProj.z,
                                          max(reflectedProj.w, 0.0001))) + refractionOffset;

    // Fade the sides and bottom before screen clamping creates bad reflections.
    float edgeSides  = smoothstep(0.0, gReflectionEdge,
                                  min(reflectionUV.x, 1.0 - reflectionUV.x));
    float edgeBottom = smoothstep(0.0, gReflectionEdge, 1.0 - reflectionUV.y);
    float edgeValid  = min(edgeSides, edgeBottom);

    // Distance only softens the reflection, it must not remove it.
    float distanceFade = saturate(1.0 - smoothstep(gReflectionFadeStart,
                                                   gReflectionFadeEnd,
                                                   cameraDistance));

    float blurStrength = lerp(0.01, 0.001, distanceFade);

    // Single-tap fallback for anything the ray march misses.
    float3 farColor = tex2D(SamplerReflection, saturate(reflectionUV)).rgb * gReflectionScale;
    float3 reflection = lerp(skyReflection, farColor, edgeValid * behindCamera);

    // Depth-traced reflection of actual geometry.
    if (gTraceReflection) {
        float2 traceUV;
        float  traceHit = TraceReflection(worldPos, reflectionDir, surfaceLin, traceUV);

        traceUV += refractionOffset;

        float2 tEdge     = saturate(1.0 - abs(traceUV * 2.0 - 1.0));
        float  traceEdge = smoothstep(0.0, gReflectionEdge, min(tEdge.x, tEdge.y));

        // Blend the sampled colors, not two unrelated screen positions.
        float3 traceColor = SampleReflection(saturate(traceUV), blurStrength) * gReflectionScale;
        reflection = lerp(reflection, traceColor, traceHit * traceEdge);
    }

    //-----------------------------------------------------------------
    // Water body colour
    //-----------------------------------------------------------------
    float3 waterColor = lerp(gShallowWater, gDeepWater, depthBlend);

    // Keep the sky's brightness, but use only a little of its color.
    float  skyLuma = dot(gSkyColor, float3(0.299, 0.587, 0.114));
    float3 ambient = lerp(skyLuma.xxx, gSkyColor, gSkyTint);

    float3 bodyColor = waterColor * ambient;

    if (gEnableCaustics) {
        float causticFade = (1.0 - saturate(waterPixelDepth / max(gCausticDepth, 1e-3)))
                          * gSunIntensity * edgeFade;
        float2 causticUV = worldPos.xy * gCausticScale
                         + waveNormal.xy * 0.15 + gCausticOffset;
        // Use the caustic texture as brightness and let sunlight set the color.
        float caustic = dot(tex2D(SamplerWater, causticUV).rgb, float3(0.299, 0.587, 0.114));
        bodyColor += caustic * gSunColor * gCausticIntensity * causticFade;
    }

    //-----------------------------------------------------------------
    // Fresnel + specular
    //-----------------------------------------------------------------
    float NdotV   = saturate(dot(waveNormal, toCamera));
    float fresnel = saturate(gFresnelBias + gFresnelScale * pow(1.0 - NdotV, gFresnelPower));

    // Widen and dim distant highlights to prevent sparkling.
    float3 halfVector = normalize(toCamera + gSunDirection);
    float  specAngle  = saturate(dot(waveNormal, halfVector));
    float  specPower  = max(gSpecularPower * detailFade, 4.0);
    float3 specular   = pow(specAngle, specPower)
                      * gSpecularIntensity * detailFade * gSunIntensity * gSunColor;

    //-----------------------------------------------------------------
    // Composite
    //-----------------------------------------------------------------
    float4 outColor;
    outColor.rgb = (lerp(bodyColor, reflection, fresnel) + specular) * gWaterBrightness;

    // Shallow water is clearer from above and more opaque at grazing angles.
    // Use a short depth ramp so deep water does not look washed out.
    float alphaDepth = smoothstep(0.0, gAlphaDepthRange, waterPixelDepth);
    float alpha = lerp(gMinWaterTransparency, gMaxWaterTransparency, alphaDepth);
    outColor.a  = saturate(lerp(alpha, gMaxWaterTransparency, fresnel)) * edgeFade;

    if (gFogEnable) {
        // Fall back to the far clip when GTA does not provide FOGEND.
        float fogEnd  = (gFogEnd > gFogStart) ? gFogEnd : max(gFarPlane, gFogStart + 1.0);
        float fogFade = smoothstep(gFogStart, fogEnd, cameraDistance);
        outColor.rgb  = lerp(outColor.rgb, gFogColor.rgb, fogFade);
    }

    outColor.rgb = saturate(outColor.rgb);
    return outColor;
}

technique WaterPlanarReflection {
    pass P0 {
        AlphaBlendEnable = TRUE;
        VertexShader = compile vs_3_0 VS();
        PixelShader  = compile ps_3_0 PS();
    }
}
