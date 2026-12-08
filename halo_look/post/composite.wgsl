// The last pass, at the window's size: the world's picture times the half-res shade target,
// plus the quarter-res bloom, a grade that follows the time of day, a vignette, and an
// edge-directed filter. The pack's own [tonemap] ACES curve runs after this pass.
override saturation: f32 = 1.2;
override warmth: f32 = 0.35;
override vignette: bool = true;
override edge_smooth: f32 = 1.0;
override clarity: f32 = 0.25;
override film_grain: f32 = 0.35;
override night_grade: f32 = 0.6;
// Night dread master (0.17.79): declared here and in material.wgsl -- one
// option, two stages, the sky_haze pattern. Default matches the manifest.
override night_dread: f32 = 0.8;
override ground_fog: f32 = 0.45;
override fog_line: f32 = 100.0;
override aerial_haze: f32 = 0.25;
override god_rays: f32 = 0.45;
// Declared to MIRROR the writers' blackout gates: a producer
// that early-outs to black must not buy a full-res read of its black. Defaults
// match the manifest exactly, as everywhere.
override bloom: f32 = 0.4;
override shadows: bool = true;
override contact_ao: f32 = 0.5;
override moon_shafts: f32 = 0.7;

// One pixel's four neighbours, loaded as integers. A full-res post pixel's uv sits at the
// exact centre of a texel, so a centre-weighted bilinear sample and a textureLoad of that
// texel return the same number; the explicit clamp keeps the sampler's edge behaviour.
// This turns the edge test and the clarity high-pass from 8 bilinear reads (32 fetches)
// into 4 loads (4 fetches) that they SHARE.
fn scene_at(p: vec2<i32>) -> vec3<f32> {
    let dims = vec2<i32>(frame.resolution);
    let v = textureLoad(scene_color, clamp(p, vec2<i32>(0, 0), dims - vec2<i32>(1, 1)), 0).rgb;
    // Same band as the inlet: a NaN neighbour must not wash into clarity's
    // high-pass or edge smoothing one pixel further per pass.
    if !(v.r >= 0.0 && v.r <= 100000.0 && v.g >= 0.0 &&
         v.g <= 100000.0 && v.b >= 0.0 && v.b <= 100000.0) {
        return vec3<f32>(0.0);
    }
    return v;
}

// Not FXAA 3.11. min/max luma over the shared cross is an edge test that does not care
// what order the neighbours arrive in, and it costs no extra reads because those texels
// were fetched for clarity anyway. Most pixels are flat block interior and return here
// after a single test; only a real edge pays for the blur.
fn smooth_edges(uv: vec2<f32>, c: vec3<f32>, cn: vec3<f32>, cs: vec3<f32>,
                cw: vec3<f32>, ce: vec3<f32>) -> vec3<f32> {
    let lc = luma(c);
    let ln = luma(cn);
    let ls = luma(cs);
    let lw = luma(cw);
    let le = luma(ce);
    let lo = min(lc, min(min(ln, ls), min(lw, le)));
    let hi = max(lc, max(max(ln, ls), max(lw, le)));
    let range = hi - lo;
    if range < max(0.0312, hi * 0.125) {
        return c;
    }
    let px = 1.0 / frame.resolution;
    let grad = vec2<f32>(lw - le, ln - ls);
    let gl = max(length(grad), 1e-5);
    let along = vec2<f32>(-grad.y, grad.x) / gl;   // along the edge, across the gradient
    let step = along * px * 1.5;
    // Band-reject the two blur reads with the inlet's and scene_at's predicate:
    // a NaN texel inside the bilinear footprint must not wash into the edge
    // smoothing (that law names this pass), or the mix below carries it onward.
    let a_raw = textureSampleLevel(scene_color, linear_sampler, uv + step, 0.0).rgb;
    let b_raw = textureSampleLevel(scene_color, linear_sampler, uv - step, 0.0).rgb;
    let a = select(vec3<f32>(0.0), a_raw, a_raw.r >= 0.0 && a_raw.r <= 100000.0
        && a_raw.g >= 0.0 && a_raw.g <= 100000.0 && a_raw.b >= 0.0 && a_raw.b <= 100000.0);
    let b = select(vec3<f32>(0.0), b_raw, b_raw.r >= 0.0 && b_raw.r <= 100000.0
        && b_raw.g >= 0.0 && b_raw.g <= 100000.0 && b_raw.b >= 0.0 && b_raw.b <= 100000.0);
    let blend = clamp(range / max(hi, 1e-4) * 1.5, 0.0, 0.5) * edge_smooth;
    return mix(c, (a + b) * 0.5, blend);
}

fn post(input: PostInput) -> vec4<f32> {
    var raw_c = input.color.rgb;
    // Band-reject non-finite scene pixels AT THE COMPOSITE INLET. The bloom's
    // bright pass already starves the blur (that gate's Bevy #26335 comment
    // carries the lineage); this is the DIRECT-color leg: a NaN arriving here
    // otherwise rides clarity's high-pass (raw_c at the detail term) and the
    // tonemap as a white stain wherever a face crosses the eye plane. NaN
    // fails every comparison, so a per-channel magnitude band lands it on
    // black: one dead pixel instead of a flash.
    if !(raw_c.r >= 0.0 && raw_c.r <= 100000.0 && raw_c.g >= 0.0 &&
         raw_c.g <= 100000.0 && raw_c.b >= 0.0 && raw_c.b <= 100000.0) {
        raw_c = vec3<f32>(0.0);
    }
    var c = raw_c;
    // NIGHT DREAD, lens leg: chromatic fringing on the outer frame -- the
    // radial dispersion a cheap lens does at its edges, the tension-noise
    // beat every horror post-processing list carries. Two band-rejected taps
    // of the scene at +-offset along the radius swap R and B in by the edge
    // weight; green stays put. It runs before the grade and the shade so
    // everything downstream treats the fringed pixel as one pixel, and it
    // skips whole by day: one compare against night_dread, one against the
    // sun, and the inner weight gates the taps off the middle of the frame.
    if night_dread > 0.001 {
        let night_ca = clamp(-frame.sun_direction.y * 2.0, 0.0, 1.0);
        if night_ca > 0.0 {
            let rad = input.uv - vec2<f32>(0.5);
            let ca_w = smoothstep(0.28, 0.72, length(rad)) * night_ca * night_dread;
            if ca_w > 0.004 {
                // The radius vector carries direction AND magnitude, so no
                // normalize: expressed in pixels the split is resolution-
                // independent -- about 2.3 px of radial offset at the corners
                // on the 0.8 default, 2.8 px at full dread.
                let off = rad * (4.0 * ca_w) / vec2<f32>(frame.resolution);
                let r_raw = textureSampleLevel(scene_color, linear_sampler,
                                               input.uv + off, 0.0).rgb;
                let b_raw = textureSampleLevel(scene_color, linear_sampler,
                                               input.uv - off, 0.0).rgb;
                // The inlet's band law on both taps: a non-finite neighbour
                // falls back to the centre's own channel, never to black.
                c.r = mix(c.r, select(c.r, r_raw.r,
                    r_raw.r >= 0.0 && r_raw.r <= 100000.0), ca_w);
                c.b = mix(c.b, select(c.b, b_raw.b,
                    b_raw.b >= 0.0 && b_raw.b <= 100000.0), ca_w);
            }
        }
    }
    // Fetch the cross once, and only when a feature that reads it is on.
    let ctr = vec2<i32>(input.uv * frame.resolution);
    var cn = c;
    var cs = c;
    var cw = c;
    var ce = c;
    if edge_smooth > 0.0 || clarity > 0.001 {
        cn = scene_at(ctr + vec2<i32>(0, -1));
        cs = scene_at(ctr + vec2<i32>(0, 1));
        cw = scene_at(ctr + vec2<i32>(-1, 0));
        ce = scene_at(ctr + vec2<i32>(1, 0));
    }
    if edge_smooth > 0.0 {
        c = smooth_edges(input.uv, c, cn, cs, cw, ce);
    }
    // Reconstruct view-space position once for depth-guided upsamples (shade_buf and
    // rays_hist), ground fog, and aerial perspective.
    let fdepth = input.depth;
    var has_fpos = false;
    var fpos = vec3<f32>(0.0);
    var fdist = 400.0;
    if fdepth > 0.0 {
        fpos = view_position(input.uv, fdepth);
        fdist = length(fpos);
        has_fpos = true;
    }
    let full_dist = min(fdist, 400.0);
    let inv_depth_scale = 1.0 / max(full_dist * 0.12, 1.5);

    // Depth-guided 4-tap joint-bilateral upsample of half-res shade_buf: keeps
    // shadows and Contact AO razor-crisp on 90-degree block corners and silhouettes.
    // Sky pixels (!has_fpos) are always unshaded (1,1,1), so skip all 4 loads on sky.
    // The filter's depth channel is REAL: shade_buf is a kept [[resource]],
    // which is what makes the engine run the alpha-preserving entry (stages.rs
    // POST_ENTRIES_KEPT); on a plain output the alpha arrives 1.0 and the
    // Lorentz weights cancel to plain bilinear.
    // Where the producer early-outs to (1,1,1) — shadows off AND contact shading
    // off — a multiply by 1 is a no-op, so skip the loads. The gate mirrors
    // shade.wgsl's do_shadow || do_ao TOGGLE terms; the producer's per-pixel
    // fades (shadow_fade, ao_fade, strength, s.present) stay on its side, so a
    // pixel past both reaches still pays the four loads of white: a
    // conservative superset — it can never skip a shade the producer wrote.
    var shade = vec3<f32>(1.0);
    if has_fpos && ((shadows && frame.has_shadow == 1u) || contact_ao > 0.001) {
        let sdims = vec2<f32>(textureDimensions(shade_buf));
        let shi = vec2<i32>(sdims) - vec2<i32>(1, 1);
        let spos = input.uv * sdims - vec2<f32>(0.5);
        let sbase = vec2<i32>(floor(spos));
        let sf = spos - vec2<f32>(sbase);
        let s00 = textureLoad(shade_buf, clamp(sbase, vec2<i32>(0), shi), 0);
        let s10 = textureLoad(shade_buf, clamp(sbase + vec2<i32>(1, 0), vec2<i32>(0), shi), 0);
        let s01 = textureLoad(shade_buf, clamp(sbase + vec2<i32>(0, 1), vec2<i32>(0), shi), 0);
        let s11 = textureLoad(shade_buf, clamp(sbase + vec2<i32>(1, 1), vec2<i32>(0), shi), 0);
        let sb00 = (1.0 - sf.x) * (1.0 - sf.y);
        let sb10 = sf.x * (1.0 - sf.y);
        let sb01 = (1.0 - sf.x) * sf.y;
        let sb11 = sf.x * sf.y;
        let sd00 = (s00.a - full_dist) * inv_depth_scale;
        let sd10 = (s10.a - full_dist) * inv_depth_scale;
        let sd01 = (s01.a - full_dist) * inv_depth_scale;
        let sd11 = (s11.a - full_dist) * inv_depth_scale;
        let sw00 = sb00 / (1.0 + sd00 * sd00);
        let sw10 = sb10 / (1.0 + sd10 * sd10);
        let sw01 = sb01 / (1.0 + sd01 * sd01);
        let sw11 = sb11 / (1.0 + sd11 * sd11);
        let swsum = sw00 + sw10 + sw01 + sw11;
        shade = select(
            s00.rgb * sb00 + s10.rgb * sb10 + s01.rgb * sb01 + s11.rgb * sb11,
            (s00.rgb * sw00 + s10.rgb * sw10 + s01.rgb * sw01 + s11.rgb * sw11) / swsum,
            swsum > 1.0e-5);
        c *= shade;
    }
    // glow_buf/blur are pure black whenever the bright stage is gated off
    // (bloom_bright.wgsl), so the add has nothing to add.
    if bloom > 0.0 {
        c += textureSampleLevel(glow_blur, linear_sampler, input.uv, 0.0).rgb;
    }

    // Joint-bilateral depth-guided upsample of quarter-res rays_hist (Eisemann &
    // Durand 2004): weights the four nearest quarter-res cells by bilinear footprint
    // times Lorentzian similarity between full-res distance and the cell's packed
    // distance in A. Eliminates bright shaft bleed across foreground silhouettes.
    // The gate mirrors rays_accum.wgsl:37-39's blackout set except its strength
    // cut: the writer also blacks out where god_rays * smoothstep(0.02, 0.12,
    // sun.y) <= 0.001 — a sliver just ABOVE the 0.02 cutoff that stays live
    // here, about half a second per dawn or dusk crossing at the 0.45 default
    // and 1.6 s at 0.05. The mismatch is safe in one direction:
    // where the writer runs black, upsampling black adds nothing.
    let sun_r = frame.sun_direction;
    let moon_r = frame.moon_direction;
    let rays_live = god_rays > 0.001 && frame.has_shadow == 1u
        && (sun_r.y > 0.02
            || (sun_r.y < -0.02 && moon_shafts > 0.001 && moon_r.y > 0.02));
    if rays_live {
        let rdims = vec2<f32>(textureDimensions(rays_hist));
        let rhi = vec2<i32>(rdims) - vec2<i32>(1, 1);
        let rpos = input.uv * rdims - vec2<f32>(0.5);
        let rbase = vec2<i32>(floor(rpos));
        let rf = rpos - vec2<f32>(rbase);
        let r00 = textureLoad(rays_hist, clamp(rbase, vec2<i32>(0), rhi), 0);
        let r10 = textureLoad(rays_hist, clamp(rbase + vec2<i32>(1, 0), vec2<i32>(0), rhi), 0);
        let r01 = textureLoad(rays_hist, clamp(rbase + vec2<i32>(0, 1), vec2<i32>(0), rhi), 0);
        let r11 = textureLoad(rays_hist, clamp(rbase + vec2<i32>(1, 1), vec2<i32>(0), rhi), 0);
        let b00 = (1.0 - rf.x) * (1.0 - rf.y);
        let b10 = rf.x * (1.0 - rf.y);
        let b01 = (1.0 - rf.x) * rf.y;
        let b11 = rf.x * rf.y;
        let rd00 = (r00.a - full_dist) * inv_depth_scale;
        let rd10 = (r10.a - full_dist) * inv_depth_scale;
        let rd01 = (r01.a - full_dist) * inv_depth_scale;
        let rd11 = (r11.a - full_dist) * inv_depth_scale;
        let w00 = b00 / (1.0 + rd00 * rd00);
        let w10 = b10 / (1.0 + rd10 * rd10);
        let w01 = b01 / (1.0 + rd01 * rd01);
        let w11 = b11 / (1.0 + rd11 * rd11);
        let wsum = w00 + w10 + w01 + w11;
        let rays = select(
            r00.rgb * b00 + r10.rgb * b10 + r01.rgb * b01 + r11.rgb * b11,
            (r00.rgb * w00 + r10.rgb * w10 + r01.rgb * w01 + r11.rgb * w11) / wsum,
            wsum > 1.0e-5);
        c += rays;
    }

    // Ground fog: a shallow world-height band with a slow noise field, so mist pools
    // in valleys and drapes across the lake instead of hazing the whole screen. By
    // DAY the veil wears the pixel's own light (a darkening, near-invisible — the
    // owner's standing "no day fog" rule). By NIGHT it carries what the air scatters
    // (sky along the ray, gated on sun elevation) plus silver where it faces the
    // moon — night fog that glows on its own is the wallpaper look; one that is
    // black on black over a lake is invisible (0.17.24/25 lessons).
    // Overworld only, and not from inside water: "below the fog line" is true of
    // every cave and mineshaft, and the Nether's sun does not exist.
    if ground_fog > 0.0 && has_fpos && frame.dimension == 0 && frame.eye_in == 0u {
        let wy = frame.camera_position.y + fpos.y;
        // Depth under translucent water is the lakebed, and translucent
        // geometry never writes the surface target (native_material.rs:864),
        // so a water pixel is exactly: real depth, no surface record. That is
        // the general identity — it works for a distant lake with no mirror
        // anywhere near (frame.water_plane only exists when the engine's scan
        // finds water AROUND the camera and memo-keeps it; game.rs:1748).
        // What else is surfaceless with depth? Entities and glass — and a
        // moonlit mob in an open valley at night genuinely lies inside the
        // mist band, so wearing the veil there is the honest physics. Caves
        // keep passing the skylight gate because solid cave rock DOES write
        // the surface target; only cave mobs catch mist, at the veil's dark
        // night color, which is invisible on cave dark.
        let on_plane = frame.has_reflection == 1u && abs(wy - frame.water_plane) < 1.0;
        // A pixel within a block of this frame's plane anchors its band on the
        // PLANE, since the depth there is likely the lakebed under it. A solid
        // bridge deck sitting a hand's width above the plane gets anchored too
        // — a sub-block band error, not worth a second pass to exclude.
        let wy_eff = select(wy, frame.water_plane, on_plane);
        if max(fog_line - wy_eff, 0.0) > 0.25 && fdist > 3.0 {
            // Caves inside the overworld pass both gates, and an unlit face
            // has no open air to pool mist over: attenuate by the surface's
            // own skylight (the material stage's set_surface data, the same
            // sky_part shade.wgsl weights sun-shadow by). One conditional
            // load, and only for fog candidates; surfaceless pixels (water)
            // are open sky by definition and read a constant 1.0 (a key on PLANE
            // proximity fails every lake outside the engine's near-camera plane
            // scan — the whole feature dies as "no fog at night").
            let sky_s = surface_at(ctr);
            let sky_w = select(
                smoothstep(0.02, 0.15, clamp(sky_s.data, 0.0, 1.0)),
                1.0, !sky_s.present);
            if sky_w > 0.0 {
                // Grade and fog cool slower (2.0) than stars and shafts arrive
                // (sky and god_rays use 2.4): dusk keeps a warm beat before the silver.
                let sun0 = frame.sun_direction;
                let night0 = clamp(-sun0.y * 2.0, 0.0, 1.0);
                // Height band rides the EFFECTIVE level: over water the lakebed
                // depth would deepen the band by the water's own depth (a 4-deep
                // lake reads 4 blocks below its surface), so the plane sets it.
                let h = 1.0 - exp(-max(fog_line - wy_eff, 0.0) * 0.22);
                let f = (1.0 - exp(-fdist * 0.016 * ground_fog
                                   * (0.35 + 0.65 * night0))) * h;
                // The noise field rides WORLD xz (camera_position + camera-relative
                // fpos, the pack-wide law at material.wgsl's water and puddles): as
                // fpos.xz alone the mist crawls with the player. The drift rides tm
                // (wave_clock[29u]), never frame.time: a lattice translation linear in
                // frame.time teleports ~72 cells at the hourly wrap and re-rolls the
                // whole mist pattern in one frame. Ground fog is neither sky/cloud
                // drift nor entity sway, so no tolerance covers it.
                let n = vnoise((fpos.xz + frame.camera_position.xz) * 0.045
                               + vec2<f32>(wave_clock[29u] * 0.020, -wave_clock[29u] * 0.013));
                // The silver must be EARNED: one shadow-map verdict for this fog
                // point, so mist glowing moonward behind a treeline dims to its
                // leaked fraction instead of shining through the trees. The moon is
                // the night caster, so the verdict and the lobe share a light. Same
                // texel bias and past-edge honesty law as the march in god_rays.wgsl:
                // this verdict sits on a surface, so past the map's square it fades
                // to true shadow (the 0.30 aerial floor belongs to sky rays only).
                // The near-duplicate is forced: shared files compile into every
                // stage, and the sky, vertex, weather and tonemap preludes carry
                // no shadow bindings.
                var moonlit = 0.0;
                // Daytime (night0 == 0) makes the lobe exactly +0.0, so it is
                // skipped rather than added — and the cosine comes from the
                // fdist already in hand instead of a second normalize (0.16.42).
                if night0 > 0.0 {
                    moonlit = pow(max(dot(fpos, frame.moon_direction) / fdist, 0.0), 5.0) * night0;
                }
                if night0 > 0.05 && moonlit > 0.0 && frame.has_shadow == 1u {
                    let texel = max(frame.shadow_center_texel, 0.01);
                    let sp = shadow_position(fpos + frame.light_direction * (texel * 1.5));
                    var lit = textureSampleCompareLevel(shadow_map, shadow_sampler,
                        clamp(sp.xy, vec2<f32>(0.002, 0.002), vec2<f32>(0.998, 0.998)), sp.z);
                    let d = max(abs(fpos.x), abs(fpos.z));
                    let past = smoothstep(1.0, 1.35, d / max(frame.shadow_distance, 1.0));
                    lit = mix(lit, 0.0, past);   // surface past the square: true shadow
                    moonlit *= mix(0.12, 1.0, lit);
                }
                let dens = clamp(f * (0.55 + 0.45 * n) + f * moonlit * 0.55, 0.0, 0.90) * sky_w;
                // VEIL COLOR (owner law): the constant additive blue term is what
                // makes mist legible on ANY surface at night — constant, so even
                // black water has a floor it can lift. NEVER let the sky carry the
                // veil: the sky gradient is bright exactly during the hours the
                // owner forbids fog and near-black at night, so a sky-carried veil
                // is day haze with the fog inverted.
                // Water accommodation is this floor only: a night airglow constant
                // (zero by day via veil_gate) so the veil keeps luminance where the
                // surface beneath it is black. veil_gate rides SUN ELEVATION, not
                // night0: night0's slow ramp dims the whole dusk band with it.
                let veil_gate = 1.0 - smoothstep(-0.20, 0.02, sun0.y);
                c = mix(c, c * 0.75
                           + vec3<f32>(0.016, 0.020, 0.032) * (0.3 + 0.7 * night0)
                           + vec3<f32>(0.055, 0.075, 0.13) * moonlit
                           + veil_gate * vec3<f32>(0.028, 0.036, 0.058), dens);
            }
        }
    }

    // Aerial perspective: sun-tinted atmospheric scattering over distant terrain
    // past 28 blocks so far mountain ridges and forests fade naturally into the sky.
    // Overworld air only: underwater the absorption and the engine's water fog own
    // the distance, and the other dimensions have no sun to scatter.
    if aerial_haze > 0.001 && has_fpos && fdist > 28.0
        && frame.dimension == 0 && frame.eye_in == 0u {
        let ray = fpos / max(fdist, 1e-4);
        let haze_d = fdist - 28.0;
        let haze_k = (0.0018 + 0.0034 * frame.rain) * aerial_haze;
        let haze_a = clamp(1.0 - exp(-haze_d * haze_k), 0.0, 0.58);
        let base_haze = sky_gradient(vec3<f32>(ray.x, max(ray.y, 0.02), ray.z));
        let sun_a = frame.sun_direction;
        let day_a = clamp(sun_a.y * 5.0 + 0.25, 0.0, 1.0);
        let golden_a = (1.0 - smoothstep(0.0, 0.35, abs(sun_a.y))) * day_a;
        let sun_mu = max(dot(ray, sun_a), 0.0);
        let sun_m2 = sun_mu * sun_mu;
        let mie_a = sun_m2 * sun_m2 * day_a * (1.0 - frame.rain * 0.7);
        let sun_tint_a = mix(vec3<f32>(1.0, 0.92, 0.78), vec3<f32>(1.25, 0.68, 0.34), golden_a);
        let aerial_col = base_haze * (0.82 + 0.18 * day_a) + sun_tint_a * mie_a * 0.28;
        c = mix(c, aerial_col, haze_a);
    }

    // NIGHT DREAD, air leg: the void fog. Past ~24 blocks the distance stops
    // being information and dissolves into a cold near-black, deepest at
    // midnight -- what the horror-lighting research keeps rediscovering is
    // that darkness HIDES the threat and the imagination supplies it, so the
    // far ground goes first. The target is darker than the ground fog's veil
    // (that mist carries scattered light and silver; this one eats it) with a
    // 10% residual of the pixel's own light so silhouettes never go wholly
    // flat. Same gates as the other air legs -- overworld, not under water --
    // and the ground fog's own skylight attenuate: an unlit cave face has no
    // open air to void over. The near-duplicate surface read is the pack's
    // forced-duplicate pattern (shared files compile into every stage).
    if night_dread > 0.001 && has_fpos && fdist > 24.0
        && frame.dimension == 0 && frame.eye_in == 0u {
        let night_df = clamp(-frame.sun_direction.y * 2.0, 0.0, 1.0);
        if night_df > 0.0 {
            let sky_s = surface_at(ctr);
            let sky_w = select(
                smoothstep(0.02, 0.15, clamp(sky_s.data, 0.0, 1.0)),
                1.0, !sky_s.present);
            if sky_w > 0.0 {
                let df = night_df * night_dread
                       * (1.0 - exp(-(fdist - 24.0) * 0.020)) * sky_w;
                c = mix(c, vec3<f32>(0.008, 0.011, 0.020) + c * 0.10,
                        clamp(df, 0.0, 0.88));
            }
        }
    }

    if warmth > 0.0 {
        let sun = frame.sun_direction;
        let low = 1.0 - clamp(abs(sun.y) * 2.5, 0.0, 1.0);
        let night = clamp(-sun.y * 2.0, 0.0, 1.0);
        c *= mix(vec3<f32>(1.0), vec3<f32>(1.0, 0.93, 0.82), low * warmth);
        c *= mix(vec3<f32>(1.0), vec3<f32>(0.88, 0.94, 1.06), night * warmth * 0.6);
    }

    let grey = luma(c);
    c = mix(vec3<f32>(grey), c, saturation);

    // Night grade: the moon is cold, the lamp is not. Only the unlit end of the
    // range tips teal; anything already warm (hearth, glowstone, torchlit wall)
    // keeps its colour, which is exactly the contrast a night scene lives on.
    // NIGHT DREAD adds the other half of that law: the unlit end also SINKS,
    // toward a teal-black, so lamplight and ore read as safe pools in a
    // darkening field -- light shows safety, shadow hides the threat. With
    // dread at 0 the mix below is the settled night grade bit for bit.
    if night_grade > 0.0 || night_dread > 0.001 {
        let night = clamp(-frame.sun_direction.y * 2.0, 0.0, 1.0);
        if night > 0.0 {
            let shad = 1.0 - smoothstep(0.015, 0.16, grey);
            if night_grade > 0.0 {
                c = mix(c, c * vec3<f32>(0.74, 0.94, 1.16)
                       + vec3<f32>(0.003, 0.007, 0.012),
                    night * night_grade * shad * 0.5);
            }
            if night_dread > 0.001 {
                c *= 1.0 - night * night_dread * shad * 0.30;
            }
        }
    }

    // Clarity: local contrast by a four-tap high-pass on the raw scene_color cross,
    // scaled by local shade so shadow edges, bloom, fog, and sun shafts never corrupt
    // the detail signal. The guard keeps flat block interiors out of it.
    if clarity > 0.001 {
        let nbr = (cn + cs + cw + ce) * 0.25;
        let detail = raw_c - nbr;
        let neg_taper = mix(1.0, 0.35, smoothstep(0.5, 2.0, luma(nbr)));
        let detail_f = detail * select(vec3<f32>(1.0), vec3<f32>(neg_taper),
                                       detail < vec3<f32>(0.0));
        let peak = max(max(detail_f.r, detail_f.g), detail_f.b);
        let guard = clamp((peak - 0.015) * 8.0, 0.0, 1.0);
        c += detail_f * shade * clarity * guard;
    }

    if vignette {
        let d = length(input.uv - vec2<f32>(0.5));
        let v = smoothstep(0.42, 0.92, d);
        // smoothstep clamps to 0 inside a 0.42-radius ellipse (~55% of the
        // frame), and at v == 0 the body below is the exact identity.
        if v > 0.0 {
            // NIGHT DREAD: the frame closes in at night -- peripheral
            // suppression is the cheapest claustrophobia there is. 0.24 is
            // the settled strength; dread adds up to 0.16 on top at a
            // full-dread midnight, and the cold edge tint stays as it was.
            var night_v = 0.0;
            if night_dread > 0.001 {
                night_v = clamp(-frame.sun_direction.y * 2.0, 0.0, 1.0);
            }
            c *= 1.0 - v * (0.24 + 0.16 * night_v * night_dread);
            // the darkened edge runs a hair cold: reads as lens glass, not as dirt on a screen
            c = mix(c, vec3<f32>(luma(c)) * vec3<f32>(0.90, 0.95, 1.12), v * 0.30);
        }
    }

    // NIGHT DREAD, breath leg: the whole frame dims a few percent on a slow,
    // irregular swell -- two sines at incommensurate rates (22 s and 56 s) so
    // the pattern never settles into a beat the eye can lock onto. The
    // "gradual dimming that makes players question their perception" beat
    // from the horror-lighting literature. It rides tm (wave_clock[29u], the
    // monotonic law): frame.time would teleport the phase at the hourly wrap.
    // By day the outer gate holds and the frame is untouched.
    if night_dread > 0.001 {
        let night_p = clamp(-frame.sun_direction.y * 2.0, 0.0, 1.0);
        if night_p > 0.0 {
            let tm = wave_clock[29u];
            let swell = 0.5 + 0.5 * sin(tm * 0.285)
                      * (0.6 + 0.4 * sin(tm * 0.113 + 1.7));
            c *= 1.0 - 0.045 * night_p * night_dread * clamp(swell, 0.0, 1.0);
        }
    }

    // Film grain: re-rolls at twelve steps a second (a film shutter's cadence, not a
    // television's), weighted into the shadows where real film grain actually lives.
    // NIGHT DREAD scales the amount up to 2.2x at a full-dread midnight: grain is
    // tension and tension lives in the dark, stacked on the shadow weighting that
    // was already there. By day g_amp is exactly 1.0 and the add is unchanged.
    if film_grain > 0.0 {
        let g = unit(h21(u32(ctr.x) ^ (u32(frame.time * 12.0) * 2654435761u), u32(ctr.y) + 0x517C1u));
        var g_amp = 1.0;
        if night_dread > 0.001 {
            g_amp += 1.2 * clamp(-frame.sun_direction.y * 2.0, 0.0, 1.0) * night_dread;
        }
        c += (g - 0.5) * film_grain * 0.018 * g_amp
             * (0.4 + 0.6 * (1.0 - clamp(grey * 1.6, 0.0, 1.0)));
    }
    return vec4<f32>(max(c, vec3<f32>(0.0)), 1.0);
}
