// The sky along each view ray: reads the precomputed 256x128 HDR Sky-View LUT
// (aurora, moon coronet, airglow, warm sunset scatter, lightning, zenith curve)
// in one bilinear sample, keeping only the razor-sharp midday sun disc and optional
// procedural pinpoint stars at full screen resolution.
override sky_haze: f32 = 1.0;
override stars: f32 = 0.0;

fn sky(input: SkyInput) -> vec4<f32> {
    let d = input.direction;
    let sun = frame.sun_direction;
    let low = 1.0 - clamp(abs(sun.y) * 2.2, 0.0, 1.0);
    let warm = vec3<f32>(1.0, 0.52, 0.26);
    var c = input.color.rgb;

    // Equirectangular lookup into the per-frame 256x128 Sky-View LUT with seamless
    // azimuth wrap via 4-tap bilinear textureLoad (256 KB LUT stays L1/L2-resident).
    let u = atan2(d.z, d.x) * 0.15915494309 + 0.5;
    let v = asin(clamp(d.y, -1.0, 1.0)) * 0.31830988618 + 0.5;
    let fp = vec2<f32>(u * 256.0 - 0.5, clamp(v * 128.0 - 0.5, 0.0, 127.0));
    let x0 = i32(floor(fp.x));
    let y0 = i32(floor(fp.y));
    let fx = fp.x - f32(x0);
    let fy = fp.y - f32(y0);
    let ix0 = x0 & 255;
    let ix1 = (x0 + 1) & 255;
    let iy0 = clamp(y0, 0, 127);
    let iy1 = min(iy0 + 1, 127);
    let t00 = textureLoad(sky_lut, vec2<i32>(ix0, iy0), 0);
    let t10 = textureLoad(sky_lut, vec2<i32>(ix1, iy0), 0);
    let t01 = textureLoad(sky_lut, vec2<i32>(ix0, iy1), 0);
    let t11 = textureLoad(sky_lut, vec2<i32>(ix1, iy1), 0);
    let lut = mix(mix(t00, t10, fx), mix(t01, t11, fx), fy);

    if low > 0.0 {
        let hb = 1.0 - clamp(abs(d.y), 0.0, 1.0);
        c = mix(c, c * warm + warm * 0.05, hb * hb * hb * low * 0.55 * sky_haze);
    }

    // Crisp full-resolution midday sun disc Mie lobe (skipped on ~85% of sky).
    let dsun = max(dot(d, sun), 0.0);
    if dsun > 0.5 && low < 1.0 {
        let ds2 = dsun * dsun;
        let ds4 = ds2 * ds2;
        let ds8 = ds4 * ds4;
        let ds16 = ds8 * ds8;
        let ds32 = ds16 * ds16;
        c += vec3<f32>(0.9, 0.95, 1.0) * (ds32 * ds16 * ds8 * ds4) * (1.0 - low) * 0.05 * sky_haze;
    }

    // Zenith tint weight precomputed in lut.a, then rain desaturation, then additive LUT radiance.
    c = mix(c, c * vec3<f32>(0.86, 0.93, 1.06), lut.a);
    c = mix(c, vec3<f32>(luma(c)) * vec3<f32>(0.95, 0.97, 1.0), frame.rain * 0.45);
    c += lut.rgb;

    // Optional procedural stars (off by default: Horizon rotates its own star dome).
    if stars > 0.0 {
        let night = clamp(-sun.y * 2.4, 0.0, 1.0);
        let clear = night * (1.0 - frame.rain * 0.92);
        if clear > 0.003 {
            let cell = floor(d * 240.0);
            let cu = vec3<u32>(vec3<i32>(cell));
            let hs = unit(h31(cu));
            if hs > 0.9972 {
                let mag = (hs - 0.9972) * (1.0 / 0.0028);
                let brt = 0.72 + 0.28 * unit(h31(cu + 11u));
                let tint = mix(vec3<f32>(0.82, 0.88, 1.0), vec3<f32>(1.0, 0.82, 0.62), unit(h31(cu + 5u)));
                c += tint * pow(mag, 1.6) * brt * clear * stars * 0.55;
            }
            let hb = 1.0 - clamp(abs(dot(d, normalize(vec3<f32>(0.42, 0.55, -0.66)))), 0.0, 1.0);
            let band = hb * hb * hb;
            if band > 0.01 {
                let dust = 0.5 * (vnoise(vec2<f32>(d.x * 6.0, d.y * 7.0))
                                + vnoise(vec2<f32>(d.z * 6.0, d.y * 7.0 + 3.0)));
                c += vec3<f32>(0.52, 0.58, 0.85) * band * (0.3 + 0.7 * dust) * clear * stars * 0.06;
            }
        }
    }

    return vec4<f32>(max(c, vec3<f32>(0.0)), input.color.a);
}
