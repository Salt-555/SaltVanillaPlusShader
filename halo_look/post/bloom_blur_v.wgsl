// Separable bloom blur, vertical leg: finishes the 5-tap bilinear product kernel
// started by post/bloom_blur.wgsl. Shafts stay in rays_hist so composite can upsample
// them with a depth-guided bilateral filter instead of sharing bloom's soft bleed.
override bloom: f32 = 0.4;

fn post(input: PostInput) -> vec4<f32> {
    if bloom <= 0.0 {
        return vec4<f32>(0.0, 0.0, 0.0, 1.0);
    }
    let px = 1.0 / (frame.resolution * 0.25);
    var sum = textureSampleLevel(glow_h, linear_sampler,
                                 input.uv + vec2<f32>(0.0, px.y * -2.34972668), 0.0).rgb * 0.14780058;
    sum += textureSampleLevel(glow_h, linear_sampler,
                              input.uv + vec2<f32>(0.0, px.y * -1.0), 0.0).rgb * 0.19842221;
    sum += textureSampleLevel(glow_h, linear_sampler, input.uv, 0.0).rgb * 0.30755442;
    sum += textureSampleLevel(glow_h, linear_sampler,
                              input.uv + vec2<f32>(0.0, px.y * 1.0), 0.0).rgb * 0.19842221;
    sum += textureSampleLevel(glow_h, linear_sampler,
                              input.uv + vec2<f32>(0.0, px.y * 2.34972668), 0.0).rgb * 0.14780058;
    return vec4<f32>(sum, 1.0);
}
