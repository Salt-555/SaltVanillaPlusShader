# Halo Look 0.17.80

A Horizon shader pack (shader API 0.2, WGSL) for the Strix Halo APU. No ray tracing: the
shadow is a shadow map, the water mirror is a planar reflection, everything else is
screen-space or analytic. With a LabPBR texture pack (SPBR tested) it decodes the format
fully: vector-F0 metals, sun backlight through translucent foliage, rain-darkened porous
materials, per-texel emission, and optional height relief geometry near the camera.
Written against `docs/shaders.md` and
`docs/api/shaders-reference-0.2.md` in the Horizon tree.

## Stages

| Stage | File | What it does |
|---|---|---|
| `[sky]` | `sky.wgsl` | vanilla's sky plus horizon scatter at a low sun, a deeper zenith, greyer in rain, stars and aurora at night |
| `[vertex]` | `vertex.wgsl` | wind: sways the leaf, plant and vine sprite classes the manifest maps in `[[materials]]`; two-block plants ride one beam curve split across their half-sprites (ids 7/6) so the joint never shears; stacked stalks (id 10, sugar cane) sway as rigid columns so the block-part joints never tear |
| `[weather]` | `weather.wgsl` | rain and snow streaks: sky-tinted, sun/moon-backlit, torch-warmed, brightening with the sky shell's lightning |
| `[displacement]` | manifest + `material.wgsl` | SPBR height grid near the camera: the engine remeshes the face, `displacement()` supplies per-texel depth; gated by the Surface geometry option |
| `[material]` | `material.wgsl` | LabPBR normals and specular, coloured block light, and water: a traveling dispersive swell with breathing modulation (hand-unrolled, frame-constant terms read from the wave clock), scrolled ripple maps, the vanilla flow-boil overlay close in, depth absorption, foam, planar mirror, distance-scaled glitter |
| `[shadow]` | manifest | 1024 map over 64 blocks, player-selectable resolution and distance |
| `[frame]` | manifest | fog = "pack": the pack mixes fog itself — vanilla's law verbatim everywhere, surface and underwater (0.17.76: the pack's own underwater haze ceiling and uw_sky proxy retired; underwater rides the engine's water fog whole, entities included) |
| `[reflection]` | manifest | three-sixteenths-res planar water mirror: the planar draw is a full second world pass, the pack's one big bill at native 4K; sampled plain-bilinear, Fresnel-gated per water pixel, and graded like open water — skin cap, subsurface tint, slope-lobe spread, double-path haze, foam silences the mirror |
| `[[before_world]]` | `pre/wave_clock.wgsl` | one dispatch a frame: folds the sea's frame-constant sines and time products (22 transcendentals per water pixel) into the `wave_clock` buffer the material stage reads; also accumulates the monotonic clock the travel/scroll phases ride (frame.time wraps hourly) |
| `[[before_world]]` | `pre/sky_lut.wgsl` | 32K threads a frame evaluate aurora, the 5-lobe moon coronet, airglow, warm low-sun scatter and lightning into the 256x128 `sky_lut` the sky stage bilinearly samples, replacing per-pixel chains on 8.3M sky pixels |
| `[[post]]` | `post/shade.wgsl` | half-res sun/moon shadow with a distance fade, tint through water and glass, 6-tap contact shading (reverse-Z fast reject); packs linear distance in A |
| `[[post]]` | `post/god_rays.wgsl` | quarter-res volumetric march: four jittered shadow-map samples per ray; sun by day, moon (the night caster) by night |
| `[[post]]` | `post/rays_accum.wgsl` | shaft history: reprojects last frame's cell by the engine's camera-motion law, neighbourhood-clamps it, blends ~thirteen frames of four-step samples |
| `[[post]]` | `post/bloom_bright.wgsl` | quarter-res bright pass, soft knee at white |
| `[[post]]` | `post/bloom_blur.wgsl` | quarter-res 5-tap bilinear horizontal blur (folds the 7-tap 1/(1+0.55 i^2) kernel exactly) |
| `[[post]]` | `post/bloom_blur_v.wgsl` | the vertical leg, pair-split so each reads one cache-resident strip |
| `[[resource]]` | `rays_hist` | the kept shaft history: quarter-res rgba16float + linear distance in A, held across frames within a view |
| `[[resource]]` | `shade_buf` | the kept half-res shade target: RGB shade + linear distance in A; kept-ness is what preserves its alpha through the engine's post entry (stages.rs POST_ENTRIES_KEPT) so composite's upsample is genuinely depth-guided |
| `[[resource]]` | `sky_lut` | the 256x128 rgba16float Sky-View LUT written before the world, read by `[sky]` |
| `[[resource]]` | `wave_clock` | the frame-constant wave terms: 30 f32 slots (slot 29 = monotonic clock), written by the before-world dispatch, read by `[material] reads` |
| `[[post]]` | `post/composite.wgsl` | shade and shafts upsampled with 4-tap joint-bilateral depth filters (linear distance in A), bloom add, ground fog with a shadow verdict, aerial perspective, time-of-day grade, vignette, edge-directed smoothing by `textureLoad`; mirrors the producers' blackout gates so black targets are never read |
| `[[tonemap]]` | `tonemap.wgsl` | the ACES filmic fit or AgX (option), last |
| shared | `common.wgsl` | luma, Fresnel, specular, normal mapping, world reconstruction, sky gradient, integer value noise, the wave-clock tables, the shaft lobe constants |
| `[[lights]]` | manifest | the colored block light's hues: seven color groups mapped to named blocks (torch, soul, redstone, lava/fire, glowstone, sea-lantern, amethyst) |
| `[[textures]]` | `textures/ripple_a.png`, `ripple_b.png` | tileable capillary normal maps (generated band-limited, seamless by construction) |

## Water

The surface is a broadband field, not a sum of tones: three octaves of aperiodic
lattice noise — a ~45-block swell, a ~15-block wind sea and a ~7-block chop — each
riding its own fixed bearing off a LIVE wind heading (noise-steered, applied to all
three at once); life
envelopes fade patches out and back in independently. Two well-spaced octaves plus
the tileable ripple layers cover the visible spectrum; the octave count is a cost
law (0.17.32, owner's budget call), and what killed the banding was noise's
aperiodicity, which survives at three. Since 0.17.35 the octaves are stretched ALONG
the wind (swell wavelength ratio 1.9, wind sea 1.55, chop 1.35 — crests run with the weather, the
way real wind-sea does), the cull measures the pixel's footprint along each
octave's own bearing instead of worst-axis, and the sun-directed glint, sparkle
and crest glow all fade on the mirror's aerial-haze ramp, so far water converges
to one sky gloss instead of stacking white. A tone-sum interferes — with itself across the view and with the
pixel grid — and the beats are the banding older versions showed; noise has no beats to
draw, and each octave additionally ramps itself to zero as its lattice cell projects
below ~1.3 px (`keep` in `wave_field`, keyed to the warped sample position's footprint support
along the octave's own bearing): the far sea loses the fine octaves instead of aliasing them, so the
horizon gets cheaper with distance instead of shimmering.

Each octave scrolls along its own bearing on deep-water dispersion, `omega = sqrt(1.74*k)/sqrt(S2)` — crests travel their own squeeze-corrected celerity
— the same physical table vanilla's own water animation approximates — so the long swell
overtakes the chop along one wind bearing. The frame-constant scroll and breathing folds
ride the clock's monotonic `tm` (frame.time wraps hourly; nothing linear in time touches
it). Each octave's slide is modulated by its own pairwise-irrational breathing period
(~39-53 s), bounded so no octave ever walks backwards: the sea surges and eases and never
stalls in lockstep. Since 0.17.57 the travel RATE breathes ±25% with the same envelope (wave age: tall sea and fast sea co-vary like weather), and the calm/rough patch field is wind-steered and bites the chop octave several times deeper than the swell. Height, gradient and Laplacian come out of ONE noise pass per
octave: `vgrad()` returns quintic lattice noise and its own analytic derivatives from
the same four corner hashes (quintic because a C1 kernel's Laplacian sawtooths at cell
bounds and would draw grid-aligned foam). The first single-pass-free version (0.17.30)
probed three heights per pixel and tripled the water bill; that was the perf lesson,
recorded here so nobody re-probes. Amplitudes and the curvature/height factors were
solved in numpy f32 against the old spectrum's foam-crest, crest-glow and slope-RMS
response fractions, so the sliders kept their meaning. Each octave's height now carries a chain-consistent second-order warp h→h+εh² (sea_cal6, 0.17.57): sharp crests, flat troughs, and bound harmonics partly filling the swell-to-chop gap — no extra fetches. Fine chop is two isotropic tileable normal maps,
orbital sway plus a net drift along the wind tuned to the celerity of the octaves each layer rides (0.17.57), patch-mixed, shore-weighted (wind chop
is born in the shallows: full energy in the first blocks of depth, 30% in open deep water),
and faded out by distance because pack textures carry no mip chain. The two scales compose: the chop layers are looked
up displaced by the swell slope they ride (`q_r`), so capillary waves crowd onto swell
faces — the classic two-scale method, for zero extra fetches. Close in, the boil:
`block_texture(input.uv)` — the engine's own query returns the water block's current
animation frame, cycled at tick rate, on UVs the fluid mesher has already rotated by the
block's flow vector. Direction and speed are the sim's, not ours; four hand-rolled
substitutes got them wrong before we asked. The pattern multiplies onto the composited
water pixel at up to the slider's value (60% at the default) inside ten blocks, gone by thirty — the fade also
keeps a 32-pixel feature out of the shimmer band — and its weight rides divided by the
surface alpha, so the cap means that fraction on screen even on thin cascade sheets. The
detail slope drives the normal, the mirror, and — the cue that makes near water read wet —
the refraction of the bed; below a 0.55% tilt the ripple layer ramps to zero and its two un-mipped fetches, patch-mix noise and
rotations are skipped whole. Every frame-constant term of the spectrum (life envelope, travel angle, breathing sway, ripple
drift) arrives precomputed from the `[[before_world]]` wave clock — one dispatch a frame instead of twenty-two transcendentals
per water pixel.

And the water asks the sun: glitter, sparkle, crest transmission and the foam's
white ride one shadow-map compare — the composite pass's own surface law (clamped
uv, past-the-edge fade toward true shadow), the shade pass's sunrise ramp, up
offsets at terrain parity so the dark edge stays welded to the rock that casts
it, and the same optional softness taps, so the water terminator softens when
the terrain's does. Offsets along the light stay seam-sized rather than
acne-sized: water casts into the map's translucent copy and can't shadow itself.
The verdict splits the way the light does — the specular terms fall to a 0.12
floor (a cliff's penumbra at water is razor-thin) while the foam falls to a
diffuse 0.45 — so glitter dies clean in a cliff's cast while the foam only
dulls, and canopy patches drift light across a pond. The mirror and the deep
body stay out of it: reflected sky visibility is not sun visibility, and
ambient is the lightmap's business.

Domain warp on the sample position, a calm/rough group envelope, and the foam mask are all
noise. **No periodic intensity term survives anywhere in the pack**: a single plane wave
used as a mask is parallel bands, which is what earlier versions showed.

Value noise uses an integer lattice and a u32 bit-mixing hash, exact at any world
coordinate. The `fract(sin(x)*43758.5453)` family is not: at a few hundred blocks out its
argument reaches a few thousand radians, f32 spacing there is ~2.4e-4, and the multiply
turns that into ~9 whole units, so the pattern re-rolls on every camera move. The engine
snaps the terrain origin to 1/65536 block while `frame.camera_position` keeps the exact
camera, which guarantees such a move.

Water depth comes from `opaque_depth`, reconstructed through the frame matrices, and drives
Beer-Lambert absorption (red first, so deep water goes blue-green), depth-scaled
refraction, shoreline alpha fade, foam on shallow bottoms, wave amplitude die-off in the
shallows, and the chop weighting above. The swell octave reads depth as a pattern-SLIDE: equal depth =
equal pattern slides crests along the shoreline, the cheap form of wave refraction —
faded out by 70 blocks, where the depth buffer turns into LOD-quantized geometry and a
depth-keyed pattern would seam at every chunk edge.

## Options

Options > Video Settings > Shaders > Shader Packs > Halo Look. A main page plus four
sub-pages, listing all 41 options as the menu actually files them:

**Light and shadow** (12): `shadows`, `shadow_resolution`, `shadow_distance`,
`shadow_softness`, `contact_ao`, `god_rays`, `moon_shafts`, `specular`, `sss_back`,
`surface_geometry`, `pbr_relief`, `ore_glow`.
**Colour** (14): `bloom`, `tonemap_curve`, `saturation`, `warmth`, `clarity`, `vignette`,
`film_grain`, `edge_smooth`, `sky_haze`, `stars`, `aurora`, `moon_halo`, `night_grade`,
`night_dread`.
**Wind** (5): `wave_strength`, `storm`, `ground_fog`, `fog_line`, `aerial_haze`.
**Water and lamps** (10): `reflections`, `water_waves`, `wave_bend`,
`reflection_distort`, `refraction`, `water_murk`, `water_foam`, `sparkle`,
`vanilla_flow`, `colored_light`.

The two that cost the most are **Water mirror** (a second world draw at three-sixteenths resolution
every frame, even with no water in view) and **Shadow resolution** (terrain in the light's
square is drawn again each frame).

## Trade-offs, from their docs

- Any pack's post chain replaces Horizon's resolve: TAA, FXAA, upscaling and FSR frame
  generation do not run, and the camera is never jittered, so temporal AA is impossible
  here. The composite does its own edge-directed smoothing instead.
- `[shadow]` frames take the CPU culling path, and translucent batching reverts while the
  pack runs. Picking the pack at startup avoids a world remesh.
- Specular on solid terrain needs a normal map. A block face has a flat normal, so a
  highlight is near-constant across it and paints the whole face pale. That is what the
  removed rain sheen did, at +29% luma over 82% of pixels. Water keeps its glint because
  the wave field varies the normal per fragment.
- Coloured block light is a hue shift on the block-lit part, not a separate light source.
- Pack textures upload with no mip chain, so anything sampled from one (the ripple maps)
  must fade to zero with distance itself, or it will shimmer.

## Lessons recorded in the code

- Bloom amplifies, it does not invent (owner's battery, 0.17.73). Turning
  bloom off made the knife-edge flashes vanish - the carrier is the bloom
  blur (Bevy #26335 shape exactly), and the hot pixels feeding it are FINITE
  (they passed the 0..100000 band-reject), so NaN gates were never going to
  catch them: the bloom input now clamps per pixel to a ceiling (24/channel)
  far above anything the world legitimately renders and far below grazing
  garbage. Carrier armor is not a cure - the producer of the hot pixel is
  still unnamed; it is now, however, invisible until some other channel
  carries it.
- The grass-side brown ring is the GRID TAKEOVER itself, not the fade, not
  relief, not lighting (falsification chain, 0.17.74-75: ring stayed at ~10
  blocks when distance went 12->20 AND when relief went to 0). Measured
  facts: SPBR grass_block_side.png rows 0-3 are ALL SIXTEEN pixels dirt
  brown (89,61,41); the green fringe is the separate coplanar
  grass_block_side_overlay.png sprite (grey 127-169 tinted green by biome).
  The grid pick predicate (engine displace.rs:42-44) takes a face iff opaque
  + n-map mean height < 0.998 - it never asks the pack's displacement(), so
  relief=0 still hands the face to the grid. Takeover discards the flat copy
  and redraws the base as its own instance, coplanar with the overlay fringe
  but WITHOUT the flat path's model-order guarantee (mesher orders coplanar
  quads so the fringe wins; grid instances are atomically picked). Coplanar
  base-vs-fringe then resolves per-fragment by depth luck: the brown top
  rows, which no render path has ever shown until the grid split the pair,
  flicker through. Fix door the engine already has: sprites with n-alpha
  mean >= 0.998 are declined ("a height that varies"). A manifest cannot
  decline a sprite ([displacement] exposes only distance/cells/option).
- A feature toggle must turn the FEATURE off, not switch which implementation
  runs it (owner's rule, 0.17.71). "Surface geometry" gated only the engine
  displacement grid, while per-pixel relief keyed off a separate slider — so
  the toggle in its OFF position still ran a full relief path, which made the
  knife-edge flash undebuggable by toggle and defeated the user's intent. The
  bool option now gates the height paths directly (material.wgsl
  height_strength), off means nothing relief-related runs. Every [[options]]
  entry sets the same-named `override` on every pipeline that declares it
  (docs/api/shaders-reference-0.2.md), so a bool option reaches the fragment
  stage; no engine help needed.
- POM parallax raymarching deleted outright (owner's call, 0.17.72). Its
  failure shape was structural, not a tunable: the ray step divides by
  dot(view, normal), grazing faces floor it (0.18), and the UV offset explodes
  - the march lands on far texels of the same sprite and PROMOTES THEM TO
  ALBEDO, finite colors no NaN/range gate can reject. Depth on block faces
  belongs to the real displacement grid or nowhere; a per-pixel impostor that
  answers to no depth buffer cannot be made correct by clamping its math.
  If a similar fake depth is ever revisited, it must reject grazing fragments
  outright (return unshifted) rather than clamp its divisor.
- A post pass's OUTPUT ALPHA survives the engine's entry point only when `output`
  names a kept `[[resource]]` (stages.rs POST_ENTRIES_KEPT vs the generic entry's
  `vec4(rgb, 1.0)`). A data channel packed into a plain post target's alpha is
  destroyed at the write, silently: the shade_buf bilateral upsample ran on a
  constant-1.0 depth channel for three versions before the 0.17.21 review fleet
  caught it. Pack the channel, declare the resource.
- `frame.time` wraps to 0 every hour (Frame table). EVERYTHING riding it moves
  in one frame at the wrap: a term LINEAR in it (a travel phase, a texture scroll)
  teleports its whole accumulated phase; a SINE of it re-rolls its phase (the
  three-octave sea's life envelope rode a sine of frame.time and jumped the whole
  sea ~70% in one frame, once an hour, until 0.17.56 put it on the monotonic
  clock — the sine was quieter than the linear term, not safe). All water time
  rides the monotonic clock in wave_clock slot 29; only bounded patterns with
  nothing amplitude- or geometry-riding them (puddle rings, film grain) may ride
  frame.time directly.
- Merging bloom bright and blur into one pass measured 0.217 ms against 0.133 ms for the
  pair: the tap blur reads a small cache-resident target, while each merged tap re-reads
  the full-size `scene_color` with bilinear filtering. Fewer passes is not fewer fetches.
- A pack `output` target's name collides with an `override` of the same name; the prelude
  declares the target.
- Shared code in `common.wgsl` is compiled into EVERY stage's module, so it may only use
  bindings every stage's prelude declares — the shadow verdict blocks are near-duplicates
  in `god_rays` and `composite` by necessity, cross-noted at both sites (sky, vertex,
  weather and tonemap preludes carry no shadow bindings; material's does).
- Light bleed needs the shadow verdict on the FULL amplitude: an unoccluded floor under a
  glow (the old `0.15 + 0.85 * beam`) draws a haze through cliffs.
- A hand-placed wave list at evenly-spaced bearings and wavelengths is a lattice generator;
  so are round-number angles. Bearings and periods stay irrational relatives.
- Point-indexed rain rings on block-world water never survive contact with shorelines or
  distance (clean-cut corners where a ring crosses the water silhouette; saucers at range).
  The whole feature was cut at 0.15.6; the boil overlay carries the rain-adjacent life instead.
- Screen derivatives of a branch-guarded texture fetch can compute on divergent quads, and
  there the result is undefined. The boil's guard sits at weight 0.003, not 0, so its
  boundary ring can hold garbage gradients — bounded small by the clamp and the weight
  (< 5e-4 slope, unmeasurable) but not zero. If that fetch is ever restructured, hoist the
  derivative calls out of the guard and keep only the fetch itself guarded.

- Only the solid material pipelines write the surface target (engine:
  `native_material.rs:864`), so `surface_at` / skylight reads are zero on every
  water pixel. Any post effect gated on surface data silently loses lakes; the
  water-identity lever is `frame.has_reflection` + `frame.water_plane` (see the
  ground-fog block in `post/composite.wgsl`), not the surface target.

- Surface geometry claims OPAQUE quads only, so a sprite with a coplanar
  overlay companion (grass_block_side and its fringe) breaks both ways once
  the base rides the grid: displaced, the base bulges past the flat overlay;
  flat, the grid and the overlay z-fight by float-path epsilon. No pack-side
  displacement() answer exists - the fix is engine pairing. Option stays off
  by default until then.

- The grazing white-flash class has a name and a lineage: normals built from
  `normalize(cross(dpdx, dpdy))` go non-finite exactly as a face plane crosses
  the eye (zero-area pixel quad), and the FLASH is that NaN propagated by
  bloom - "nearly invisible without bloom on" (Bevy #26335, same WGSL/wgpu
  stack; Unity UUM-153167 same chain; UE 5.3 fixed it by filtering the bloom
  input). Guards at individual math sites inside a material stage do not end
  the class (tried at 0.17.63-65: flash survived every in-material guard):
  filter the bloom input and band every consumer. WGSL removed `isFinite`
  (gpuweb#2270) because backends may assume NaNs cannot exist - the per-
  channel magnitude band is the canonical portable idiom, not invention.

- Wind anchors by sprite-local uv, and a two-block plant is two sprites:
  self-rooting each half pins the upper part's bottom while the lower part's
  top swings full amplitude - a guaranteed shear across every joint line.
  The ecosystem wave law keys amplitude on height above the PLANT base; our
  API's only per-part handle is the sprite id, so the halves get ids 6/7 and
  one beam curve (H/2)^1.6 split across them. When a sprite-keyed hook meets
  a multi-part model, ask what the whole object's curve is before writing
  the per-sprite one.

- A pack that replaces half of a coupled engine law inherits the other half as
  an artifact (owner's teardown, 0.17.76 retirement). Underwater, the engine
  pairs a fog-DISTANCE ramp (24→96 blocks over 30 s of water vision) with a
  fog-COLOR brightening over the same timer; vanilla hides the color lift inside
  the opaque distance wall, so the two read as one gradual adaptation. The pack's
  custom haze took the engine's brightening `fog_color` as its tint but owned
  the distance law itself with a ~75-95% haze ceiling — so the lift painted most
  of the screen while it rose (a "wet glow" for ~30 s) and the instant the eye
  left the water `brighten` dropped to zero and everything snapped dark. The
  whole underwater branch (uw_sky proxy, haze ceiling, murk underwater coupling)
  is gone; fogged() runs vanilla's law verbatim everywhere. Where a look is
  indistinguishable from vanilla at this cost, delete the code.

## Build, check, install

    horizon-shader check .
    horizon-shader pack .          # writes halo_look-<version>.hshader

Copy the folder or the `.hshader` into `shaderpacks/` beside `options.txt`.
`HORIZON_SHADER_PACK=halo_look` forces it for development. A saved pack is re-checked twice a
second, so edits hot-reload; the client's chat says "Shader pack Halo Look reloaded".

## Measuring

    horizon-ctl gpu-passes on
    horizon-ctl bench 6            # SECONDS, not frames; replies shader_passes beside gpu_passes

Clear the throttles first or the numbers are a limiter, not the engine:
`options-set inactivityFpsLimit minimized`, `pauseOnLostFocus false`, `enableVsync false`.
`[budget] gpu_ms = 2.0` is the declared target.

MIT for the pack code. No Mojang assets ship inside: the boil queries the engine's
own atlas through the shader API.
