// Precomputed 256x128 equirectangular HDR Sky-View LUT (Frostbite/UE5 pattern):
// evaluates warm low-sun scatter, aurora curtains, 5-lobe moon coronet, horizon
// airglow, cloud lightning, and zenith pow() once per frame (32K threads) instead
// of per 4K pixel (8.3M fragments).
//   rgb = additive sky radiance for ray direction d
//   a   = zenith tint weight pow(max(d.y, 0), 0.6) * 0.35 * sky_haze
override sky_haze: f32 = 1.0;
override aurora: f32 = 0.8;
override storm: f32 = 1.0;
override moon_halo: f32 = 1.0;

fn compute(input: ComputeInput) {
    if !input.in_bounds {
        return;
    }
    let uv = (vec2<f32>(input.cell.xy) + vec2<f32>(0.5)) / vec2<f32>(256.0, 128.0);
    let az = (uv.x - 0.5) * 6.28318530718;
    let elev = (uv.y - 0.5) * 3.14159265359;
    let ce = cos(elev);
    let d = vec3<f32>(ce * cos(az), sin(elev), ce * sin(az));

    let sun = frame.sun_direction;
    let low = 1.0 - clamp(abs(sun.y) * 2.2, 0.0, 1.0);
    let warm = vec3<f32>(1.0, 0.52, 0.26);
    var add_c = vec3<f32>(0.0);

    if low > 0.0 {
        let dsun = max(dot(d, sun), 0.0);
        let ds2 = dsun * dsun;
        let ds4 = ds2 * ds2;
        let ds8 = ds4 * ds4;
        let ds16 = ds8 * ds8;
        add_c += warm * ds4 * low * 0.22 * sky_haze;
        add_c += warm * (ds16 * ds8) * low * 0.06 * sky_haze;
    }

    let night = clamp(-sun.y * 2.4, 0.0, 1.0);
    let clear = night * (1.0 - frame.rain * 0.92);
    if clear > 0.003 {
        if aurora > 0.0 {
            let height = smoothstep(0.015, 0.14, d.y) * smoothstep(0.72, 0.26, d.y);
            if height > 0.0 {
                let dz = az / 1.1;
                let wide = exp(-dz * dz);
                let fold = 0.5 * (vnoise(vec2<f32>(az * 7.0 + frame.time * 0.040, d.y * 3.2 - frame.time * 0.012))
                                + vnoise(vec2<f32>(az * 2.3 - frame.time * 0.017, d.y * 6.4)));
                let glow = wide * height * smoothstep(0.30, 0.92, fold) * clear * aurora;
                add_c += mix(vec3<f32>(0.16, 1.0, 0.42), vec3<f32>(0.58, 0.32, 1.0),
                             clamp((d.y - 0.10) / 0.38, 0.0, 1.0)) * glow * 0.4;
            }
        }
        if moon_halo > 0.0 {
            let md = max(dot(d, frame.moon_direction), 0.0);
            if md > 0.0 {
                let m2 = md * md;
                let m4 = m2 * m2;
                let m12 = m4 * m4 * m4;
                let lm = log2(md);
                add_c += vec3<f32>(0.72, 0.80, 1.0)
                       * (exp2(lm * 140.0) * 0.30 + exp2(lm * 30.0) * 0.020
                          + m12 * 0.028 + (m4 * md) * 0.024
                          + m2 * 0.014) * clear * moon_halo;
            }
            if abs(d.y) < 0.16 {
                let e = d.y / 0.055;
                let ag = exp(-e * e) * (0.55 + 0.45 * vnoise(d.xz * 2.5
                                        + vec2<f32>(0.0, frame.time * 0.004)));
                add_c += vec3<f32>(0.42, 0.72, 0.58) * ag * 0.030 * clear * moon_halo;
            }
        }
    }
    if frame.rain > 0.01 && storm > 0.0 {
        let flash = lightning(frame.time) * frame.rain * storm;
        add_c += vec3<f32>(0.68, 0.74, 1.0) * flash * (0.32 + 0.5 * night) * 0.5;
    }

    let zenith_w = select(0.0, pow(min(d.y, 1.0), 0.6) * 0.35 * sky_haze, d.y > 0.0);
    textureStore(sky_lut, vec2<i32>(input.cell.xy), vec4<f32>(add_c, zenith_w));
}
