// Sun shafts: real volumetric in-scattering, at a quarter of the world's resolution
// — the architecture Frostbite/ARM/small-world-machine converged on. March each
// camera ray from the eye to the surface it hits (or the shadow map's reach for open
// sky), and at each step ask the shadow map whether that point in the air can reach
// the light. The average lit-fraction along the path IS the shaft — occluder
// silhouettes stretched toward the camera with true perspective, converging on the
// sun because the march is in the world, not in the picture: beam structure comes
// from geometry, never from smearing scene colour. Forward scattering is a Schlick
// lobe in ANGLE space, so the fan is round and aspect-proof. Steps are
// stratified-jittered and each verdict is a soft depth ramp; four steps per
// frame, then post/rays_accum.wgsl folds ~thirteen jittered frames (96%
// weight) into the cell by the engine's camera-motion reprojection law — the
// low-res volumetrics consensus (fewer steps + temporal accumulation). With
// the history trusted the beams are smoother than the old ten ever drew;
// exactly where the history gate fires (fast moves, resets) the cell pays the
// raw four-step estimate — momentarily coarser than the old ten, never worse
// than a frame behind. The same march runs nightward against the moon's shadow map
// (frame.light_direction IS the night caster).
override god_rays: f32 = 0.45;
override moon_shafts: f32 = 0.7;

fn post(input: PostInput) -> vec4<f32> {
    if god_rays <= 0.001 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let sun = frame.sun_direction;
    let moon = frame.moon_direction;
    let night = clamp(-sun.y * 2.4, 0.0, 1.0);
    let moon_mode = sun.y < -0.02 && moon_shafts > 0.001 && moon.y > 0.02;
    // The shadows toggle takes shafts with it (no map, no verdicts): say it
    // here, before the corner-depth toll, not via march < 0.5 after it.
    if abs(sun.y) <= 0.02 || frame.has_shadow == 0u
        || (sun.y < -0.02 && (moon.y <= 0.02 || moon_shafts <= 0.001)) {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);    // dusk handover; night with the
    }                                            // moon slider off stays black
    let light = select(sun, moon, moon_mode);
    // Day-side pre-fade: shafts PEAK at sunset, so the blackout window's edge was
    // the loudest possible place for a step. Day strength rides elevation to zero
    // inside the window; full day is untouched (fade = 1 past sun.y 0.12).
    let day_fade = smoothstep(0.02, 0.12, sun.y);
    let strength = god_rays * select(day_fade, moon_shafts * 0.55 * night, moon_mode);
    if strength <= 0.001 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }

    // Forward-scatter lobe, Schlick's power-light Henyey-Greenstein stand-in, in the
    // angle between the view ray and the light. Round by construction: the fan
    // never stretches with the aspect ratio.
    let dir = ray_dir(input.uv);
    let mu = dot(dir, light);
    // Shared phase function (common.wgsl): base Schlick lobe plus tight Mie corona.
    let glow = shaft_glow(mu);
    // Pixels the light barely reaches forward cannot pay for a march: bail BEFORE
    // any depth or shadow traffic. Sun behind the camera lands here. But the bail
    // itself must not draw: a hard cut sits at a fixed angle from the light and
    // renders as a faint circle tilting with it. Keep the threshold sub-LSB and
    // ramp the last orders of magnitude away, so the boundary is a fade, never
    // an edge.
    let gs = glow * strength;
    if gs < 0.0008 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let bail = smoothstep(0.0008, 0.005, gs);

    // input.depth IS depth_at(input.uv) — the engine's generated entry
    // passes exactly that (stages.rs POST_ENTRIES); skip the load.
    let depth = input.depth;
    let over_sky = depth == 0.0;
    // The march stops at the surface the ray hits: no scattering drawn through walls.
    // One depth sample per quarter-res cell is not enough at block corners: a
    // cell that reads sky can still contain a corner, the ray marches past the
    // block, and the lit fan bleeds across it on upsample. Stop at the nearest
    // of the cell's four corner texels, so the march can never pass a solid
    // surface that sits inside its own pixel.
    // Distances squared, one square root at the end. view_position is view_inverse *
    // (projection_inverse * clip) with view_inverse a PURE ROTATION (camera.rs view_matrix:
    // a quaternion, no translation; bob and spin ride the projection) — rotations preserve
    // length, and every candidate is non-negative, so min-of-squared picks the same corner
    // as min-of-length. Saves four 4x4 products, four vec3 divides and a sqrt per corner.
    var sq_stop = 1.0e18;
    if !over_sky {
        let cv0 = frame.projection_inverse * vec4<f32>(input.uv.x * 2.0 - 1.0,
                                                       1.0 - input.uv.y * 2.0, depth, 1.0);
        sq_stop = dot(cv0.xyz, cv0.xyz) / (cv0.w * cv0.w);
    }
    let off = vec2<f32>(1.5) / frame.resolution;
    let corners = array<vec2<f32>, 4>(
        clamp(input.uv + vec2<f32>(-off.x, -off.y), vec2<f32>(0.0), vec2<f32>(1.0)),
        clamp(input.uv + vec2<f32>(off.x, -off.y), vec2<f32>(0.0), vec2<f32>(1.0)),
        clamp(input.uv + vec2<f32>(-off.x, off.y), vec2<f32>(0.0), vec2<f32>(1.0)),
        clamp(input.uv + vec2<f32>(off.x, off.y), vec2<f32>(0.0), vec2<f32>(1.0)),
    );
    for (var i = 0; i < 4; i++) {
        let d = depth_at(corners[i]);
        if d != 0.0 {
            let cv = frame.projection_inverse * vec4<f32>(corners[i].x * 2.0 - 1.0,
                                                          1.0 - corners[i].y * 2.0, d, 1.0);
            sq_stop = min(sq_stop, dot(cv.xyz, cv.xyz) / (cv.w * cv.w));
        }
    }
    let reach = frame.shadow_distance * 1.4;
    let march = min(sqrt(sq_stop), reach);
    if march < 0.5 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);    // face planted in a block
    }

    // has_shadow == 0u returned at the top gate; this guard is the map-
    // presence contract for the march body, not a live branch.
    var beam = 1.0;
    if frame.has_shadow == 1u {
        let texel = max(frame.shadow_center_texel, 0.01);
        // A fixed toward-light bias. The shade pass's along-light term is
        // texel*(0.5+1.5*tan a), so this is conservative at mid angles and
        // under-biased past ~16 blocks, where edge texels run up to 4x coarser.
        let bias = light * (texel * 1.5);
        // Per-pixel start offset, seeded from the pass's own pixel grid: input.pixel
        // IS that grid, bijective at any pass size (the old uv*scale formula collapsed
        // two cells onto one seed whenever the quarter was not integral).
        // IT MUST BE AN UNCORRELATED HASH, NOT A LOW-DISCREPANCY SEQUENCE. This line
        // used to be fract(52.9829189 * fract(dot(pp, vec2(0.7548776662, 0.5698403028))))
        // - the R2 pair - which is smooth and stratified, and that is exactly the
        // failure: its level sets are straight parallel stripes, so the per-frame
        // stride below advances every pixel's phase by the SAME amount and the pixels
        // that cross the coverage threshold together form stripes. Measured spectral
        // peak-to-mean of the seed field (1.0 = white noise): 3028 at 1280x720, 1982 at
        // 960x540, ~5-cell pitch = 20 display px. Those stripes ARE the harmonic band
        // strobe reported at 0.17.27; the march's own sampling had nothing to do with it.
        // An integer avalanche hash measures 3.9 at the worst grid tested (3.8-3.9 at
        // every one of eight sizes from 320x180 to 1280x720), mean 0.5005, and u32
        // arithmetic is exactly specified, so it cannot change appearance per driver the
        // way a sin()-based hash would. Rule for any sub-native pass: the jitter needs
        // isotropy MEASURED as spectral concentration on the pass's REAL grid, because a
        // sequence that looks white per-pixel can still be a grating over 5-pixel blocks.
        let pp = input.pixel;
        var h = u32(pp.x) * 2654435769u ^ (u32(pp.y) * 2246822519u);
        h = (h ^ (h >> 16u)) * 2246822507u;
        h = (h ^ (h >> 13u)) * 3266489909u;
        h = h ^ (h >> 16u);
        // Top 24 bits, not the bottom: the low bits of a multiply chain carry a spatial
        // ramp and measure 460-550, nearly as bad as the R2 field they replace.
        let jitter = f32(h >> 8u) * 0.000000059604644775390625;   // == /2^24, exact
        // Per-frame stride on top of the per-pixel seed: successive frames sample
        // different sub-step positions, so what the history accumulates is a
        // stratified set instead of one pattern repeated (Frostbite's temporal-
        // upsampling offset). THE STRIDE MUST NOT REUSE THE PER-STEP IRRATIONAL.
        // This line used to carry the same 0.6180339887 as the per-step offsets
        // below, and sharing one irrational makes o(frame+1, step i) land exactly
        // where o(frame, step i+1) stood: three of the four sub-step phases get
        // reused each frame but retagged to the next slot, so the estimate does
        // not decorrelate, it ALTERNATES (measured lag-1 autocorrelation of beam
        // = -0.42; dominant spectral line at 2.62 frames = 23 Hz at 60 fps). The
        // history's cross-box only opens where the raw field is steep, i.e. at
        // shaft edges, so that alternation reached the picture as flashing banding
        // hugging the shaft edges (owner report, 0.17.28).
        // Measured frame-to-frame mean-square beam change, by stride: 1/13 =
        // 0.0067, iid 0.0172, 1/4 0.0192, golden 0.0241 (the old value, worst of
        // the unbiased options), 1/2 0.0265 (also biased, an exact every-other-
        // frame flash). A fixed per-pixel offset would give 0 variance but prints
        // -0.12 beam of bias into a 96%-weight history, so it is not the answer.
        // 1/13 is chosen because its period matches the history's ~14-frame 96%
        // convergence window: the fold still sees every phase, so it stays
        // unbiased. Known cost: the pattern is deterministic, so a faint 13-frame
        // pulse is possible where the window and the cycle align.
        // The index still rides mod 1024: raw f32(frame_index) grows until its ulp
        // swallows the sub-step fractions - distinct offsets collapse to a handful
        // after hours of uptime and to ONE after days, silently un-dithering the
        // staircase. 1024/13 is 78.8 cycles, periodic but never degenerate.
        let seed = jitter + f32(frame.frame_index % 1024u) * 0.0769230769;
        let step_len = march / 4.0;
        // Soft depth test. A binary tap answers 0 or 1, and N of them make the
        // beam an N+1-level staircase. Load the stored depth and ramp the
        // verdict. The penumbra must be at least ONE march step: the estimator
        // is samples spaced step_len apart, and a ramp sized in shadow texels
        // (2.5 texels = 0.31 blocks here) is narrower than that spacing, so the
        // samples flip one at a time and the beam moves in fractions. Where a
        // shadow edge runs horizontally, those fractions are the horizontal
        // bands. One step of ramp makes consecutive samples overlap and the
        // beam continuous; both terms are unit-free clip-z distances.
        let texel_world = 2.0 * frame.shadow_distance / max(frame.shadow_resolution, 1.0);
        let z0 = shadow_position(vec3<f32>(0.0)).z;
        let z_texel = abs(shadow_position(light * texel_world).z - z0) * 2.5;
        let z_step = abs(shadow_position(dir * step_len).z - z0);
        let ramp = max(max(z_texel, z_step), 1.0e-6);
        let inv_ramp = 1.0 / ramp;      // sixteen divides by one loop-invariant
                                        // denominator: pay it once (V3)
        // The shadow camera is ORTHOGRAPHIC (native_shadow.rs), so the clip map is
        // affine in the step point: clip = s * (M * (dir*step_len, 0)) + (M * (bias, 1)).
        // Two products per cell replace four per-loop matrix multiplies; the re-
        // association moves clip by ~1e-5 blocks against a ~0.11-block centre texel,
        // far under the ramp (which is at least one march step wide).
        let vstep = dir * step_len;
        let q_dir = frame.shadow_view_proj * vec4<f32>(vstep, 0.0);
        let q_base = frame.shadow_view_proj * vec4<f32>(bias, 1.0);
        // Light-axis depth shift of the center bias: scaled by (1/dw - 1) below so far
        // steps where radial distortion widens texels up to 4x keep proportional bias.
        let z_bias_delta = (frame.shadow_view_proj * vec4<f32>(bias, 0.0)).z;
        let kd = frame.shadow_distortion;
        let omk = 1.0 - kd;
        let daxis = max(abs(dir.x), abs(dir.z));
        let dims = vec2<i32>(textureDimensions(shadow_map));
        let hi = dims - vec2<i32>(1, 1);
        let far_target = select(0.30, 0.0, !over_sky);
        var lit_sum = 0.0;
        var w_sum = 0.0;
        // Extinction weighting (GPU Gems 3 ch.13 in-scatter): distant air
        // eats the light a step contributes, so near coverage must not be
        // averaged flat with far. DENSITY is the weather hook: rain thickens
        // the air, which grades the beams and (via the amp below) brightens
        // them - weather could not touch shafts at all before.
        let dens = 0.006 * (1.0 + 1.2 * frame.rain);
        for (var i = 0u; i < 4u; i = i + 1u) {
            let fi = f32(i);
            // Per-step offsets decorrelate the coverage samples, so the mean
            // converges instead of flipping in lockstep along a contour.
            let s = fi + fract(seed + fi * 0.6180339887);
            let t = s * step_len;
            // Past the map's edge there is no verdict; fade toward wrong-dark, the
            // same honesty law as the ground-fog verdict in composite.wgsl (never
            // sun through mountains). Evaluating past before the loads skips all four
            // shadow_map fetches once past saturates at 1.0 (bit-identical).
            let d = t * daxis;           // == max(abs(p.x), abs(p.z)) for t >= 0
            let past = smoothstep(1.0, 1.35, d / max(frame.shadow_distance, 1.0));
            var cov = far_target;
            if past < 1.0 {
                let clip = q_dir * s + q_base;
                // shadow_position + shadow_distort inline (SHADOW_HELPERS, stages.rs), with
                // the vector divide one reciprocal-multiply and max(abs) on the scaled ray.
                let inv_dw = length(clip.xy) * kd + omk;
                let dw = 1.0 / inv_dw;
                let spx = clip.x * dw * 0.5 + 0.5;
                let spy = 0.5 - clip.y * dw * 0.5;
                let spz = min(clip.z + max(inv_dw - 1.0, 0.0) * z_bias_delta, 1.0);
                // 2x2 bilinear coverage: C0 across shadow texels, no box-cell steps.
                let u = vec2<f32>(spx, spy) * vec2<f32>(dims) - vec2<f32>(0.5);
                let b = vec2<i32>(floor(u));
                let f = u - vec2<f32>(b);
                let d0 = textureLoad(shadow_map, clamp(b, vec2<i32>(0), hi), 0);
                let d1 = textureLoad(shadow_map, clamp(b + vec2<i32>(1, 0), vec2<i32>(0), hi), 0);
                let d2 = textureLoad(shadow_map, clamp(b + vec2<i32>(0, 1), vec2<i32>(0), hi), 0);
                let d3 = textureLoad(shadow_map, clamp(b + vec2<i32>(1, 1), vec2<i32>(0), hi), 0);
                let c0 = clamp((d0 - spz) * inv_ramp + 0.5, 0.0, 1.0);
                let c1 = clamp((d1 - spz) * inv_ramp + 0.5, 0.0, 1.0);
                let c2 = clamp((d2 - spz) * inv_ramp + 0.5, 0.0, 1.0);
                let c3 = clamp((d3 - spz) * inv_ramp + 0.5, 0.0, 1.0);
                let s2 = mix(mix(c0, c1, f.x), mix(c2, c3, f.x), f.y);
                cov = mix(s2, far_target, past);
            }
            let wgt = exp(-dens * t);
            lit_sum += cov * wgt;
            w_sum += wgt;
        }
        beam = lit_sum / max(w_sum, 1.0e-4);
        // ---- Distant-caster veto: light visibility past the map's box ----
        // The map is an orthographic box only ±shadow_distance about the camera
        // (native_shadow.rs camera()); a ridge beyond that edge hides the sun ITSELF
        // but casts nothing here, and the beam above - a mean over LOCAL air - then
        // paints the full fan out of that ridge (owner report, 0.17.56). The depth
        // buffer does see the ridge out to render distance, so ask it: march toward
        // the light from one representative point of the air column and count the
        // samples whose line of sight sits behind a stored surface farther than the
        // box. The light is directional: one escaped sample means the sun's parallel
        // rays clear the geometry for ALL of this cell's air, so the veto is a count
        // threshold, not a per-probe mean, and it softens only where a silhouette
        // crosses the light cone - where real crepuscular fans fray anyway. Box-side
        // sight lines are skipped: inside the box the map already voted, and
        // double-vetoing would darken a fan the map correctly keeps lit. The 0.30
        // past-edge aerial floor rides the veto too - no direct sun, no aerial glow.
        let vis_p = dir * (march * 0.6);
        // uv of an arbitrary world point from the two matrices the post stage binds:
        // view_inverse is a pure rotation (camera.rs view_matrix) and
        // projection_inverse IS the pixel-ray generator ray_dir uses - a pixel's
        // camera ray is PI[0]*nx + PI[1]*ny + PI[3], so the point sits on it exactly
        // when the cross product with qc vanishes: a 2x2 linear system in (nx, ny).
        // Hand-rolled because the engine's naga front end has no matrix_inverse.
        let pi0 = frame.projection_inverse[0];
        let pi1 = frame.projection_inverse[1];
        let pi3 = frame.projection_inverse[3];
        let vis_step = max(frame.shadow_distance * 7.0, 384.0) / 8.0;
        var hits = 0.0;
        for (var j = 0u; j < 8u; j = j + 1u) {
            // Jittered along the sight ray; the seed already advances per frame, and
            // 0.37 shares no slot with the 1/13 stride (the 0.17.28 alternation law).
            let s = (f32(j) + fract(seed + f32(j) * 0.37)) * vis_step;
            let q = vis_p + light * s;
            let qc = (transpose(frame.view_inverse) * vec4<f32>(q, 1.0)).xyz;
            let a1 = qc.y * pi0.z - qc.z * pi0.y;
            let b1 = qc.y * pi1.z - qc.z * pi1.y;
            let c1 = qc.y * pi3.z - qc.z * pi3.y;
            let a2 = qc.z * pi0.x - qc.x * pi0.z;
            let b2 = qc.z * pi1.x - qc.x * pi1.z;
            let c2 = qc.z * pi3.x - qc.x * pi3.z;
            let det = a1 * b2 - a2 * b1;
            if abs(det) < 1.0e-9 {
                continue;                          // degenerate pixel ray: assume clear
            }
            let nx = (b1 * c2 - b2 * c1) / det + frame.jitter.x;
            let ny = (a2 * c1 - a1 * c2) / det + frame.jitter.y;
            let uvj = vec2<f32>(nx * 0.5 + 0.5, 0.5 - ny * 0.5);
            if uvj.x < 0.0 || uvj.x > 1.0 || uvj.y < 0.0 || uvj.y > 1.0 {
                continue;                          // occluder off-screen: never veto
            }
            let dj = depth_at(uvj);
            if dj == 0.0 {
                continue;                          // sight line reaches sky: escaped
            }
            let w = view_position(uvj, dj);
            let wl = length(w);
            if wl <= frame.shadow_distance {
                continue;                          // box-side: the map owns this vote
            }
            if wl >= length(q) - 1.0 {
                continue;                          // surface behind the sample: not blocking
            }
            if dot(w - vis_p, light) <= 0.0 {
                continue;                          // occluder behind the column
            }
            hits = hits + 1.0;
        }
        // One stray hit (a distant bird, a depth seam) must not kill the fan; a
        // ridge hiding the sun trips most of the far samples. The soft ramp between
        // keeps thin far occluders as a partial dim, not a flip.
        beam = beam * (1.0 - smoothstep(1.0, 3.5, hits));
    }

    let low = 1.0 - clamp(light.y * 1.6, 0.0, 1.0);
    let day_tint = mix(vec3<f32>(1.0, 0.97, 0.92), vec3<f32>(1.0, 0.78, 0.52), low);
    // moonlight is a cold silver, and it never warms at a horizon the sun left hours ago
    let tint = select(day_tint, vec3<f32>(0.70, 0.80, 1.05), moon_mode);
    // A fully lit path is plain aerial glow; occluded paths cut it to a sliver,
    // and the cut pattern IS the shaft structure. The glow rides the verdict:
    // opaque geometry covering the light must fully occlude the flare, not keep a
    // 15% floor of it (that leaked the halo through cliffs).
    // The path factor replaces the old select(0.42, 0.24, over_sky), which
    // PENALIZED the longest lit paths - the review ledger's own words: it
    // "discounts the direction real crepuscular rays are brightest in".
    // Physics: in-scatter grows with the length of illuminated air the eye
    // collects along the ray, so the factor rides the marched length (sky
    // rays march the full reach). The band keeps today's look near the
    // middle and lifts only the long grazing paths. Rain's amp term thickens
    // visible beams with the same dens the loop weights with.
    let amp = strength * glow * beam * bail
            * (0.55 + 0.45 * light.y)
            * (0.28 + 0.24 * min(march / reach, 1.0))
            * (1.0 + 0.7 * frame.rain);
    return vec4<f32>(tint * amp, 1.0);
}
