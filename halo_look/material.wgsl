// Each point of a block's surface: vanilla's light, then LabPBR normals and specular,
// coloured block light, and water that mirrors the world about its plane.
// `shaded_tint` is the free path: it carries vanilla's tint, shade and ambient occlusion
// without turning on terrain look storage (no world reload, no extra terrain memory).
override specular: f32 = 0.8;
override sss_back: f32 = 1.0;
override pbr_relief: f32 = 0.25;
override surface_geometry: bool = false;
override reflections: bool = true;
override water_waves: f32 = 1.0;
override wave_bend: f32 = 4.0;
override colored_light: f32 = 0.85;
override water_murk: f32 = 1.0;
override water_foam: f32 = 0.6;
override refraction: f32 = 1.0;
override reflection_distort: f32 = 1.0;
override sparkle: f32 = 1.0;
override vanilla_flow: f32 = 0.6;
// the water's sun verdict rides the same toggle as the post shadow pass
// (same pipeline constant, same name): one shadows switch for all sun-cast dark.
override shadows: bool = true;
// and the same softness dial: raise it and water's terminator softens WITH the
// terrain's, on the same taps — one switch for one perceptual property.
override shadow_softness: f32 = 0.0;
override ore_glow: f32 = 0.5;



// The ripple layers' two fixed bearings off the live heading, as exact f32 angle constants
// for the addition formulas in the water branch (cos(h+0.35), sin(h+0.35), cos(h-0.55),
// sin(h-0.55)) — four quarter-rate transcendentals per pixel bought down to eight mults.
const COS35: f32 = 0.939372718334198;
const SIN35: f32 = 0.34289780259132385;
const COS55: f32 = 0.8525245189666748;
const SIN55: f32 = 0.5226872563362122;

// The sea's shape: three octaves of aperiodic lattice noise, not a sum of tones —
// one long swell (~45-block), a wind-sea mid-band (~15-block, added 0.17.55 to
// close the spectral hole that made the two-octave field read as glass with
// ripples at distance), and one chop (~7-block), the fine end left to the
// ripple layers. The octave-count is a cost law, not a beauty law: what killed
// banding was noise's aperiodicity, and well-spaced octaves keep it.
// A finite sum of periodic trains interferes — with itself across the view and with
// the pixel grid — and the beat pattern is the banding; nothing in a tone model can
// stop a train when its crests turn out finer than a pixel. A broadband field has
// no beats to draw, and every octave here switches itself off as its lattice cell
// projects too small ALONG ITS OWN BEARING for the pixel to resolve (the
// directional footprint cull in wave_field: a pixel at grazing view is a long thin
// parallelogram, and each octave is measured against its share of it): the far sea
// loses the fine octaves instead of aliasing them — a cheaper horizon, not a
// shimmering one.
// Each octave has its own fixed bearing off the live wind heading (angle addition
// on exact f32 constants — the sea runs, it does not boil), a lattice spacing from
// a geometric wavenumber cascade (~45-block swell down to ~2.8-block chop), a
// scroll along its own bearing on deep-water dispersion (omega = sqrt(1.74 k)/
// sqrt(S2), the squeeze-corrected celerity — see WF_OMEGA in common.wgsl; the
// frame-constant folds ride the clock's monotonic tm, never frame.time, which wraps
// hourly — nothing linear in time may touch that name here), a life envelope and a
// travel sway, both from pre/wave_clock.wgsl as before. Depth enters only as a
// pattern-slide of the swell octave along the depth contours (equal depth
// = equal pattern — the shore-coupling law, kept); the far sea's floor depth comes
// from LOD-quantized geometry, so that slide fades out by 70 blocks rather than
// drawing a chunk or LOD seam as a crest jump.
// HEIGHT, GRADIENT AND LAPLACIAN COME OUT OF THE SAME PASS: vgrad() returns the
// quintic lattice noise's own analytic derivatives off the same four corner
// hashes, so the normal slope (-grad h), crest curvature (-Laplacian, the foam
// and sparkle carrier) and the height itself (crest transmission) cost ONE noise
// stack per octave — not three height probes as at 0.17.30, whose finite
// differences tripled the water bill for numbers vgrad hands over for free. The
// kernel is the quintic smootherstep specifically so the Laplacian is C0 across
// cell bounds (see common.wgsl); amplitude, curvature and height factors were
// re-solved in numpy f32 (sea_cal2 replica of THIS code) to reproduce the old
// seven-train sea's response fractions: P(crest>0), P(foam-crest>0),
// P(crest-glow past the clamp knee) and slope RMS. Crest and foam needed the
// same factor to 1% — the two thresholds agree because the field, not the
// sampling, owns the response.
// The octave tables are var<private> (runtime-indexed reads — the API doc's
// const-array spill warning).
var<private> OCT_K : array<f32, 3> = array<f32, 3>(
    0.14000000059604645, 0.9169999957084656, 0.41999998688697815);
var<private> OCT_A : array<f32, 3> = array<f32, 3>(
    1.7651447057724, 0.6178006529808044, 0.8825723528862);
    // sea_cal5 refit: storm-leaning slopes (RMS 2.35x the 0.17.35 lake state)
    // plus a 15-block mid-band (k=0.42) closing the spectral hole between swell
    // and chop that read as "glass with ripples" at distance (critic round).
// Bearing offsets from the live heading, as exact f32 cos/sin pairs (angle
// addition in wave_field beats seven live sin/cos per pixel).
var<private> OCT_COS : array<f32, 3> = array<f32, 3>(
    0.9915618896484375, 0.7518057227134705, 0.9130889177322388);
var<private> OCT_SIN : array<f32, 3> = array<f32, 3>(
    0.12963414192199707, 0.6593847274780273, 0.4077604413032532);
var<private> OCT_SHORE : array<f32, 3> = array<f32, 3>(
    1.0, 0.0, 0.0);   // 1: this octave's pattern rides the bed
// Wind elongation: real wind-sea crests run longer ALONG the wind than across it.
// Each octave's lattice frame is squeezed by S2 along-wind and stretched by S2
// cross-wind (fa = f/S2, fc = f*S2: the geometric mean stays f, so slope ENERGY is
// invariant and only SHAPE changes — parallel swell lines, mildly stretched chop).
var<private> OCT_S2 : array<f32, 3> = array<f32, 3>(
    1.3784048557281494, 1.1618950366973877, 1.2449899911880493);
    // sqrt of lambda ratio 1.9 / 1.35 / 1.55

const INV_TAU: f32 = 0.15915493667125702;      // 1/(2 pi): radians of travel -> lattice cells

// e1, e2 = the pixel's world-space edge vectors at q (dpdx/dpdy of the warped
// sample position, blocks per pixel), computed by the caller. They span the
// pixel's footprint parallelogram; every octave measures its own directional
// Nyquist against it. Returns vec4(slope.x, slope.y, curvature, height) — the
// same downstream contract as every earlier water version.
fn wave_field(q: vec2<f32>, shore_phase: f32, ch: f32, sh: f32,
              e1: vec2<f32>, e2: vec2<f32>) -> vec4<f32> {
    // Aperiodic patches of calm and rough (shared by every octave, as before).
    let tmw = wave_clock[29u];  // monotonic clock: a lattice translation linear in frame.time teleports once an hour (wave_clock header law)
    let group = 0.70 + 0.30 * vnoise(q * 0.022 + vec2<f32>(ch, sh) * (tmw * 0.013));
    const STOKES: f32 = 0.2;   // crest-sharpening warp strength (sea_cal6, 0.17.57)
    var hgt = 0.0;
    var gqx = 0.0;
    var gqz = 0.0;
    var lap = 0.0;
    for (var i: u32 = 0u; i < 3u; i = i + 1u) {
        let dx = ch * OCT_COS[i] - sh * OCT_SIN[i];
        let dy = sh * OCT_COS[i] + ch * OCT_SIN[i];
        let f = OCT_K[i] * INV_TAU;                       // cells per block (mean)
        let fa = f / OCT_S2[i];              // cells per block ALONG-wind (the
        let fc = f * OCT_S2[i];              // longer waves) and across (shorter)
        // Directional Nyquist cull: this octave's lattice cell measured against
        // the pixel's footprint SUPPORT ALONG THE OCTAVE'S BEARING (dx,dy) — the
        // e1/e2 parallelogram's extent in that direction. At grazing view the
        // pixel is long along the sightline: an octave bearing that way is truly
        // more resolvable along the rows than the old worst-axis scalar allowed,
        // while a cross-bearing octave compresses and retires first. (Diagonal
        // bearings on square pixels cull up to 41% earlier than the scalar did —
        // more honest support, a hair smoother far sea.)
        let fd = abs(dx * e1.x + dy * e1.y) + abs(dx * e2.x + dy * e2.y);
        let keep = 1.0 - smoothstep(0.25, 0.75, f * fd);
        // TRAVEL arrives in radians (x INV_TAU -> cells); the breathing sway
        // was redefined in common.wgsl as a lattice slide and is already cells.
        let ph = wave_clock[7u + i] * INV_TAU - wave_clock[14u + i]
               + OCT_SHORE[i] * shore_phase * INV_TAU;
        // Gust bite (0.17.57): rough patches bite the chop OCTAVE several times
        // harder than the swell (that is how gusts actually sort a spectrum);
        // the renormalisers keep every octave's mean on the calibrated 0.85, so
        // this moves WHERE roughness sits and never touches solved statistics.
        let geff = select(select(group, sqrt(group) * 0.9231, i == 0u),
                          group * group * 1.1644, i == 1u);
        let amp = OCT_A[i] * wave_clock[i] * keep * geff;
        if amp == 0.0 {
            continue;
        }
        var lz: f32 = 0.0;
        let n = vgrad(vec2<f32>((dx * q.x + dy * q.y) * fa + ph,
                                (dy * q.x - dx * q.y) * fc), &lz);
        // Second-order (Stokes-like) height warp h -> h + eps*h^2, chain-consistent:
        // dH = (1+2 eps h) dh; the Laplacian gains the bound harmonic 2 eps |grad h|^2.
        // Buys skewed crests (sharp tops, flat troughs) — the old field was symmetric,
        // so foam peaked exactly where height peaked, by construction — and fills part
        // of the swell-to-chop spectral gap with bound harmonics. Zero extra fetches:
        // every term reuses this tap's own value, gradients and Laplacians.
        let hh = n.x * amp;
        let stw = 1.0 + 2.0 * STOKES * hh;
        let gu = n.y * fa;
        let gv = n.z * fc;
        hgt = hgt + hh + STOKES * hh * hh;
        // Pull the lattice gradient back to world axes through the squeeze: the
        // lattice map is diag(fa,fc) after the bearing rotation; the chain rule's
        // rows are (dx*fa, dy*fa) and (dy*fc, -dx*fc), written direct, no matrix.
        gqx = gqx + stw * (dx * gu + dy * gv) * amp;
        gqz = gqz + stw * (dy * gu - dx * gv) * amp;
        // Anisotropic Laplacian: each axis's second derivative carries its OWN
        // squeeze squared — curvature of the short cross-wind waves is the bigger
        // physical term, and swell foam now comes from its cross-wind curvature.
        // (d_hat,e_hat are orthonormal, so |grad h|^2 = amp^2 (gu^2 + gv^2) with
        // no cross term — the bound harmonic of the warp above.)
        lap = lap + stw * (n.w * fa * fa + lz * fc * fc) * amp
                  + 2.0 * STOKES * (gu * gu + gv * gv) * amp * amp;
    }
    // -grad h tilts the normal (the convention every earlier sea shipped); the
    // response factors 0.92074 / 0.1529919 are the sea_cal6 curvature and height
    // calibrations for the ANISOTROPIC THREE-octave storm field with the Stokes warp (crest/foam
    // solved jointly to 0.906/0.936 — their mean stands, the two share one
    // field; coverage now runs HOTTER than the 0.17.35 sea by design:
    // P(crest) 0.021, P(foam) 0.11, slope RMS 0.032 = 2.35x).
    return vec4<f32>(-gqx, -gqz, -lap * 0.92074, hgt * 0.1529919);
}

// SPBR heights are geometry near the camera; the engine replaces the
// flat face with this grid inside the reach, pins face edges at the
// texture's mean height itself, and needs a REAL depth - at zero the
// grid's own coplanar cells z-fight. Runs in a vertex context: input
// and the menu only.
fn displacement(input: DisplacementInput) -> f32 {
    return (1.0 - input.height) * pbr_relief;
}

// [frame] fog = "pack" (0.17.36): the engine stopped fogging what our stages
// draw and handed us vanilla_fog() to do it ourselves. Above the surface this
// mixes vanilla's law EXACTLY as the engine did (its gamma-2.2 recipe from the
// shader reference, per-fragment — the reference blesses the rounding). Under
// the surface the law is ours. The engine's water fog ends at 96 blocks times a
// thirty-second eyes-adjusting ramp that starts at a quarter of that — a fresh
// dive sees 24 blocks and a patient one 96, into one flat navy: the opaque blue
// wall. Our haze ends where the murk slider already tells us this water's own
// absorption has lost the scene (the SAME slider the surface's Beer path rides,
// so the view through the surface and the view under it agree), and its color
// breathes: sunlit teal just under the ceiling, the biome's deep blue down the
// shaft. Known seam: entities, particles and items are engine-drawn and keep
// the engine's 96-block water fog — underwater creatures fade before the
// terrain behind them does; unifying them means an entity stage we don't have.
// The engine hands our material stage ZERO skylight for under-water surfaces
// (measured by probe: the stored chunk light is 5-9, input.light.y arrives as
// ~0.007 — 0.17.44). Every sun term the pack hangs on that channel — caustics,
// sparkle, the mirror fetch gate, the water body, terrain ambient — switched
// itself off the moment the camera dove, and only the blue fog was left painting.
// This is the light the SURFACE is getting: sun elevation by day, vanilla's
// moon floor of 4/15 at night, attenuated with depth from the water plane the
// mirror already knows. Above the surface it tracks the engine's own value, so
// every consumer that takes max(real, proxy) or (proxy - real) is self-gating:
// zero change in air, real light restored under it.
fn uw_sky(position: vec3<f32>) -> f32 {
    // Gates (critic round, 0.17.52): the proxy exists ONLY because the engine
    // zeroes sky light for surfaces under water — so it may only speak when the
    // camera is actually submerged, in the overworld, and standing under a sky
    // its own column can see. Without these it manufactured 0.24-0.80 of phantom
    // daylight for sealed cave pools, Nether water and shaded terrain in air,
    // voiding the sky-open law and every zero-skip that reads max() downstream.
    if frame.dimension != 0 || frame.in_water <= 0.0 {
        return 0.0;
    }
    // Sky access itself is UNMEASURABLE from a submerged frame: the engine
    // zeroes the whole sky channel for the camera too (eye_light and
    // eye_light_smooth both read 0.00 in an open pond at noon — probe 0.17.52h),
    // so the critic's suggested eye_light gate would blackout every dive. The
    // so the gates cannot distinguish a sealed cave pool from an open sea
    // floor, and the depth floor below is where that ambiguity is paid: kept
    // low (0.10) so sealed pools stay near dark and torches carry them, as in
    // vanilla. The true fix is the engine exposing sky access (sea_level, or
    // water_plane live under the camera) to packs — the parked engine ask.
    let day = clamp(frame.sun_direction.y * 2.5, 0.0, 1.0);
    // Water is not a window: the surface sheds part of what hits it. The
    // physical interface loss is only ~0.94 (F0 0.02, small sky-dome tilt);
    // 0.80 is the owner-calibrated blend of that with turbidity and whitecap
    // scatter — a taste constant, stated as one (critic round note; the old
    // comment said 0.55 and the code said 0.80).
    let surface_light = (0.27 + 0.73 * day) * 0.80;
    // The engine refuses to feed water_plane while the camera is under
    // (game.rs: `water_plane: if title || underwater ... None` — the mirror
    // itself is switched off down there; handing it to packs is a parked
    // engine ask). Until then the surface is estimated from vanilla's sea
    // level — right for every natural lake and ocean — and the 0.30 floor
    // keeps invented depth from ever blacking out a cave pool the sky never
    // reached anyway.
    // Depth from the sea-level estimate, on a long knee to a LOW floor: below
    // ~28 blocks the sky has told us all it knows, and what survives here is a
    // dim read, not a lit scene. The same floor is the sealed-cave-pool leak
    // (a cave at y20 gets ~0.06 of phantom sky at noon — dark in practice,
    // zero is unmeasurable until the engine exposes sky access underwater);
    // raising readability here raises that leak on the same dial. (The earlier
    // 0.30 floor leaked 4x this; a hard height window was tried at 0.17.53 and
    // blacked out legitimate deep-ocean floors — reverted the same hour.)
    let depth = max(63.0 - (position.y + frame.camera_position.y), 0.0);
    return surface_light * mix(1.0, 0.10, clamp(depth / 28.0, 0.0, 1.0));
}

fn fogged(color: vec3<f32>, position: vec3<f32>) -> vec3<f32> {
    var f = vanilla_fog(position);
    var tint = frame.fog_color;
    if frame.in_water > 0.0 {
        // Original blue restored (0.17.51, owner: vanilla's look is the look
        // he wants): murk 1.0 -> 110 blocks to look through, close to vanilla's
        // 96 with a little of the visibility win kept. Slider extremes 550
        // (gin) to 44 (pea soup).
        let end_d = clamp(110.0 / water_murk, 40.0, 550.0);
        // NEVER fully blue (owner law, 0.17.37) — and readable (0.17.38): the
        // haze approaches a CEILING, never a wall, and the ceiling is cut to
        // about three quarters haze at default murk: the world keeps 25% of
        // itself at range in gin water, 18% at default murk, 5% in pea soup.
        // The approach is exponential, so no distance flips anything to flat
        // color. (Real deep water occludes completely; this view outruns that
        // on the owner's standing order.)
        let cap = mix(0.75, 0.95, clamp((water_murk - 0.2) / 2.3, 0.0, 1.0));
        let f_uw = cap * (1.0 - exp(-1.9 * length(position) / end_d));
        // The frame eases in_water over a quarter-second: crossing the surface
        // blends the two laws instead of snapping between them. (Blindness while
        // submerged loses its closing-in wall — the water law owns the curve now.)
        f = mix(f, f_uw, frame.in_water);
        // The haze TARGET: the biome's own water-fog blue, exactly as vanilla
        // paints it (0.17.51 owner order - "turn back on the blue, that's how
        // vanilla looked"). The teal redesign is off; the sunlit-ceiling lift
        // goes with it. What stays different from vanilla: the world UNDER the
        // blue is lit (uw_sky), and the ceiling law keeps a ghost of shape in
        // the far distance instead of a fully opaque wall.
    }
    return pow(mix(pow(color, vec3<f32>(1.0 / 2.2)), pow(tint, vec3<f32>(1.0 / 2.2)),
                   vec3<f32>(f)), vec3<f32>(2.2));
}

fn material(input: MaterialInput) -> Surface {
    // Fully transparent texels - leaf gaps, the empty corners of cross quads - are invisible
    // in every blend mode and alpha-tested away anyway. Returning before anything else spares
    // the whole pipeline (maps, light, water) on the largest category of shaded-and-discarded
    // pixels the canopy-heavy frames pay for. Bit-identical output; less work.
    if input.albedo.a == 0.0 {
        return Surface(vec4<f32>(0.0));
    }
    let n_geo = normalize(input.normal);
    let view = normalize(-input.position);
    let light_dir = frame.light_direction;
    var alpha = input.albedo.a;

    // Water first, and the terrain prologue below stays below it: the water branch shares
    // only n_geo, view, light_dir and the alpha slot with the terrain path, so keeping them
    // apart means a water pixel never pays the coloured-light grid sample, the LabPBR fetches,
    // the terrain glint or the ore glow — and new terrain-only work must keep landing AFTER
    // this branch or it silently joins the water bill.
    if input.translucent && input.fluid == 1u {
        let dist = length(input.position);
        // input.position is camera-relative: anchor the field to the world, or the whole
        // pattern travels with the camera as the player moves
        let world = input.position + frame.camera_position;

        // depth first, because the waves need it: GPU Gems attenuates wave amplitude in the
        // shallows so waves lap up onto a shore instead of clipping through the bank
        let odims = vec2<i32>(textureDimensions(opaque_depth));
        let floor_depth = textureLoad(opaque_depth, clamp(vec2<i32>(input.screen * frame.resolution), vec2<i32>(0), odims - vec2<i32>(1)), 0);
        var path = 24.0;                              // no floor in reach: treat it as deep
        // (was 4.0 — the comment said deep, the number meant a 4-block puddle:
        // open ocean to the horizon rendered with shallow-water chop, bend and
        // Beer depth. 24.0 is the same value a found floor clamps to.)
        var floor_pos = input.position;
        var has_floor = false;
        if floor_depth != 0.0 {
            floor_pos = world_at(input.screen, floor_depth);
            path = clamp(length(floor_pos - input.position), 0.0, 24.0);
            has_floor = true;
        }
        let shallow = smoothstep(0.0, 1.2, path);
        // The sea's shore coupling: the longest octaves' patterns slide along the depth
        // contours, so crests wrap the lakebed and crowd as the bottom rises — what real
        // swell does in its last stretch before the beach. It FADES OUT by 70 blocks:
        // out there the depth buffer is LOD-quantized geometry, and a depth-keyed pattern
        // slide steps at every chunk/LOD edge — a fixed-distance seam across the far sea.
        let shore_phase = min(path, 24.0) * 0.55 * (1.0 - smoothstep(40.0, 70.0, dist));

        let detail = 1.0 / (1.0 + dist * 0.035);
        // One warp and one heading for everything: the swell field AND the ripple
        // textures ride the same wander and the same wind.
        var q = world.xz;
        var ch = 1.0;
        var sh = 0.0;
        // One heading for everything: the warp's gust steer, the octave field's
        // bearings and the ripple rotation all read the same live wind, one vnoise
        // (0.17.57: hoisted above the warp, which now sails downwind too). The
        // bearing is consumed by the warp drift, the capillary rotation and the
        // swell's directional shaping; with bend, waves and detail all at zero,
        // nothing reads it.
        if wave_bend > 0.0 || water_waves > 0.0 {
            let heading = wind_heading(world.xz, wave_clock[29u]);
            ch = cos(heading);
            sh = sin(heading);
            if wave_bend > 0.0 {
                // A zero slider means zero: the branch deletes the warp's two noise looks;
                // a multiply by 0 would leave them running.
                q = q + wave_warp(world.xz, wave_clock[29u], wave_bend, vec2<f32>(ch, sh));
            }
        }
        // The pixel's edge vectors at the warped sample position: the octave
        // field's directional Nyquist, and (worst-axis scalar) the sparkle grain's
        // yardstick below. The warped q's own derivatives are the right ones —
        // where the warp compresses the lattice, the cull tightens, for free.
        let qe1 = dpdx(q);
        let qe2 = dpdy(q);
        let fq = max(length(qe1), length(qe2));
        var field = vec4<f32>(0.0);
        // Chop depth weighting and the detail amplitude. (0.17.57: the bearing
        // moved up with the warp — one heading for everything now.)
        let chop = mix(1.0, 0.30, smoothstep(1.5, 6.5, path));
        let df_raw = detail * detail * detail * 1.15 * chop * min(water_waves, 1.0);
        if water_waves > 0.0 {
            field = wave_field(q, shore_phase, ch, sh, qe1, qe2);
        }
        let slope = field.xy * water_waves * shallow;
        let curv = field.z * water_waves * shallow;
        let crest_h = clamp(field.w * 3.0 * sqrt(water_waves) * shallow, 0.0, 1.0);

        // Capillary detail: two tileable ripple normal maps, rotated to the wind and
        // scrolling apart from each other, patch-mixed so neither tiles alone. They buy
        // the fine end of the spectrum — the frequencies the swell trains do not
        // carry — for two filtered fetches. The engine uploads pack PNGs with no mip
        // chain, so the layer rides detail^3 toward zero by mid distance: where raw
        // sampling would shimmer, distance was already hiding the structure. Ripples
        // bend the normal and the reflection, not the foam: foam marks breaking crests,
        // and a crest is a swell event. (Layer B rides back in layer A's rotation frame
        // - a fixed 0.9 rad skew on isotropic chop, which is nothing.)
        // detail^3 for distance; and a shore weighting — wind chop is born against the
        // shallows and dies in the deep center, so `path` (the depth under the surface)
        // decides the energy: full in the first blocks, a third of it in open deep water.
        // (chop and df_raw now live above, where the bearing gate reads them; df_raw
        // additionally rides min(water_waves, 1.0) since 0.17.22: the slider governs
        // the whole moving surface, capillaries included — 0 is now a flat sea.)
        // The amplitude gate: below ~0.55% tilt the layer is sub-pixel by construction, so
        // ramp it to zero across this band and take the two un-mipped fetches, the patch-mix
        // noise and both rotations out with it. dfade -> 0 is the layer's own continuation at
        // this bound (never a neutral default), so nothing can re-appear as a ring; near and
        // mid water are untouched, bit for bit.
        let dfade = df_raw * smoothstep(0.0030, 0.0055, df_raw);
        var slope_n = slope;
        if dfade > 0.0 {
            // Bearing offsets from the live heading by angle addition: the two layer skews
            // are constants, so the four extra sin/cos are pure waste. Exact f32 angle
            // constants below (module scope).
            // Two-scale composition (the classic spectral split, zero extra fetches):
            // the capillary layers are LOOKED UP displaced by the swell slope they ride,
            // so chop crowds onto swell faces instead of floating on a flat plane.
            let q_r = q + slope * 6.0;
            let ca = ch * COS35 - sh * SIN35;
            let sa = sh * COS35 + ch * SIN35;
            let ua = (q_r.x * ca + q_r.y * sa) * 0.0781 + wave_clock[21u] + wave_clock[25u];   // /12.8 blocks
            let va = (q_r.y * ca - q_r.x * sa) * 0.0781 + wave_clock[22u] + wave_clock[26u];
            let na = textureSampleLevel(ripple_a, ripple_a_sampler, vec2<f32>(ua, va), 0.0).xyz * 2.0 - 1.0;
            let cb = ch * COS55 + sh * SIN55;
            let sb = sh * COS55 - ch * SIN55;
            let ub = (q_r.x * cb + q_r.y * sb) * 0.1220 + wave_clock[23u] + wave_clock[27u];   // /8.2 blocks
            let vb = (q_r.y * cb - q_r.x * sb) * 0.1220 + wave_clock[24u] + wave_clock[28u];
            let nb = textureSampleLevel(ripple_b, ripple_b_sampler, vec2<f32>(ub, vb), 0.0).xyz * 2.0 - 1.0;
            let msrc = vnoise(q * 0.05 + vec2<f32>(wave_clock[29u] * 0.03, -wave_clock[29u] * 0.02));
            let nd = mix(na.xy, nb.xy, msrc);
            // Two-scale AM (0.17.57): capillary ENERGY rides the swell faces too —
            // the q_r crowd trick moves where they sit, this moves how hard they bite.
            slope_n = slope + vec2<f32>(ca * nd.x - sa * nd.y, sa * nd.x + ca * nd.y)
                      * (dfade * (1.0 + field.w * 1.5));
        }
        // The boil is vanilla's own, asked of the engine rather than rebuilt.
        // block_texture(input.uv) returns the water block's current animation frame at
        // its own sprite coords: the engine cycles frames at tick rate (vanilla's
        // speed, vanilla's sync) and the fluid mesher has already rotated the face UVs
        // by the flow vector (the fluid sim's direction). Direction, speed and frame
        // sync are the sim's, never ours to imitate. Tint-free per the API; the strip
        // averages mid-gray, normalized here so the pattern lends texture without
        // shifting brightness.
        let og_w = vanilla_flow * (1.0 - smoothstep(10.0, 30.0, dist));
        var og_pat = 1.0;
        var slope_o = vec2<f32>(0.0);
        if (og_w > 0.003) {
            og_pat = luma(block_texture(input.uv).rgb) * 1.515;      // /0.66 strip mean
            slope_o = clamp(vec2<f32>(dpdx(og_pat), dpdy(og_pat)),
                            vec2<f32>(-0.06), vec2<f32>(0.06)) * (og_w * 2.5);
        }
        let slope_f = slope_n + slope_o;

        // flowing water carries a per-block geometric slope, which steps at every block edge.
        // Flatten most of it on upward faces and let the continuous field carry the tilt;
        // side faces keep their own normal and get no waves.
        let upness = clamp(n_geo.y, 0.0, 1.0);
        let base_n = normalize(mix(n_geo, vec3<f32>(0.0, 1.0, 0.0), 0.7 * upness));
        let nw = normalize(base_n + vec3<f32>(slope_f.x, 0.0, slope_f.y) * upness);
        // The water asks the sun. The pack draws a shadow map every frame and the
        // material stage is bound to it, yet water was the one surface that never
        // asked whether the light could see it: glitter, foam and crest
        // transmission ignored every caster. Column skylight (input.light.y) is a
        // soft block-propagation proxy that knows nothing of this frame's cliffs
        // and canopy at raking sun. One comparison fetch (four when the softness
        // option is on) rides glitter, sparkle and crest transmission — the
        // sun-directed terms — and the foam's white. NOT the mirror (reflected
        // sky visibility is not sun visibility) and not the body
        // (ambient-dominated; the lightmap's business).
        // The verdict SPLITS the way the light does (Karis, SIGGRAPH'13): the
        // specular floor is 0.12 because a cliff's penumbra at water is nearly
        // razor — glitter inside a hard cast is nearly gone — while the foam, a
        // diffuse white, falls to 0.45, kin of the terrain's 0.42 in the shade
        // pass, and takes the verdict DIRECTLY like terrain does: no coupling
        // weight to hide behind. Foam and the crest carry no N·L of their own;
        // the floors answer for them, and the specular lobes carry theirs, so
        // no cos term here. The floors are daylight-bounce numbers; moonlit
        // water shares them for now.
        // The SURFACE law is the composite pass's: uv clamped off the border
        // texels — the taps clamped too, or edge verdicts sneak back in — and
        // past the map's square the unknown fades toward TRUE shadow (never sun
        // through mountains). That law saturates dark by 1.35xD, so beyond the
        // fetch ring the lit factor STARTS at the saturated verdict and only
        // the fetch refines it: an early-return there once reset it to sunlit
        // and drew a sun ring on the water at 1.35xD. The sunrise ramp,
        // clamp(l.y*20), is the shade pass's: a hard horizon gate was caught
        // relighting faces in one frame there, and foam carries no skylight
        // mask to hide a pop here.
        // The bias: offsets ON the vertical, never on nw — a rippling normal
        // under the offset only jitters the shadow line. Water is drawn into
        // the map's translucent COPY (the shadow module's header), never into
        // the map itself, so it cannot self-shadow: sunward leak behind casters
        // is bias's only failure mode here. The along-light term is seam-sized
        // (0.25+0.75*tan a) for exactly that reason. The up term still rides
        // the shade pass's coefficients (0.5+1.5*sin a): an offset
        // perpendicular to the light shears the shadow band by dy/tan(elev),
        // and on flat water — where the terrain's receiver normal is also
        // vertical — equal coefficients weld the glitter's dark edge to the
        // rock casting it. Falls' tilted faces shear slightly differently;
        // seam-sized consequence, with no acne possible to trade against. The
        // softness radius copies shade's law capped at four texels: shade
        // fades its reads out by the square's edge and never exercises the
        // growth; water fetches to 1.35xD, where uncapped it reaches ~22.
        var sun_spec = 1.0;
        var sun_diff = 1.0;
        if shadows && frame.has_shadow == 1u && light_dir.y > 0.0 {
            let ramp = clamp(light_dir.y * 20.0, 0.0, 1.0);
            let ground = max(abs(input.position.x), abs(input.position.z));
            let over_edge = ground / max(frame.shadow_distance, 1.0);
            if ramp > 0.001 {
                var lit = 0.0;    // the saturated past-edge verdict, refined below
                if over_edge < 1.35 {
                    let sin_a = sqrt(max(1.0 - light_dir.y * light_dir.y, 0.0));
                    let tan_a = min(sin_a / max(light_dir.y, 1e-3), 2.0);
                    let texel = max(frame.shadow_center_texel, 0.01);
                    let sp = shadow_position(input.position
                            + vec3<f32>(0.0, 1.0, 0.0) * (texel * (0.5 + 1.5 * sin_a))
                            + light_dir * (texel * (0.25 + 0.75 * tan_a)));
                    let lo = vec2<f32>(0.002, 0.002);
                    let hi = vec2<f32>(0.998, 0.998);
                    let uv = clamp(sp.xy, lo, hi);
                    lit = textureSampleCompareLevel(shadow_map, shadow_sampler,
                                                    uv, sp.z);
                    if shadow_softness > 0.0 {
                        let r = min((1.0 + dist * 0.02)
                                  * shadow_softness, 4.0)
                              / max(frame.shadow_resolution, 1.0);
                        lit += textureSampleCompareLevel(shadow_map, shadow_sampler,
                                                         clamp(uv + vec2<f32>(r, r * 0.5), lo, hi), sp.z);
                        lit += textureSampleCompareLevel(shadow_map, shadow_sampler,
                                                         clamp(uv + vec2<f32>(-r, r * 0.5), lo, hi), sp.z);
                        lit += textureSampleCompareLevel(shadow_map, shadow_sampler,
                                                         clamp(uv + vec2<f32>(0.0, -r), lo, hi), sp.z);
                        lit *= 0.25;
                    }
                }
                let verdict = mix(lit, 0.0, smoothstep(1.0, 1.35, over_edge));
                sun_spec = mix(1.0, mix(0.12, 1.0, verdict), ramp);
                sun_diff = mix(1.0, mix(0.45, 1.0, verdict), ramp);
            }
        }
        let cos_t = max(dot(nw, view), 0.0);
        let fres = fresnel_schlick(cos_t, 0.02);      // water's own F0, no boost
        // The mirror is planar: it is only honest where the water's surface is the plane it
        // mirrors about. Vertical faces (falls, waterfall sheets) and film-thin edges sample
        // a wrong slice of the mirrored world, so reflection is kept to upward faces with a
        // real path under them; everything else reads as the water's own body.
        let fres_m = fres * upness * smoothstep(0.12, 0.55, path);

        // refraction bends by the slope, scaled by the path so shallow water barely warps.
        // slope_f, not the swell alone: the near field of water is seen THROUGH the
        // surface (Fresnel says looking down = refraction), and the ripple dance lives
        // there — bend by the swell only and close water reads dead.
        let bend = slope_f * clamp(path, 0.0, 4.0) * refraction * 0.02;
        let ruv = clamp(input.screen + bend, vec2<f32>(0.002), vec2<f32>(0.998));
        let behind = textureLoad(opaque_color, vec2<i32>(ruv * frame.resolution), 0).rgb;
        // Beer-Lambert: red is absorbed first, so deep water goes blue-green on its own
        // (0.17.57) the column under a crest is genuinely shallower than the one
        // under its trough: path corrected by field.w brightens crest faces through
        // the same law that already owns crest-vs-trough colour.
        let absorb = exp(-vec3<f32>(0.42, 0.16, 0.10) * max(path - field.w * 1.8, 0.0) * water_murk);
        // vanilla interpolates light from block corners, which quilts a flat water surface.
        // Halve the chroma deviation, compress the corner-to-corner steps, and add a continuous
        // shade from the wave normal so the surface reads as one body rather than lit blocks.
        let lm = input.lightmap;
        let g = luma(lm);
        let lm_w = pow(max(mix(vec3<f32>(g), lm, 0.5), vec3<f32>(0.0)), vec3<f32>(0.9))
            + vec3<f32>(0.18, 0.32, 0.37) * max(uw_sky(input.position) - input.light.y, 0.0);
        // The water's own sun system (caustics, glint, sparkle, the mirror
        // weight and fetch gate) rides the surface light, not the engine's
        // zeroed channel, so it survives the dive.
        let lit_sky = max(input.light.y, uw_sky(input.position));
        let ndl = clamp(dot(nw, light_dir) * 0.5 + 0.5, 0.0, 1.0);
        // Shallow bottom caustics: dual-offset ridged fetch of ripple_a/b projected onto
        // the lakebed along the sun ray, gated by depth, sun elevation, skylight, and
        // sun_spec. Applied before Beer-Lambert absorption so deep caustics shift blue-green.
        var behind_lit = behind;
        let sun_el = clamp(frame.sun_direction.y * 5.0, 0.0, 1.0);
        if has_floor && path < 10.0 && sun_el > 0.0 && lit_sky > 0.0 && water_waves > 0.0 {
            let fw = floor_pos + frame.camera_position;
            let proj = fw.xz - frame.sun_direction.xz * (path / max(frame.sun_direction.y, 0.25)) * 0.25;
            let c1 = textureSampleLevel(ripple_a, ripple_a_sampler,
                                        proj * 0.14 + vec2<f32>(wave_clock[25u], wave_clock[26u]), 0.0).xy * 2.0 - 1.0;
            let c2 = textureSampleLevel(ripple_b, ripple_b_sampler,
                                        proj * 0.19 - vec2<f32>(wave_clock[27u], wave_clock[28u]), 0.0).xy * 2.0 - 1.0;
            let ridge1 = 1.0 - abs(c1.x + c1.y) * 0.7;
            let ridge2 = 1.0 - abs(c2.x - c2.y) * 0.7;
            let r12 = clamp(ridge1 * ridge2, 0.0, 1.0);
            let r2 = r12 * r12;
            let caust = r2 * r2;
            let cfade = smoothstep(0.05, 0.6, path) * (1.0 - smoothstep(4.5, 10.0, path));
            behind_lit *= 1.0 + caust * cfade * sun_el * lit_sky * sun_spec * min(water_waves, 1.2) * 0.85;
        }
        let body = (behind_lit * absorb + vec3<f32>(0.02, 0.09, 0.12) * lm_w * (1.0 - absorb))
                 * (0.92 + 0.08 * ndl);

        // Foam from analytic wave curvature (Dupuy & Poulin, I3D 2012) and shore swash,
        // broken up with a thresholded tap of ripple_a for animated lace edges.
        let shore = 1.0 - exp(-path * 3.0);
        // sea_cal6 thresholds for the skewed storm field (crest 2.1%, foam 11% of
        // pixels past the knee at water_waves=1). The knee tracks the slider's
        // SQUARE ROOT, not its face: the old form made crest fraction ~linear in
        // the slider and df^3 pushed foam coverage x7 at 2.0 (critic round) — a
        // decorative "wave height" dial silently rewriting foam STATISTICS. Now
        // raising it grows whitecaps sublinearly, like real wind-sea.
        let crest = clamp(curv * 4.5 - 0.27990 * sqrt(water_waves) * (1.0 - 0.25 * frame.rain), 0.0, 1.0);
        var foam = 0.0;
        // Open deep water with no crest can show no foam at all: the shore term
        // needs path under ~1.2 and both crest terms need crest above zero
        // (a few percent of pixels per the calibration), so the two lattice
        // noises and the ripple tap below are dead cost everywhere else. crest
        // and path are quad-coherent on the smooth field; the branch is near-uniform.
        if water_foam > 0.0 && (crest > 0.0 || path < 1.2) {
            // (0.17.57) monotonic clock: a sine in frame.time re-rolls its phase at
            // the hourly wrap, and this one carries GEOMETRY (where the swash band sits).
            let run = sin(wave_clock[29u] * 0.75 + vnoise(world.xz * 0.05 + vec2<f32>(7.31, 2.17)) * 6.2831);
            let swash = 0.5 + 0.5 * run;
            let foam_edge = 0.30 + 0.16 * run;
            let foam_tex = textureSampleLevel(ripple_a, ripple_a_sampler,
                                              q * 0.18 + vec2<f32>(wave_clock[25u] * 0.5, -wave_clock[26u] * 0.5), 0.0).r;
            let lace = smoothstep(0.32, 0.68, foam_tex);
            let mask = smoothstep(0.35, 0.78, vnoise(world.xz * 0.09 + vec2<f32>(wave_clock[29u] * 0.03, -wave_clock[29u] * 0.02))) * (0.45 + 0.55 * lace);
            foam = clamp((1.0 - smoothstep(foam_edge - 0.10, foam_edge + 0.34, path))
                             * (0.55 + 0.45 * swash) * (0.55 + 0.45 * lace)
                         + crest * mask * 1.2 * (0.6 + 0.8 * crest_h)
                         + crest * (1.0 - smoothstep(0.0, 3.5, path)) * 0.8 * swash,
                         0.0, 1.0)
                 * water_foam;
        }
        let foamy = mix(body, vec3<f32>(0.9, 0.95, 1.0) * lm_w * sun_diff,
                        foam * 0.65);

        // reflection: the engine's planar mirror, perturbed by the slope and scaled with
        // distance, because far water mirrors far things and the same tilt moves them more
        let r = reflect(-view, nw);
        // the mirror is planar: it flips the world about one water plane, and it is only
        // truthful for surfaces standing on that plane. Sloped, flowing, or stepped water
        // samples it with parallax error that slides toward the mirror's horizon, which is
        // where "I can see far LOD tiles and the horizon through the water" comes from.
        // Trust it fully within two blocks of the plane, not at all eight out.
        let on_plane = 1.0 - smoothstep(2.0, 8.0, abs(frame.water_plane - world.y));
        var mirror = sky_gradient(r);
        // Water composes its own color from the mix below; the terrain prologue's color
        // never reaches this branch, and this branch never reads it.
        var color = vec3<f32>(0.0);
        // FRESNEL-GATED FETCH (skip-boundary law): the mirror reaches the final mix
        // only as mix weight fres_m * input.light.y, so where that weight sits under
        // 1/2000 every mirror pixel the gate skips could move the result by less than
        // that — bounded, continuous across the boundary, no ring (below the gate the
        // fallback sky_gradient IS the mix's zero-weight continuation). Looking
        // straight down, vertical faces, and film-thin water stop paying any mirror
        // fetch at all — the Fresnel law had already zeroed their answer.
        if reflections && frame.has_reflection == 1u && fres_m * lit_sky > 0.0005 {
            let muv = clamp(input.screen + slope_n * (0.030 + dist * 0.0006) * reflection_distort,
                            vec2<f32>(0.002), vec2<f32>(0.998));
            // One bilinear fetch — the SHARP choice. The 0.17.32 paired taps added
            // a half-texel blur on top of a low-res source, and blur over low
            // resolution is just mush: reflection detail is draw resolution, and the
            // bicubic-via-bilinear reconstruction trick is B-spline-only (Catmull-
            // Rom's negative lobes push its fetch points off the texel pairs they
            // must straddle). Detail comes from the scale knob; filtering stays plain.
            let m0 = textureSampleLevel(reflection, reflection_sampler, muv, 0.0).rgb;
            // LAKE GRADING (owner brief 0.17.34: "what happens to light in real life",
            // a real lake's reflection). Four zero-fetch stages on the raw copy, in
            // the order the light suffers them. The engine hands us a PERFECT mirror
            // of a lit world; every realism cue of lake-reflection is a deviation
            // from perfection, and each of these is one:
            // (1) SKIN CAP: a real surface never sends the full scene back. Measured
            //     open-water reflectance tops near 0.75-0.85 even grazing: facets only
            //     momentarily aim at the eye, and the energy they don't send here
            //     leaves as the glint fan (the sparkle term already carries it) or
            //     enters the water. 0.80 of the world, grazing included.
            // (2) SKIN-DEPTH TINT: what returns is contaminated by what re-enters —
            //     subsurface skylight, the water's own blue-green, reds dying first.
            //     Riding it on the grazing path means it deepens with distance.
            // (3) LOBE SPREAD: a facet sloped off the mean plane mirrors a DIFFERENT
            //     point; only near-calm facets keep the sharp copy. Steep chop mixes
            //     toward the sky its lobe now sees — why real chop FLASHES SKY on its
            //     faces instead of dragging a smeared shoreline across every wave.
            // (4) DOUBLE-PATH AIR: a reflected scene's light crossed this air slab
            //     TWICE, down to the water and back to the eye, so the far shore's
            //     reflection hazes BEFORE the shore itself does; it dissolves into
            //     the horizon sky the eye already meets there.
            var m = m0 * 0.80;
            m = m * mix(vec3<f32>(1.0), vec3<f32>(0.78, 0.90, 0.93),
                        0.55 * clamp((dist - 4.0) / 56.0, 0.0, 1.0));
            // `mirror` already holds sky_gradient(r): both spreads land on it, and
            // the grazing/on-plane ease below reuses the same unmutated fallback.
            // (0.17.57) convex crest facets see MORE zenith sky than flat facets do,
            // so the spread keys on curvature sign, not tilt magnitude alone: crests
            // flash sky, troughs keep the shoreline — the crest/trough split law 3 promised.
            m = mix(m, mirror, clamp(length(slope_n) * 5.0 + max(curv, 0.0) * 2.5, 0.0, 0.55));
            m = mix(m, mirror, clamp((dist - 18.0) / 160.0, 0.0, 0.80));
            // the mirror carries vanilla's sky, not this pack's: ease toward our own near
            // the horizon so the reflected sky and the real sky do not disagree
            let grazing = 1.0 - clamp(abs(r.y) * 3.0, 0.0, 1.0);
            mirror = mix(m, mirror, max(grazing * 0.45, 1.0 - on_plane));
        }
        // THE SKY-OPEN LAW (owner, 0.17.11: "water doesnt reflect if it is
        // under ground"): the mirror - engine plane image or the pack's own
        // sky_gradient fallback - depicts OPEN SKY, and a cave pool is not
        // under open sky no matter what the ray points at. Skylight is the
        // engine's own sky-visibility measurement, the same field the
        // shines below already gate on; the mirror's weight rides it, so a
        // sealed pool goes matte and a pool one block from a skyhole keeps
        // the reflection its light actually receives.
        // (5) FOAM MIRRORS NOTHING: a whitecapped surface is diffuse — Lambert has
        // no specular peak to pay — so where foam lives the MIRROR comes down (the
        // froth keeps its own sun-lit white in foamy). Shore water stops mirroring
        // under its own fringe; that boundary is one of the loudest lake cues.
        color = mix(foamy, mirror,
                    fres_m * lit_sky * (1.0 - 0.8 * clamp(foam, 0.0, 1.0)));

        // The sun-directed water terms all carry input.light.y (crest transmission, the
        // glint, the sparkle): where skylight is exactly zero — cave pools, Nether water,
        // full roofing — this branch deletes the two shines, the sqrt and the hash that
        // were computing exact zeros. The sun verdict above stays OUT of this gate: the
        // foam's white rides sun_diff with no light.y factor of its own.
        if lit_sky > 0.0 {
            // AERIAL PAIRING (0.17.35 — the shore-edge whiteout fix): every sun-
            // directed term below crosses the same air slab as the reflected scene,
            // and the mirror already dissolves into the horizon sky on THIS ramp
            // (lake law 4). A glint or sparkle that skips the haze out-shines the
            // very haze it should vanish into: standing at the water's edge, un-
            // hazed sparkle and sheen stacked on a grazing-Fresnel mirror WAS the
            // white sheet. One factor, shared by all three sun terms, and far water
            // converges to the same sky gloss the mirror converges to.
            let aerial = 1.0 - clamp((dist - 18.0) / 160.0, 0.0, 0.9);
            // light through the thin water at a crest, the cheap subsurface term Seascape uses
            color += vec3<f32>(0.05, 0.18, 0.20) * lm_w * crest_h * 0.35 * lit_sky * (1.0 - fres) * sun_spec * aerial;

            // the sun's path across the chop. The exponent widens with distance and the gain
            // falls, so far glitter does not alias into sparkle; clamped so it can never
            // become a broad face-painting wash on the water.
            if specular > 0.0 && light_dir.y > 0.0 {
                let gd = max(dist, 2.0);
                // Fold attenuated fine-ripple slope variance into glint roughness as dfade
                // drops with distance, so distant choppy water keeps a physically broad sheen.
                // (0.17.57) the swell's OWN facet spread broadens the lobe per pixel
                // (Karis-style spatially-varying roughness) and rain roughs the whole sea.
                let sigma2 = (1.0 - clamp(dfade, 0.0, 1.0)) * 0.14 * min(water_waves, 1.5)
                           + dot(slope, slope) * 3.0 + frame.rain * 0.10;
                let s = clamp(1.0 - sqrt(gd / 450.0) - sigma2, 0.55, 0.90);
                let gain = 0.5 / (1.0 + gd * 0.012) * aerial * (1.0 - 0.45 * frame.rain);   // glint AND sparkle share it; storms dim the glitter
                let glint = shine(nw, light_dir, view, s) * lit_sky * specular * gain * sun_spec;
                color += vec3<f32>(glint) * mix(vec3<f32>(1.0), frame.sky_color * 2.0, 0.3);

                // Continuous physical microfacet glitter (Chermain et al. PG 2020): per-cell
                // phase and period so crest facets breathe smoothly instead of strobing at 15 Hz.
                let ec_w = input.screen - vec2<f32>(0.5);
                let fovea_w = 1.0 - smoothstep(0.11, 0.36, dot(ec_w, ec_w));
                if sparkle > 0.0 && fovea_w > 0.01 {
                    // Screen-stable grain (the whiteout's second layer): a FIXED
                    // 0.2-block cell means one hash roll per PIXEL past ~40 blocks,
                    // and the far sea becomes a per-pixel confetti lottery of white
                    // crest hits. Coarsening the cell with the pixel footprint keeps
                    // ~one cell per screen pixel at every distance: far glitter
                    // becomes large, slow, CHUNKY flashes — what a real glitter path
                    // a hundred blocks out actually looks like.
                    let sc = floor(world.xz / max(0.2, fq));
                    let h0 = h21(u32(i32(sc.x)) ^ 0x45D9u, u32(i32(sc.y)) * 2u + 7u);
                    let h1 = h21(h0, 0x9E37u);
                    let phase = unit(h0) * 6.2831853;
                    let rate = 1.8 + unit(h1) * 2.6;
                    let pulse = max(sin(wave_clock[29u] * rate + phase), 0.0);
                    let p2 = pulse * pulse;
                    let life = p2 * p2 * p2;
                    let sparse = smoothstep(0.82, 1.0, unit(h21(h1, 0x3C6Eu)));
                    let oncrest = clamp(curv * 4.0 - 0.13515 * sqrt(water_waves), 0.0, 1.0);
                    let facet = life * sparse * fovea_w;
                    if facet > 0.002 && oncrest > 0.0 {
                        let hit = shine(nw, light_dir, view, 0.96);
                        color += vec3<f32>(1.0, 0.96, 0.88) * facet * oncrest * hit
                               * lit_sky * specular * gain * 2.2 * sparkle * sun_spec;
                    }
                }
            }
        }
        // soft intersection: the water fades out where it meets the shore, no hard line
        alpha = clamp(input.albedo.a * shore + fres_m * 0.25 + foam * 0.15, 0.0, 0.96);
        // The boil's weight divides out the surface alpha, because the engine blends
        // this Surface color against the background AT that alpha: any modulation put
        // into color arrives on screen scaled down by it. Thin sheets on steps run at
        // ~0.35 alpha, so an uncorrected 30% cap would land as a 10% tint. og_eff
        // cancels the tax — the pattern shades the sheet fully, and the sheet's own
        // transparency still limits how much reaches the eye, which is honest.
        let og_eff = min(og_w / max(alpha, 0.25), 0.85);
        color *= mix(vec3<f32>(1.0), vec3<f32>(og_pat), og_eff);
        // water is not solid terrain: leave the post stage's surface buffer alone
        return Surface(vec4<f32>(fogged(max(color, vec3<f32>(0.0)), input.position), alpha));
    }


    let pbr = block_pbr_maps();
    var n = n_geo;
    var smoothness = 0.0;
    var f0 = vec3<f32>(0.0);
    var metal_damp = vec3<f32>(1.0);
    var emission_map = 0.0;
    var sss = 0.0;
    var porosity = 0.0;
    var pbr_ao = 1.0;
    var pom_shadow = 1.0;
    var h_hit = 1.0;
    var albedo_rgb = input.albedo.rgb;
    let cov = smoothstep(0.5, 0.9, input.albedo.a);
    if pbr {
        // Hybrid Steep Parallax Occlusion Mapping (POM) + [displacement] handoff:
        // scales depth by (1 - input.displaced) so 3D geometry owns close-up depth when
        // enabled and POM seamlessly extends relief to 28 blocks (or runs 0..28 blocks
        // when surface_geometry is off). Skips cutout foliage, water, and flat top-height
        // texels (nm0.a >= 0.996), keeping flat terrain near-free.
        var uv_p = input.uv;
        let lod = block_texture_lod();
        let t_vec = normalize(input.tangent.xyz);
        let b_vec = cross(n_geo, t_vec) * input.tangent.w;
        var nmap = block_normal_map_level(uv_p, lod);
        let dist_t = length(input.position);
        let relief_fade = 1.0 - smoothstep(20.0, 30.0, dist_t);
        let solid_relief = !input.translucent && input.fluid == 0u && cov > 0.9
                           && input.material != 1u && input.material != 2u && input.material != 3u;
        let pom_strength = clamp(pbr_relief * 0.85, 0.0, 0.12);
        let pom_depth = pom_strength * (1.0 - input.displaced) * relief_fade;
        h_hit = nmap.a;
        if solid_relief && pom_depth > 0.002 && nmap.a < 0.996 {
            let ndv_p = max(dot(n_geo, view), 0.18);
            // Ray enters surface along -view; project onto (T, B) in sprite UV space.
            let max_duv = vec2<f32>(-dot(view, t_vec), -dot(view, b_vec)) * (pom_depth / ndv_p);
            // Adaptive layer count: 7..14 close up (by view angle), tapering smoothly
            // toward 4 layers at 20..30 blocks and in the outer peripheral screen corners.
            let ec_p = input.screen - vec2<f32>(0.5);
            let fovea_p = 1.0 - smoothstep(0.11, 0.38, dot(ec_p, ec_p));
            let max_steps = mix(14.0, 7.0, clamp(ndv_p, 0.0, 1.0));
            let n_steps = i32(mix(4.0, max_steps, relief_fade * (0.35 + 0.65 * fovea_p)));
            let step_h = 1.0 / f32(n_steps);
            let step_uv = max_duv * step_h;
            var cur_h = 1.0;
            var cur_uv = uv_p;
            var prev_uv = uv_p;
            var prev_h = 1.0;
            var prev_map_h = nmap.a;
            var cur_map_h = nmap.a;
            for (var s = 0; s < n_steps; s = s + 1) {
                if cur_h <= cur_map_h {
                    break;
                }
                prev_uv = cur_uv;
                prev_h = cur_h;
                prev_map_h = cur_map_h;
                cur_uv = cur_uv + step_uv;
                cur_h = cur_h - step_h;
                cur_map_h = block_normal_map_level(fract(cur_uv), lod).a;
            }
            // Analytic linear intersection (Tatarchuk POM): replaces 3 binary-search
            // texture fetches with 4 ALU ops and smooth sub-texel slopes.
            let after_d = cur_map_h - cur_h;
            let before_d = prev_h - prev_map_h;
            let weight = clamp(after_d / max(after_d + before_d, 1e-4), 0.0, 1.0);
            uv_p = fract(mix(cur_uv, prev_uv, weight));
            let shifted = block_texture_level(uv_p, lod);
            // Reject shifts that land on transparent margins of non-foliage cutout
            // blocks (bars, chains, trapdoors) so junk RGB behind cutouts never bleeds.
            if shifted.a > 0.5 {
                albedo_rgb = shifted.rgb;
                nmap = block_normal_map_level(uv_p, lod);
                h_hit = nmap.a;
            } else {
                uv_p = input.uv;
            }
        }

        // Tangent-space height self-shadowing: 3 exponentially spaced taps toward the
        // sun against the height field (near-seam, mid-ledge, neighboring brick).
        let ss_depth = pom_strength * relief_fade;
        let ndl_geo_ss = dot(n_geo, light_dir);
        if solid_relief && ss_depth > 0.002 && h_hit < 0.992
            && input.light.y > 0.02 && light_dir.y > 0.04 && ndl_geo_ss > 0.05 {
            let l_duv = vec2<f32>(dot(light_dir, t_vec), dot(light_dir, b_vec))
                      * (ss_depth / max(ndl_geo_ss, 0.22));
            let rise = 1.0 - h_hit;
            let sh1 = block_normal_map_level(fract(uv_p + l_duv * (rise * 0.18)), lod).a;
            let sh2 = block_normal_map_level(fract(uv_p + l_duv * (rise * 0.48)), lod).a;
            let sh3 = block_normal_map_level(fract(uv_p + l_duv * (rise * 0.88)), lod).a;
            var occ = max(0.0, (sh1 - (h_hit + rise * 0.18)) * 12.5);
            occ = max(occ, (sh2 - (h_hit + rise * 0.48)) * 5.95);
            occ = max(occ, (sh3 - (h_hit + rise * 0.88)) * 3.25);
            let ss_gate = smoothstep(0.05, 0.25, ndl_geo_ss) * clamp(light_dir.y * 8.0, 0.0, 1.0) * input.light.y;
            pom_shadow = mix(1.0, 1.0 - clamp(occ, 0.0, 1.0) * 0.62, ss_gate);
        }

        // LabPBR baked crevice AO (blue channel of _n, default 1.0 when absent).
        pbr_ao = mix(1.0, clamp(nmap.b, 0.0, 1.0), cov * 0.85);

        // all reads inside the branch: with no LabPBR pack installed they cost nothing
        let spec_map = block_specular_map_level(uv_p, lod);
        smoothness = spec_map.r;
        // LabPBR's alpha is emission EXCEPT that exactly 255/255 means
        // "ignored" — the format's own footgun: any plain opaque map reads
        // as full emission if the rule isn't applied. The engine passes the
        // maps through raw (the generated sampler is a passthrough; "1 none"
        // is convention, not runtime), so the decode is the pack's job:
        // up to 254/255 scales linearly, 255 is none.
        emission_map = select(spec_map.a, 0.0, spec_map.a > 0.998);
        // LabPBR green is the reflectance: F0 up to 229/255 for dielectrics,
        // 230-254 the preset metals, 255 the albedo-as-F0 metal.
        let g = spec_map.g;
        f0 = vec3<f32>(g);
        // 230-254 carry their reflectance IN g (0.902..0.999): scale albedo by
        // g itself, not a collapsed 0.9 — the constant mis-scaled the band by
        // up to 11% and stepped hard into the 255 class (0.17.22 review).
        if (g > 0.9) { f0 = albedo_rgb * max(g, 0.9); }
        if (g > 0.999) { f0 = albedo_rgb; }
        metal_damp = mix(vec3<f32>(1.0),
                         vec3<f32>(max(1.0 - max3(f0), 0.25)),
                         step(229.5 / 255.0, g));
        emission_map *= input.emission;
        f0 *= cov;
        // THE BLUE BAND, split by value like the format says: 0-64 is
        // porosity (how thirsty the material is), 65-255 is subsurface
        // translucence. One byte is never both. Both ride coverage: the
        // junk behind cutout texels is full-range in every channel.
        sss = min(clamp((spec_map.b - 65.0 / 255.0) * (255.0 / 190.0), 0.0, 1.0), 0.6) * cov;
        porosity = select(spec_map.b * (255.0 / 64.0), 0.0, spec_map.b > 64.0 / 255.0) * cov;
        n = normalize(mix(n_geo, mapped_normal(n_geo, input.tangent, nmap), cov));
    }

    // vanilla's lit colour, in linear light, modulated by LabPBR crevice AO,
    // POM height self-shadowing, and directional normal-map diffuse tilt.
    let base = albedo_rgb * input.shaded_tint.rgb;
    var bump_diffuse = 1.0;
    if pbr && light_dir.y > 0.02 && input.light.y > 0.02 {
        let ndl_geo = max(dot(n_geo, light_dir), 0.0);
        let ndl_map = max(dot(n, light_dir), 0.0);
        let bump_ratio = clamp((ndl_map + 0.18) / (ndl_geo + 0.18), 0.45, 1.38);
        let sun_w = clamp(light_dir.y * 8.0, 0.0, 1.0) * input.light.y * cov;
        bump_diffuse = mix(1.0, bump_ratio, sun_w * 0.72);
    }
    var color = base * input.lightmap * metal_damp * (pbr_ao * pom_shadow * bump_diffuse);

    // Underwater terrain shaded by the engine's light alone is torchlit-cave
    // dark, because the sky channel arrives zeroed (see uw_sky). Paint the
    // MISSING part of the surface light, in the water's own hue. Self-gating:
    // in air the proxy equals what the engine already gave, and this adds
    // nothing; diving in fades the real world back up through the murk.
    let sky_missing = max(uw_sky(input.position) - input.light.y, 0.0);
    color += base * sky_missing * vec3<f32>(0.34, 0.50, 0.60)
           * metal_damp * (pbr_ao * pom_shadow * bump_diffuse);


    // coloured block light: shift the hue of the block-lit part, keep its brightness
    // the light grid is a trilinear 3D sample, eight fetches: skip it where no block
    // light reaches, which is most of a daylit surface. The engine's colour grid is
    // a 128-block cube around the camera that samples 0 outside, and its edge sits
    // anywhere from 48 to 64 blocks out, snapping 16 blocks whenever the cube
    // recentres — so the hue is faded in over the last stretch before 48, the
    // closest that edge ever gets. Then it fades with distance instead of switching
    // on at the cube's wall, however the cube moves.
    let gf = min(min(1.0 - smoothstep(40.0, 48.0, abs(input.position.x)),
                     1.0 - smoothstep(40.0, 48.0, abs(input.position.y))),
                 1.0 - smoothstep(40.0, 48.0, abs(input.position.z)));
    if colored_light > 0.0 && input.light.x > 0.01 && gf > 0.0 {
        let cl = block_light_color(input.position);
        // cl.a is the engine's own proximity term: (1 - d/level)^2 summed over
        // the lights that reach here — continuous in distance. sqrt brings it
        // back to a linear falloff. The hue rode on input.light.x alone, which
        // is the light engine's integer level dropping one full 1/15 rung per
        // block: that is the step. Riding the proximity curve instead lets the
        // torch's colour fade in while you walk to the flame; light.x stays as
        // the gate that the surface is block-lit at all.
        let near = sqrt(min(cl.a, 1.0));
        let tint = mix(vec3<f32>(1.0), cl.rgb, near * colored_light);
        color += base * metal_damp * near * gf * (tint - vec3<f32>(1.0));
    }
    // the engine's carried block lights — held and dropped items, and any
    // [[particle_lights]] or mod lights upstream — ride in as a hue shift
    if any(input.colored_light > vec3<f32>(0.0)) {
        color = mix(color, color * (vec3<f32>(1.0) + input.colored_light), 0.5);
    }

    // Rain on porous material (LabPBR blue 0-64): damp darkens the albedo
    // and a thin water film smooths the surface toward a mirror sheen.
    // frame.wetness is the engine's smoothed rain state — 0 when dry, and
    // porosity is 0 without maps, so either alone makes this free.
    // Before the highlight block: the smoothing must ride the same
    // smoothness the sun lobe is cut from.
    let wet = clamp(frame.wetness * porosity, 0.0, 1.0)
            // wetness is ONE global weather scalar with no position
            // (review): exclude snow (2u) while allowing rain (1u) and dry-down (0u)
            // so surfaces dry smoothly with frame.wetness after rain ends.
            * step(0.1, input.light.y) * select(0.0, 1.0, frame.precipitation != 2u);
    if wet > 0.0 {
        color *= mix(vec3<f32>(1.0), vec3<f32>(0.62), wet);
        smoothness = min(smoothness + (1.0 - smoothness) * wet, 1.0);
    }

    // Rain puddles on outdoor upward-facing terrain: world-anchored noise biased into
    // recessed height crevices (1 - h_hit), flattening normals to mirror water with
    // subtle expanding raindrop ripples. Excludes snow (2u) while drying smoothly with
    // frame.wetness after rain stops; zero cost in dry weather.
    if frame.wetness > 0.0 && frame.precipitation != 2u && n_geo.y > 0.9
        && input.light.y > 0.85 && !input.translucent && input.fluid == 0u
        && cov > 0.9 && input.material != 1u && input.material != 2u && input.material != 3u {
        let pw = input.position + frame.camera_position;
        let pn = vnoise(pw.xz * 0.14) * 0.65
               + vnoise(pw.xz * 0.42 + vec2<f32>(11.3, 4.7)) * 0.35;
        let puddle_bias = (1.0 - h_hit) * 0.25;
        let puddle = smoothstep(0.56 - frame.wetness * 0.16, 0.72 - frame.wetness * 0.12,
                                pn + puddle_bias)
                   * frame.wetness * smoothstep(0.85, 0.96, input.light.y);
        if puddle > 0.002 {
            var pn_n = n_geo;
            let pdist = length(input.position);
            if frame.rain > 0.05 && pdist < 18.0 {
                // One cheap per-cell expanding raindrop ring inside the puddle surface.
                let cell = floor(pw.xz * 1.5);
                let lf = fract(pw.xz * 1.5) - vec2<f32>(0.5);
                let rh = h21(u32(i32(cell.x)) ^ 0x27D4u, u32(i32(cell.y)) * 3u + 19u);
                let cyc = fract(frame.time * 1.15 + unit(rh));
                let ctr_off = (vec2<f32>(unit(h21(rh, 1u)), unit(h21(rh, 2u))) - vec2<f32>(0.5)) * 0.45;
                let dp = lf - ctr_off;
                let rad = length(dp);
                let ring = sin((rad - cyc * 0.42) * 34.0)
                         * exp(-abs(rad - cyc * 0.42) * 18.0)
                         * (1.0 - cyc) * (1.0 - smoothstep(10.0, 18.0, pdist));
                let dir2 = dp / max(rad, 1e-3);
                pn_n = normalize(vec3<f32>(dir2.x * ring * 0.14, 1.0, dir2.y * ring * 0.14));
            }
            n = normalize(mix(n, pn_n, puddle));
            color *= 1.0 - puddle * 0.28;
            smoothness = mix(smoothness, 0.94, puddle);
            f0 = mix(f0, vec3<f32>(0.04), puddle);
        }
    }

    // Sky-hemisphere environment reflection on smooth/wet/metallic surfaces: zero texture
    // reads, returns real reflected sky energy to metals and rain-wet stone under open sky.
    if smoothness > 0.02 && max3(f0) > 0.0 && input.light.y > 0.0 {
        let r_env = reflect(-view, n);
        let ndv_e = max(dot(n, view), 0.0);
        let graze_e = min(f0 * 3.0, vec3<f32>(1.0));
        let m_e = 1.0 - ndv_e;
        let m_e2 = m_e * m_e;
        let f_env = f0 + graze_e * (m_e2 * m_e2 * m_e);
        color += sky_gradient(r_env) * f_env * (smoothness * smoothness * input.light.y * 0.35);
    }

    // the sun's or moon's highlight where the sky reaches the surface
    if specular > 0.0 && light_dir.y > 0.0 {
        // Specular only where a normal map gives variation inside a face: a block face
        // has a flat normal, so a highlight is near-constant across it and paints the
        // whole face pale. Water keeps its glint because the wave field varies the
        // normal per fragment.
        // LabPBR's own channels decide: smoothness sets the lobe width, F0
        // the strength. A gate on f0 > 0.0 skips zero-F0 sprites wholesale —
        // the skipped face's continuation is exactly what an F0 of 0 added,
        // so no boundary can render.
        if smoothness > 0.02 && max3(f0) > 0.0 {
            var spec_lit = 1.0;
            if shadows && frame.has_shadow == 1u {
                let ground_s = max(abs(input.position.x), abs(input.position.z));
                let sfade = 1.0 - smoothstep(frame.shadow_distance * 0.75, frame.shadow_distance, ground_s);
                let ramp_s = clamp(light_dir.y * 20.0, 0.0, 1.0);
                if sfade > 0.001 && ramp_s > 0.001 {
                    let cos_s = clamp(dot(n_geo, light_dir), 0.0, 1.0);
                    let sin_s = sqrt(max(1.0 - cos_s * cos_s, 0.0));
                    let tan_s = min(sin_s / max(cos_s, 1e-3), 2.0);
                    let texel_s = max(frame.shadow_center_texel, 0.01);
                    let sp_s = shadow_position(input.position
                        + n_geo * (texel_s * (0.5 + 1.5 * sin_s))
                        + light_dir * (texel_s * (0.5 + 1.5 * tan_s)));
                    let hit_s = textureSampleCompareLevel(shadow_map, shadow_sampler,
                        clamp(sp_s.xy, vec2<f32>(0.002), vec2<f32>(0.998)), sp_s.z);
                    spec_lit = mix(1.0, mix(0.08, 1.0, hit_s), sfade * ramp_s);
                }
            }
            let sun_tint = mix(vec3<f32>(1.0), frame.sky_color * 2.0, 0.35);
            let glint = shine(n, light_dir, view, smoothness) * input.light.y * specular * spec_lit;
            // Schlick: F0 is the head-on share; grazing angles mirror more.
            // The grazing RAMP is scaled by F0 itself (to 3x) rather than
            // the textbook (1-F0): pure Schlick's largest boost goes to
            // F0 = 0 - and SPBR ships wood at F0 = 11/255 (measured from
            // acacia/birch _s: green ~11) - the near-maximum grey ramp on
            // every log. A sun-only forward pass with no environment to
            // answer for it renders that as a grey gradient across every
            // log face (owner, 0.17.10: "a gradient of grey on all of the
            // logs"). Dielectrics keep a sheen proportional to what they
            // actually mirror (11/255 x 3 = a whisper); the metal bands
            // (F0 >= .9) saturate the cap at 3x and are untouched.
            let hv = max(dot(normalize(light_dir + view), view), 0.0);
            let graze = min(f0 * 3.0, vec3<f32>(1.0));
            let mh = 1.0 - hv;
            let mh2 = mh * mh;
            let f_ang = f0 + graze * (mh2 * mh2 * mh);
            color += glint * 0.5 * f_ang * sun_tint;
        }
    }

    // LabPBR's subsurface: SUNlight through a translucent surface
    // toward the eye (blue 65-255 = the fraction). Sun-specific vectors
    // — frame.light_direction is the MOON by night, and a warm-white
    // moonlit transmission glow is wrong. sun_direction goes below the
    // horizon at night, which is this block's off switch; the y ramp
    // fades it at dawn/dusk. Gates: the FACE must point away from the
    // sun, input.light.y keeps caves out, fluids carry their own light.
    if sss > 0.0 && sss_back > 0.0 && input.fluid == 0u {
        let sun = frame.sun_direction;
        let day = clamp(sun.y * 6.0, 0.0, 1.0);
        if day > 0.0 {
            let backlit = max(-dot(n, sun), 0.0);
            let back = max(dot(sun, -view), 0.0);
            let trans = pow(back, 4.0) * backlit * sss * sss_back * 0.5 * day * input.light.y;
            color += input.albedo.rgb * vec3<f32>(1.0, 0.86, 0.66) * trans;
        }
    }

    // LabPBR's per-texel emission: glowing ore, a lamp's filament.
    // Reads the RAW albedo, not base: base carries the per-face shade stair,
    // baked AO and biome tint, and a self-light that swings with face
    // orientation is the wrong law — the identical verdict the ore-glow entry
    // below carries, finally applied to this path too (0.17.22 review).
    if emission_map > 0.0 {
        color += albedo_rgb * emission_map * 0.5;
    }

    // Ore glow: the manifest names the fourteen glowing sprites outright
    // (coal and the nether ores are deliberately outside the list), so this
    // is a block-class lookup, not a color guess. Gate and add read the raw
    // texture, not base: base carries the per-face shade and AO, and a
    // "self"-light that swings 3x with face orientation is the wrong law
    // (measured at the 0.16.39 review). The add is the texel's own color
    // times its chroma: saturated flecks brighten toward the bloom knee
    // (post/bloom_bright.wgsl — diamond, gold and emerald cross it and halo;
    // the pale sprites glow without one until the slider lifts them over),
    // the stone or deepslate host gates out, and the hue carries itself with
    // no per-ore table. Gate floor 0.05 sits a quarter above the warmest
    // overworld host texel measured (0.0375, deepslate redstone). Where a
    // LabPBR pack already emits through the block above, this adds only the
    // excess over that emission: never a stack, and no per-texel handoff on
    // the smallest step of an 8-bit channel.
    if ore_glow > 0.0 && input.material == 8u {
        let lit = input.albedo.rgb;
        let fleck = smoothstep(0.05, 0.25,
            max(lit.r, max(lit.g, lit.b)) - min(lit.r, min(lit.g, lit.b)));
        color += lit * max(ore_glow * fleck - emission_map * 0.5, 0.0);
    }


    if !input.translucent {
        // what the post passes read: world normal, smoothness, and the sky light as our own data
        set_surface(n, smoothness, input.light.y);
    }
    return Surface(vec4<f32>(fogged(max(color, vec3<f32>(0.0)), input.position), alpha));
}
