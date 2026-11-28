// Filmic tone curves: Narkowicz 2015 ACES (default) or Minimal AgX (Troy Sobotka /
// Blender 4.0). Declaring [tonemap] hands the curve to the pack: without it Horizon
// clips SDR at white. Linear display light out, 0..frame.headroom.
override tonemap_curve: u32 = 0u;

const AGX_INSET = mat3x3<f32>(
    vec3<f32>(0.842479062253094, 0.0423282422610123, 0.0423756549057051),
    vec3<f32>(0.0784335999999992, 0.878468636469772, 0.0784336),
    vec3<f32>(0.0792237451477643, 0.0791661274605434, 0.879142973793104)
);

const AGX_OUTSET = mat3x3<f32>(
    vec3<f32>(1.19687900512017, -0.0528968517574562, -0.0529716355144438),
    vec3<f32>(-0.0980208811401368, 1.15190312990417, -0.0980434501171241),
    vec3<f32>(-0.0990297440797205, -0.0989611768448433, 1.15107367264116)
);

fn aces(x: vec3<f32>) -> vec3<f32> {
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn agx(x: vec3<f32>) -> vec3<f32> {
    var v = AGX_INSET * x;
    v = clamp(log2(max(v, vec3<f32>(1e-10))), vec3<f32>(-12.47393), vec3<f32>(4.026069));
    v = (v + vec3<f32>(12.47393)) * (1.0 / 16.5);
    let x2 = v * v;
    let x4 = x2 * x2;
    v = 15.5 * x4 * x2 - 40.14 * x4 * v + 31.96 * x4
        - 6.868 * x2 * v + 0.4298 * x2 + 0.1191 * v - vec3<f32>(0.00232);
    v = clamp(AGX_OUTSET * v, vec3<f32>(0.0), vec3<f32>(1.0));
    return pow(v, vec3<f32>(2.2));
}

fn tonemap(input: TonemapInput) -> vec3<f32> {
    // Linear light in, 1.0 at paper white. SDR (headroom 1) gets the plain curve; an HDR
    // output works the same curve in units of its peak so the shoulder reaches the display.
    let h = max(frame.headroom, 1.0);
    let lin = max(input.color, vec3<f32>(0.0));
    if tonemap_curve == 1u {
        return agx(lin * (2.1 / h)) * h;
    }
    return aces(lin * (1.45 / h)) * h;
}
