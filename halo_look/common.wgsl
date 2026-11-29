// Shared by every stage of Halo Look. Linear light throughout: 1.0 is vanilla's white.
// No bindings and no entry points here; the prelude declares the stage's resources.

fn luma(c: vec3<f32>) -> f32 {
    return dot(c, frame.luminance);
}


// The shaft passes' forward-scatter constant, folded: k, its Schlick floor
// ((1-k)/(1+k))^3 and the renormalization 1/(1-floor_) as literals, shared by
// post/god_rays.wgsl and post/rays_accum.wgsl so the history's mirror of the
// march's bail can never drift. glow = w^3 * LOBE_C1 - LOBE_C0 for
// w = (1-k)/max(1-k*mu, 0.02); the floor subtraction that closes the lobe clean
// at mu = -1 is documented at its first use in the march.
const LOBE_K: f32 = 0.68;
const LOBE_C1: f32 = 1.0069587230682373;
const LOBE_C0: f32 = 0.00695878965780139;

// Shared volumetric forward-scatter phase: base Schlick lobe (exact 0 at mu = -1)
// plus a tight Mie corona / silver-lining band near mu = 1. Shared by god_rays.wgsl
// and rays_accum.wgsl so the history pass's angular bail can never drift.
fn shaft_glow(mu: f32) -> f32 {
    let lw = 0.32 / max(1.0 - LOBE_K * mu, 0.02);
    let base = (lw * lw * lw) * LOBE_C1 - LOBE_C0;
    let m = max(mu, 0.0);
    let m2 = m * m;
    let m4 = m2 * m2;
    let m8 = m4 * m4;
    let m16 = m8 * m8;
    let m32 = m16 * m16;
    return base + m32 * 0.45 + m8 * 0.12;
}

// The shaft history's blend weight: pow(0.78, dt*60) == exp2(dt * KEEP_K), the
// dt-normalized 22%-fresh-per-60fps-frame keep (same time constant at any frame
// rate); the constant is 60*log2(0.78) in f32.
const KEEP_K: f32 = -21.507238388061523;

// Schlick's Fresnel, the share of light a surface mirrors at a grazing angle.
fn fresnel_schlick(cos_t: f32, f0: f32) -> f32 {
    let m = clamp(1.0 - cos_t, 0.0, 1.0);
    let m2 = m * m;
    return f0 + (1.0 - f0) * m2 * m2 * m;
}

// Largest component of a vector (a vec3's "any strength").
fn max3(v: vec3<f32>) -> f32 { return max(v.x, max(v.y, v.z)); }

// GGX / Trowbridge-Reitz microfacet specular (D * V * NdotL), Karis-style
// height-correlated approximation with a tuned 0.25 gain and a hard cap at 8 —
// a game-tuned lobe, not a strict energy normalization (single-scatter GGX loses
// energy at high roughness; the gain compensates near the mirror end). Long
// highlight tails without a pow().
// Perceptual smoothness (LabPBR r, 0..1) maps to rough = (1 - s)^2, a2 = rough^2.
fn shine(n: vec3<f32>, l: vec3<f32>, v: vec3<f32>, smoothness: f32) -> f32 {
    let ndl = max(dot(n, l), 0.0);
    if ndl <= 0.0 {
        return 0.0;
    }
    let ndv = max(dot(n, v), 1e-4);
    let h = normalize(l + v);
    let ndh = max(dot(n, h), 0.0);
    let rough = max((1.0 - smoothness) * (1.0 - smoothness), 0.025);
    let a2 = rough * rough;
    let d_den = ndh * ndh * (a2 - 1.0) + 1.0;
    let d = a2 / max(3.14159265 * d_den * d_den, 1e-5);
    // Fast height-correlated Smith-GGX visibility (Hammon 2017 / Filament).
    let vis = 0.5 / max(mix(2.0 * ndl * ndv, ndl + ndv, rough), 1e-4);
    return min(d * vis * ndl * 0.25, 8.0);
}

// A normal map's tangent-space normal into world axes.
fn mapped_normal(n: vec3<f32>, tangent: vec4<f32>, nm: vec4<f32>) -> vec3<f32> {
    let t = normalize(tangent.xyz);
    let b = cross(n, t) * tangent.w;
    // LabPBR: rg carry the normal (green along `b`, down the texture, matching
    // the engine's tangent frame); blue is ambient occlusion and alpha is the
    // height, so z is RECONSTRUCTED, never read off blue. Reading blue as z
    // tilted occluded texels' normals toward the tangent plane.
    let xy = nm.xy * 2.0 - 1.0;
    let tn = vec3<f32>(xy.x, xy.y, max(sqrt(max(1.0 - dot(xy, xy), 0.0)), 0.05));
    return normalize(t * tn.x + b * tn.y + n * tn.z);
}

// Camera-relative world position of a screen point at a reversed depth. The post prelude
// gives this as view_position; material does not, so it is rebuilt from the same matrices.
fn world_at(uv: vec2<f32>, depth: f32) -> vec3<f32> {
    let clip = vec4<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, depth, 1.0);
    let v = frame.projection_inverse * clip;
    return (frame.view_inverse * vec4<f32>(v.xyz / v.w, 0.0)).xyz;
}

// The sky along a reflected ray: horizon colour to zenith, for water with no mirror bound.
fn sky_gradient(r: vec3<f32>) -> vec3<f32> {
    return mix(frame.fog_color, frame.sky_color, pow(clamp(r.y, 0.0, 1.0), 0.5));
}

// Value noise on an integer lattice with a bit-mixing hash. Exact u32 arithmetic, so it is
// stable at any world coordinate: the fract(sin(x)*43758.5453) family loses precision once
// its argument reaches a few thousand radians, which at a few hundred blocks out re-rolls
// the pattern on every camera move. u32 multiply wraps by definition in WGSL, and a negative
// i32 cast to u32 is two's complement, so the lattice is deterministic in every direction.
// One seed multiply-pair is shared by the four lattice corners: in this wrapping ring the
// x+1 and y+1 corners' seeds are the base plus the two constants, which is exact, and the
// pack's hottest shared helper stops paying four multiply-pairs for one (0.16.42).
fn hash2_tail(n: u32) -> f32 {
    var h = (n ^ (n >> 13u)) * 1274126177u;
    h = h ^ (h >> 16u);
    return f32(h) * (1.0 / 4294967295.0);
}

// Smooth aperiodic noise, 0..1. Four hashes and a smoothstep interpolation, no trig.
fn vnoise(p: vec2<f32>) -> f32 {
    let i = vec2<i32>(floor(p));
    let f = p - vec2<f32>(i);
    let u = f * f * (3.0 - 2.0 * f);
    let n = u32(i.x) * 374761393u + u32(i.y) * 668265263u;
    let a = hash2_tail(n);
    let b = hash2_tail(n + 374761393u);
    let c = hash2_tail(n + 668265263u);
    let d = hash2_tail(n + 1043026656u);   // 374761393 + 668265263
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Quintic value noise that carries its own derivatives: returns
// vec4(h - 0.5, dh/du, dh/dv, Laplacian) off the SAME four corner hashes vnoise
// uses. The kernel is the quintic smootherstep (u''=0 at cell bounds), NOT
// vnoise's smoothstep, because the Laplacian of a C1-interpolated lattice has a
// sawtooth second derivative that steps at every cell edge — curvature-carried
// foam would draw the grid. Quintic keeps the Laplacian C0 across bounds.
// Analytic, exact to the interpolant: no finite differences anywhere.
// .w = d2/dx2 of the lattice surface; d2/dz2 arrives through lz. The SPLIT is the
// extra degree of freedom the anisotropic octaves need — each reweights the axes
// by its own squeeze squared before summing; an isotropic octave just adds them,
// which is exactly the old single Laplacian.
fn vgrad(p: vec2<f32>, lz: ptr<function, f32>) -> vec4<f32> {
    let i = vec2<i32>(floor(p));
    let fx = p.x - f32(i.x);
    let fz = p.y - f32(i.y);
    let U = fx * fx * fx * (fx * (fx * 6.0 - 15.0) + 10.0);
    let Up = 30.0 * fx * fx * (1.0 - 2.0 * fx + fx * fx);
    let Upp = 60.0 * fx * (1.0 - fx) * (1.0 - 2.0 * fx);
    let V = fz * fz * fz * (fz * (fz * 6.0 - 15.0) + 10.0);
    let Vp = 30.0 * fz * fz * (1.0 - 2.0 * fz + fz * fz);
    let Vpp = 60.0 * fz * (1.0 - fz) * (1.0 - 2.0 * fz);
    let n = u32(i.x) * 374761393u + u32(i.y) * 668265263u;
    let a = hash2_tail(n);
    let b = hash2_tail(n + 374761393u);
    let c = hash2_tail(n + 668265263u);
    let d = hash2_tail(n + 1043026656u);   // 374761393 + 668265263
    let ab = b - a;
    let k = a - b - c + d;
    let h = a + ab * U + (c - a) * V + k * U * V;
    let lxx = (ab + k * V) * Upp;
    *lz = ((c - a) + k * U) * Vpp;
    return vec4<f32>(h - 0.5, (ab + k * V) * Up, ((c - a) + k * U) * Vp, lxx);
}

// The wave clock's tables (pre/wave_clock.wgsl is their only reader): the
// octave sea's dispersion rates, and its life/breathing families, folded once a
// frame into the wave_clock buffer the material stage reads by slot. The octave
// geometry itself — wavenumber cascade, bearings, amplitudes — lives in
// material.wgsl beside the field that uses it.
// Travel rates, rad/s, array order (swell, chop, mid): deep-water dispersion
// with the anisotropic squeeze folded in — omega = sqrt(g k)/sqrt(S2), g = 1.74
// blocks/s^2, k = {0.140, 0.917, 0.420}. The /sqrt(S2) (0.17.57 wave review) is
// what makes the lattice travel so CRESTS advance along the bearing at the
// celerity of their own squeeze-made wavelength, sqrt(g*lambda/2pi) with
// lambda = 2 pi S2/k: plain sqrt(g k) pattern-moved every octave sqrt(S2) too
// fast and the swell overtook the chop faster than physics allows. Never-walk-
// backwards margins verified with the new (lower) omegas: 13x or better (swell
// worst at 12.99x, chop 18.1x, mid 14.8x, with the ±25% age modulation included).
// A lattice of spacing 1/omega_x advances one cell per 2 pi/omega radians of travel,
// so the material stage converts these to lattice cells with INV_TAU.
var<private> WF_OMEGA : array<f32, 3> = array<f32, 3>(
    0.4203879237174988, 1.1718603372573853,
    0.7661544680595398);
// Breathing rates, rad/s (periods ~36-65 s, pairwise irrational). Pure travel reads
// as a conveyor; this superposes a surge-ease-surge on every octave's scroll and no
// two octaves breathe together. Flow never stalls or reverses: the sway's slope
// stays well under each octave's own scroll rate.
var<private> WF_PULSE : array<f32, 3> = array<f32, 3>(
    0.161, 0.119,
    0.137);
// Breathing amplitude, lattice cells of slide. Tuned per octave so
// SWAYP * PULSE stays under that octave's scroll rate (cells/s = OMEGA x INV_TAU):
// the pattern surges and eases along its bearing and never walks backwards.
var<private> WF_SWAYP : array<f32, 3> = array<f32, 3>(
    0.024, 0.065,
    0.045);
var<private> WF_LIFER : array<f32, 3> = array<f32, 3>(
    0.019, 0.027303658,
    0.02317);
var<private> WF_LIFEP : array<f32, 3> = array<f32, 3>(
    0.0, 2.39996,
    4.79992);

// Domain warp and live wind heading, shared by the swell and the ripple textures so
// both wander under the same hand. `bend` is fed the crest-wander slider (wave_bend).
fn wave_warp(q0: vec2<f32>, t: f32, bend: f32, hd: vec2<f32>) -> vec2<f32> {
    // (0.17.57) the warp field sails DOWN the live wind (hd = (cos,sin) of
    // wind_heading), not along a fixed world bearing — gust geometry points
    // with the weather. |drift| kept near the old vector's magnitude.
    let wx = vnoise(q0 * 0.016 + hd * (t * 0.024)) - 0.5;
    let wy = vnoise(q0 * 0.016 + vec2<f32>(31.7, 17.3) - hd * (t * 0.020)) - 0.5;
    return vec2<f32>(wx, wy) * bend * 3.0;
}

fn wind_heading(q0: vec2<f32>, t: f32) -> f32 {
    // Center bearing in world xz (+x east, +z south): this one number sets which way
    // the whole sea runs — swell fan, chop drift, boil advection, everything.
    // 0.523+pi, not 0.523: field checks at 4K showed the plain east-southeast run
    // reads backwards off the shore. Settled decision — do not re-flip it.
    return 0.523 + 3.14159 + 1.1 * (vnoise(q0 * 0.0043 + vec2<f32>(t * 0.0062, -t * 0.0041)) - 0.5);
}

// Integer hashes for the sky and for things that re-roll in time. They never seed a
// world-scale pattern on water (a cheap re-rolling hash tiles there, the pack's standing
// rule); for sky cells and time draws they are exact, cheap, and period-free.
// The avalanche tail both integer hashes share.
fn avalanche(x: u32) -> u32 {
    var h = (x ^ (x >> 16u)) * 2246822519u;
    h = (h ^ (h >> 13u)) * 3266648917u;
    return h ^ (h >> 16u);
}

fn h31(v: vec3<u32>) -> u32 {
    return avalanche(v.x * 19349663u + v.y * 96925573u + v.z * 14163547u);
}

fn h21(x: u32, y: u32) -> u32 {
    return avalanche(x * 19349663u + y * 96925573u);
}

fn unit(u: u32) -> f32 { return f32(u >> 8u) * (1.0 / 16777216.0); }

// Unit world direction of a pixel's view ray: the engine's own view_position
// recipe at the far plane (this engine's depth is reversed, so NDC z 0 is far),
// full matrix product — stays true however view bob or roll ride the projection.
// Shared by the shaft march and its history accumulator; reads only frame
// uniforms, so it compiles in every stage.
fn ray_dir(uv: vec2<f32>) -> vec3<f32> {
    let x_ndc = uv.x * 2.0 - 1.0;
    let y_ndc = 1.0 - uv.y * 2.0;
    let v = frame.projection_inverse * vec4<f32>(x_ndc, y_ndc, 0.0, 1.0);
    return normalize((frame.view_inverse * vec4<f32>(v.xyz / v.w, 0.0)).xyz);
}

// One storm's lightning: seven-second windows, each drawing its own lottery; an event is
// a two-stroke flicker - instant rise and ring-down, a second stroke about two beats late.
// The only input is frame.time, so every patch of sky brightens in the same instant —
// the trick to reading as weather instead of as an effect. The ground half of a storm
// is the engine's own bolt flash; the pack's lightning stays sky-shell only.
fn lightning(t: f32) -> f32 {
    let bin = floor(t * (1.0 / 7.0));
    let draw = unit(h21(u32(bin), 0xA17A1u));
    if draw < 0.42 {
        return 0.0;
    }
    let lt = t - bin * 7.0 - draw * 5.2;
    if lt < 0.0 || lt > 1.8 {
        return 0.0;
    }
    var f = exp(-lt * 5.5) * (0.55 + 0.45 * cos(lt * 21.0) * exp(-lt * 2.0));
    if lt > 0.55 {
        f += 0.6 * exp(-(lt - 0.55) * 7.0);
    }
    return clamp(f, 0.0, 1.5);
}

