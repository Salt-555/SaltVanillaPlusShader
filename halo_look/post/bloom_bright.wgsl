// The bloom's bright pass: four-tap downsample and a normalised soft knee at white.
override bloom: f32 = 0.4;

fn post(input: PostInput) -> vec4<f32> {
    if bloom <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let px = 1.0 / frame.resolution;
    var c = textureSampleLevel(scene_color, linear_sampler, input.uv + vec2<f32>(-1.0, -1.0) * px, 0.0).rgb;
    c += textureSampleLevel(scene_color, linear_sampler, input.uv + vec2<f32>(1.0, -1.0) * px, 0.0).rgb;
    c += textureSampleLevel(scene_color, linear_sampler, input.uv + vec2<f32>(-1.0, 1.0) * px, 0.0).rgb;
    c += textureSampleLevel(scene_color, linear_sampler, input.uv + vec2<f32>(1.0, 1.0) * px, 0.0).rgb;
    c *= 0.25;
    // Starve the blur of non-finite fragments. Precedent: Bevy #26335 - "I
    // would frequently have white flashes ... NaN pixels propagated by Bloom,
    // ... nearly invisible without bloom on" on grazing-view normals; UE 5.3
    // fixed the same class by filtering the bloom input. A range band per
    // channel, not a sum (cancelling signs cannot slip through) and not a
    // finiteness call (removed from WGSL, gpuweb#2270): NaN fails every
    // comparison, so the band is what remains portable.
    if !(c.r >= 0.0 && c.r <= 100000.0 && c.g >= 0.0 && c.g <= 100000.0 &&
         c.b >= 0.0 && c.b <= 100000.0) {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    // Ceiling, 0.17.73, the owner's battery bit: bloom OFF made the knife-edge
    // flashes vanish - the carrier is this blur, exactly the Bevy #26335
    // shape. The surviving hot pixels are FINITE (they sailed through the
    // band above), so the band alone is not the fix: nothing in this world
    // legitimately renders above ~20 per channel (a lantern reads low
    // single-digit), yet a grazing crossing pixel can arrive in the
    // hundreds-to-tens-of-thousands. Scale anything over the ceiling to it:
    // real sources are untouched, pathological pixels starve, whatever made
    // them gets named by its own future evidence.
    let hot = max(c.r, max(c.g, c.b));
    c *= select(1.0, 24.0 / hot, hot > 24.0);
    let l = luma(c);
    let knee = 1.0;
    let soft = clamp(l - knee + 0.5, 0.0, 1.0);
    let w = max(l - knee, soft * soft * 0.5) / max(l, 1e-4);
    if w <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let sky = select(1.0, 0.3, depth_at(input.uv) == 0.0);
    return vec4<f32>(c * w * bloom * sky, 1.0);
}
