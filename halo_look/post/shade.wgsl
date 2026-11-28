// Shadow and contact shading at HALF the world's resolution, written to a side target the
// composite multiplies in. Both effects are local, so both are gated by distance and their
// reads skipped where they cannot show: the shadow map covers a square of shadow_distance
// half-side, and contact shading reaches 1.2 blocks. Past those, a pixel still pays its
// depth and surface reads and passes through unshaded.
override shadows: bool = true;
override shadow_softness: f32 = 0.0;
override contact_ao: f32 = 0.5;

// One contact-AO ring tap for the hand-unrolled ring (see the call sites): a
// neighbour's depth load and its occlusion contribution. 0.0 is exactly what the
// old loop's skipped branches added (0.16.42).
fn ao_tap(uv: vec2<f32>, ring: vec2<f32>, dsize: vec2<f32>,
          pos: vec3<f32>, normal: vec3<f32>, bearing: vec2<f32>,
          depth: f32, away: f32) -> f32 {
    let suv = uv + bearing * ring;
    // Index-domain clamp, the pack-wide convention: a rail-riding tap reads the
    // edge texel instead of stepping one past the last one (0.16.43).
    let sidx = clamp(vec2<i32>(suv * dsize), vec2<i32>(0, 0), vec2<i32>(dsize) - vec2<i32>(1, 1));
    let sd = textureLoad(scene_depth, sidx, 0);
    // Reverse-Z fast reject: sky (sd == 0) or a background neighbor failing
    // sd >= 0.65*depth (with away > 4) sits at least ~1.4 blocks behind pos —
    // outside Contact AO's 1.2-block radius, so it cannot occlude; skips the
    // 4x4 view_position() unproject. (1.4, not 2.15: the old figure divided by
    // depth wrongly at the boundary; the reject stands on radius 1.2 < 1.4.)
    if sd == 0.0 || (away > 4.0 && sd < depth * 0.65) {
        return 0.0;
    }
    let d = view_position(suv, sd) - pos;
    let dist = length(d);
    if dist <= 0.001 {
        return 0.0;
    }
    return clamp(dot(normal, d / dist) - 0.15, 0.0, 1.0) * clamp(1.0 - dist / 1.2, 0.0, 1.0);
}

fn post(input: PostInput) -> vec4<f32> {
    let depth = depth_at(input.uv);
    if depth == 0.0 {
        return vec4<f32>(1.0, 1.0, 1.0, 400.0);    // the sky is never shaded
    }
    let pos = view_position(input.uv, depth);
    let away = length(pos);
    let lin_dist = min(away, 400.0);
    let ground = max(abs(pos.x), abs(pos.z));
    let shadow_fade = 1.0 - smoothstep(frame.shadow_distance * 0.75, frame.shadow_distance, ground);
    let ao_fade = 1.0 - smoothstep(32.0, 40.0, away);
    let do_shadow = shadows && frame.has_shadow == 1u && shadow_fade > 0.001;
    let do_ao = contact_ao > 0.001 && ao_fade > 0.001;
    if !do_shadow && !do_ao {
        return vec4<f32>(1.0, 1.0, 1.0, lin_dist); // beyond both shadow and AO reach
    }

    // scene_surface is the world's size, so map by uv, not by this target's pixel
    let s = surface_at(vec2<i32>(input.uv * frame.resolution));
    if !s.present {
        return vec4<f32>(1.0, 1.0, 1.0, lin_dist); // an entity, water or glass keeps its own light
    }
    let sky_part = clamp(s.data, 0.0, 1.0);        // the sky light the material stage stored
    var shade = vec3<f32>(1.0);

    // Past the map's square the comparison sampler clamps to its edge and invents shadow,
    // so fade out over the last quarter and skip the reads entirely beyond it.
    if do_shadow {
        let l = frame.light_direction;
        // A shadow attenuates the DIRECT sun, and a face edge-on to the light receives none.
        // Weighting by N.L instead of the sun's elevation is what stops shadow-map error being
        // painted onto block sides when the sun is overhead: those faces have no sun in them to
        // shadow, and they are also edge-on to the shadow camera, where its depth is worst.
        let cos_a = clamp(dot(s.normal, l), 0.0, 1.0);
        // The caster's own elevation rides the strength: a body crossing the
        // horizon dims the shade over its last degrees instead of deleting a
        // frame's worth of it (a hard l.y gate relit a squared-up face in one step).
        let strength = sky_part * cos_a * shadow_fade * clamp(l.y * 20.0, 0.0, 1.0);
        if strength > 0.002 {
            // The Witness's bias law: the normal offset scales with sin(alpha), the offset along
            // the light with tan(alpha) clamped to 2. Both in world blocks, so shadow_position
            // does the projection and we never have to guess the map's depth scale. A constant
            // bias is what let the side faces acne: they need a much larger one than the floor.
            let sin_a = sqrt(max(1.0 - cos_a * cos_a, 0.0));
            let tan_a = min(sin_a / max(cos_a, 1e-3), 2.0);
            let texel = max(frame.shadow_center_texel, 0.01);
            let off_n = texel * (0.5 + 1.5 * sin_a);
            let off_l = texel * (0.5 + 1.5 * tan_a);
            let p = shadow_position(pos + s.normal * off_n + l * off_l);
            // the comparison sampler already filters 2x2; this is one read
            var lit = textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy, p.z);
            if shadow_softness > 0.0 {
                let r = (1.0 + away * 0.02) * shadow_softness / max(frame.shadow_resolution, 1.0);
                lit += textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy + vec2<f32>(r, r * 0.5), p.z);
                lit += textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy + vec2<f32>(-r, r * 0.5), p.z);
                lit += textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy + vec2<f32>(0.0, -r), p.z);
                lit *= 0.25;
            }
            shade *= mix(1.0, mix(0.42, 1.0, lit), strength);

            // light that passed through water or stained glass: reuse `lit` as the solid
            // test instead of reading the solid map a second time
            if lit > 0.5 {
                let trans_lit = textureSampleCompareLevel(shadow_map_translucent, shadow_sampler, p.xy, p.z);
                if trans_lit < 0.5 {
                    let dim = vec2<f32>(textureDimensions(shadow_color));
                    // Same index-domain clamp as ao_tap: the fade band lets p.xy
                    // reach the map's rails (0.16.43).
                    let cidx = clamp(vec2<i32>(p.xy * dim), vec2<i32>(0, 0), vec2<i32>(dim) - vec2<i32>(1, 1));
                    let sc = textureLoad(shadow_color, cidx, 0);
                    shade *= mix(vec3<f32>(1.0), sc.rgb, clamp(sc.a, 0.0, 1.0) * strength);
                }
            }
        }
    }

    // Contact shading is a 1.2-block effect: past about 40 blocks it is sub-pixel, so fade
    // it out and skip its reads on the distant majority of the screen. Six taps; cutting to
    // four buys an unmeasurable 0.001 ms at coarser occlusion.
    if do_ao {
        let dsize = vec2<f32>(textureDimensions(scene_depth));
        let ring = clamp(24.0 / max(away, 0.5), 2.0, 16.0) / dsize;
        // Per-pixel R2 rotation over the 60-degree hexagon symmetry removes fixed
        // spoke banding on smooth slopes while keeping the six literal base bearings.
        let ang = fract(52.9829189 * fract(dot(input.pixel, vec2<f32>(0.7548776662, 0.5698403028)))) * 1.04719755;
        let ca = cos(ang);
        let sa = sin(ang);
        let b0 = vec2<f32>(ca, sa);
        let b1 = vec2<f32>(0.4999999701976776 * ca - 0.866025447845459 * sa,
                           0.4999999701976776 * sa + 0.866025447845459 * ca);
        let b2 = vec2<f32>(-0.5000000596046448 * ca - 0.8660253882408142 * sa,
                           -0.5000000596046448 * sa + 0.8660253882408142 * ca);
        var occ = 0.0;
        occ += ao_tap(input.uv, ring, dsize, pos, s.normal, b0, depth, away);
        occ += ao_tap(input.uv, ring, dsize, pos, s.normal, b1, depth, away);
        occ += ao_tap(input.uv, ring, dsize, pos, s.normal, b2, depth, away);
        occ += ao_tap(input.uv, ring, dsize, pos, s.normal, -b0, depth, away);
        occ += ao_tap(input.uv, ring, dsize, pos, s.normal, -b1, depth, away);
        occ += ao_tap(input.uv, ring, dsize, pos, s.normal, -b2, depth, away);
        shade *= 1.0 - clamp(occ / 6.0, 0.0, 1.0) * contact_ao * 0.65 * ao_fade;
    }

    return vec4<f32>(clamp(shade, vec3<f32>(0.0), vec3<f32>(1.0)), lin_dist);
}
