// Atmospheric rain and snow streaks: replaces vanilla's flat unlit precipitation
// with sky-tinted, moon/sun-backlit, and torch-warmed rain and snow.
fn weather(input: WeatherInput) -> vec4<f32> {
    if input.color.a <= 0.004 {
        return vec4<f32>(0.0);
    }
    let dist = length(input.position);
    let dir = input.position / max(dist, 1e-4);

    // Sky-lit base: cool storm slate by day, subtle moonlit silver by night.
    let sun_up = clamp(frame.sun_direction.y * 5.0 + 0.15, 0.0, 1.0);
    let moon_up = clamp(frame.moon_direction.y * 4.0, 0.0, 1.0) * (1.0 - sun_up);
    let day_tint = mix(frame.fog_color, frame.sky_color, 0.35) * (0.45 + 0.35 * sun_up);
    let night_tint = vec3<f32>(0.09, 0.13, 0.22) * (0.35 + 0.65 * moon_up);

    // Forward scatter around sun or moon gives backlit rain/snow a soft silver rim.
    let sun_fwd = pow(max(dot(dir, frame.sun_direction), 0.0), 6.0) * sun_up;
    let moon_fwd = pow(max(dot(dir, frame.moon_direction), 0.0), 6.0) * moon_up;
    let rim = vec3<f32>(0.95, 0.90, 0.80) * sun_fwd * 0.45
            + vec3<f32>(0.45, 0.58, 0.85) * moon_fwd * 0.35;

    // Warm local block light: rain and snow passing near torches/lanterns glow amber.
    let blk = input.light.x * input.light.x;
    let lamp = vec3<f32>(1.0, 0.72, 0.40) * blk * 1.35;

    // Lightning: the pack's own procedural strike waveform (common.wgsl), the
    // SAME function and frame.time the sky LUT draws with, so during a storm the
    // curtain brightens with the cloud shell's strikes. (The shell also gates on
    // the storm option and rain, the curtain on frame.thunder — in ordinary rain
    // the shell can flash where the curtain sits; pre-existing, documented.)
    // frame.thunder alone is the slow storm-intensity ramp — a constant lift,
    // not a flash (0.17.22 review).
    let strike = clamp(lightning(frame.time) * frame.thunder, 0.0, 1.5);
    let flash = vec3<f32>(0.65, 0.78, 1.0) * (frame.thunder * 0.03 + strike * 0.22);

    let sky_l = input.light.y;
    var col = (day_tint + night_tint + rim + flash) * sky_l + lamp;
    // Snow carries more diffuse albedo; rain is leaner and more specular/translucent.
    let base_luma = max(luma(input.color.rgb), 0.25);
    if input.snow {
        col = col * (0.85 + 0.45 * base_luma);
    } else {
        col = col * (0.55 + 0.55 * base_luma);
    }

    // Soften streaks right against the camera lens and trim rain opacity so it reads
    // as translucent atmospheric sheets instead of opaque bars.
    let near_fade = smoothstep(0.6, 2.8, dist);
    let alpha_scale = select(0.58, 0.85, input.snow);
    let alpha = clamp(input.color.a * alpha_scale * near_fade, 0.0, 1.0);
    return vec4<f32>(col, alpha);
}
