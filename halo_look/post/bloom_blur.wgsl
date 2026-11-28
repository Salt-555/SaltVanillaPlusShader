// Separable bloom blur, horizontal leg: 7-tap footprint folded to 5 hardware-bilinear
// fetches (vertical leg: post/bloom_blur_v.wgsl). Pairing (-3,-2) and (+2,+3) at
// sub-texel offset +/-2.34972668 reproduces the 1/(1 + i*i*0.55) weights with 28.6%
// fewer texture reads and pre-normalized weights (no per-pixel divide).
override bloom: f32 = 0.4;

fn post(input: PostInput) -> vec4<f32> {
    if bloom <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let px = 1.0 / (frame.resolution * 0.25);
    var sum = textureSampleLevel(glow_buf, linear_sampler,
                                 input.uv + vec2<f32>(px.x * -2.34972668, 0.0), 0.0).rgb * 0.14780058;
    sum += textureSampleLevel(glow_buf, linear_sampler,
                              input.uv + vec2<f32>(px.x * -1.0, 0.0), 0.0).rgb * 0.19842221;
    sum += textureSampleLevel(glow_buf, linear_sampler, input.uv, 0.0).rgb * 0.30755442;
    sum += textureSampleLevel(glow_buf, linear_sampler,
                              input.uv + vec2<f32>(px.x * 1.0, 0.0), 0.0).rgb * 0.19842221;
    sum += textureSampleLevel(glow_buf, linear_sampler,
                              input.uv + vec2<f32>(px.x * 2.34972668, 0.0), 0.0).rgb * 0.14780058;
    return vec4<f32>(sum, 1.0);
}
