# OCWS Water Shader

**An experimental real-time water shader for Multi Theft Auto: San Andreas.**

[![Version](https://img.shields.io/badge/version-1.3-2563eb)](Water_Shader/meta.xml)
[![MTA:SA](https://img.shields.io/badge/MTA%3ASA-1.6.0--9.22470%2B-f97316)](#requirements)
[![Status](https://img.shields.io/badge/status-experimental-eab308)](#experimental-status)

OCWS replaces the stock MTA:SA water surface with layered animated waves,
screen-space reflections, shoreline blending, sun-aware lighting, and runtime
quality controls. The shader adapts to the client depth-buffer capability and
offers presets for lower-end through high-end systems.

![OCWS water shader in game](https://github.com/user-attachments/assets/2ad0cdd2-8f6b-4e33-8eaa-79bc0fdb95a4)

## Experimental status

> [!IMPORTANT]
> Version 1.3 is an experimental shader update. Test it on representative maps,
> weather conditions, hardware, and camera angles before deploying it to a
> production server.

## Highlights

- Real-time screen-space reflections with a sky-color fallback.
- Three animated and rotated normal-map layers to reduce visible tiling.
- Depth-based shoreline color, transparency, and edge blending.
- Sun-tracked specular highlights that follow the in-game clock and weather.
- Optional shallow-water caustics.
- Anisotropic wave filtering with distance and grazing-angle detail fade.
- Three runtime quality presets with different capture costs.
- Live commands for quality, palettes, shader parameters, SSR, and diagnostics.

## Requirements

- **MTA:SA client 1.6.0-9.22470 or newer**.
- Shader Model 3.0-capable graphics hardware.
- Client depth-buffer access for shoreline blending and reflection ray marching.
  OCWS falls back automatically when a depth buffer is unavailable.

## Installation

1. Download or clone this repository.
2. Copy the `Water_Shader` folder into the server's `resources` directory.
3. Refresh the server resources and start `Water_Shader`.

```text
refresh
start Water_Shader
```

The shader applies automatically to the configured water texture patterns.

## Quality presets

Set `config.quality` near the top of `Water_Shader/water.lua`, or use
`/waterquality <0-2>` while the resource is running.

| Level | Wave layers | Reflection blur | Caustics | Capture resolution | Capture rate |
| --- | ---: | :---: | :---: | :---: | :---: |
| `0` Low | 1 | Off | Off | 1/6 | Every third frame |
| `1` Medium | 2 | 5-tap | Off | 1/4 | Every second frame |
| `2` High | 3 | 5-tap | On when enabled | 1/3 | Every frame |

Low quality uses three texture fetches per water pixel; high quality uses ten
before the optional reflection ray march.

## Runtime commands

| Command | Purpose |
| --- | --- |
| `/waterquality <0-2>` | Switch the active quality preset. |
| `/waterpalette <name>` | Apply `river`, `ocean`, `tropical`, `murky`, or `clear`. |
| `/waterparam <name> <value> [g] [b]` | Tune a scalar or RGB shader parameter. |
| `/waterssr 0\|1` | Disable or enable reflection ray marching. |
| `/waterdebug` | Print shader, quality, depth-buffer, and reflection-source status. |

## Configuration

The main settings are grouped near the top of `Water_Shader/water.lua`:

- `config` controls quality, reflection capture resolution and frequency,
  optional caustics, SSR, and the water texture patterns.
- `params` contains the shader values uploaded when the resource starts.
- `palettes` defines the five built-in deep/shallow water color combinations.
- `waveSpeeds` controls the direction and speed of each normal-map layer.

### Color and transparency

- `gShallowWater` and `gDeepWater` define the shallow and deep colors.
- `gDepthBlendRange` controls how quickly shallow water fades to deep water.
- `gMinWaterTransparency` and `gMaxWaterTransparency` control surface alpha.
- `gAlphaDepthRange` controls how quickly the surface becomes opaque with depth.
- `gEdgeFadeRange` softens the shoreline transition.
- `gOccluderBias` separates shoreline depth from objects standing in the water.
- `gWaterBrightness` changes the exposure of the finished surface.

### Surface

- `gUVScale`, `gLayerScale2`, and `gLayerScale3` control wave tiling.
- `gNormalScale`, `gLayerWeight2`, and `gLayerWeight3` control wave steepness
  and the contribution of each detail layer.
- `gDetailFadeStart`, `gDetailFadeEnd`, and `gDetailFadeFloor` reduce distant
  shimmer.
- `gGrazingFadeFloor` reduces aliasing when water is viewed edge-on.
- `gReflectionDistort` controls how strongly waves steer the reflection ray.
- `gSkyTint` controls how much the sky hue influences the water body.

### Reflections and lighting

- `gReflectionScale` controls reflected-image brightness.
- `gReflectionFadeStart` and `gReflectionFadeEnd` blend SSR into the sky
  fallback over distance.
- `gReflectionEdge` fades SSR near the screen border.
- `gRefractionStrength` controls wave-driven distortion of reflection and depth
  lookups.
- `gFresnelPower`, `gFresnelScale`, and `gFresnelBias` define the Fresnel curve.
- `gSSRStepSize`, `gSSRStepGrowth`, `gSSRThickness`, and
  `gSSRForegroundBias` control reflection-ray intersection behavior.
- `gSpecularPower` and `gSpecularIntensity` control the sun highlight.
- `gCausticScale`, `gCausticIntensity`, and `gCausticDepth` control optional
  shallow-water caustics.

Sun direction, sun color, sky gradient, fog distance, and rain damping are
derived from the game state every 250 milliseconds.

## Reflection behavior

Water is naturally most reflective at grazing angles. `gFresnelBias` sets the
straight-down reflection floor; raising it creates a more uniformly reflective,
stylized surface. Darker deep and shallow colors also make subtle reflections
easier to see.

Nearby geometry requires the reflection ray march. When `traceReflections` is
disabled, the projected ray usually reaches the sky fallback instead of nearby
bridges, cliffs, boats, or buildings.

## Troubleshooting

- **Flat shoreline color:** run `/waterdebug` and confirm that a depth-buffer
  format is available.
- **Missing nearby reflections:** confirm that SSR is enabled with `/waterssr 1`
  and use medium or high quality.
- **Reflection speckle:** lower `gReflectionDistort`, increase
  `gSSRThickness` slightly, or reduce the wave-layer weights.
- **Water is too bright:** reduce `gWaterBrightness`, darken the active palette,
  or shorten `gAlphaDepthRange` so the surface becomes opaque sooner.
- **Low performance:** select quality `0` or `1`, increase the reflection
  divisor, or update the reflection capture less frequently.

## Credits

- Developed by Blue Eagle.
- Original planar-depth sampling snippets by Ren712.

## Related projects

- [Eagle Loader](https://github.com/BlueEagle12/MTA-Eagle-Loader) — MTA runtime
  for streaming custom maps and assets.
- [Eagle Editor](https://github.com/BlueEagle12/MTA-Eagle-Editor) — native map
  and RenderWare asset editor.
- [MTA Tool Kit](https://github.com/BlueEagle12/MTA-Tool-Kit) — Blender-based
  Eagle resource authoring tools.

## Community

Join the [Black Bear Studios Discord](https://discord.gg/q8ZTfGqRXj) for support,
project updates, and feedback. Reproducible problems can also be reported on the
[GitHub issue tracker](https://github.com/BlueEagle12/MTA-OCWS/issues).
