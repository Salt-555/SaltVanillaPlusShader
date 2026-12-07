// The wave clock: one invocation per frame folds every frame-constant term of the water
// spectrum out of the fragment hot seat. Twenty-two quarter-throughput transcendentals per
// water pixel were re-deriving sin(t*a+b) of the SAME t every fragment; here it is once.
// The buffer (manifest [[resource]] wave_clock, 30 f32 slots) is read by [material] reads;
// material.wgsl's wave_field and the ripple scroll consume it by literal slot:
//   0..2   ENV[i]      (three octaves live at 0.17.55; slots 3..6/10..13/17..20 idle)     = 0.65 + 0.35 * sin(tm*WF_LIFER[i] + WF_LIFEP[i])   (life envelope)
//   7..13  TRAVEL[i]  = tm*WF_OMEGA[i] + wave-age integral (0.17.57: rate breathes
//                      ±25% with the life envelope; never negative) (deep-water
//                      travel, rad; the octave field consumes it as lattice cells:
//                      x INV_TAU in material.wgsl)
//   14..20 SWAYED[i]  = WF_SWAYP[i] * sin(tm*WF_PULSE[i] + WF_LIFEP[i])   (breathing
//                      sway, in lattice cells — the octave field consumes it raw)
//   21..24 SCROLL     = the four ripple drift sums (oa1, oa2, ob1, ob2)
//   25..28 LINEAR     = the four ripple net-drift UV terms; retimed 0.17.57 to the
//                      crest celerity of the octave each layer rides (chop->A,
//                      mid->B), tile scales folded in. Shared with caustics/foam lace.
//   29     CLOCK      = tm, the monotonic clock the TRAVEL/LINEAR terms ride
// Values are the fragment stage's own expressions, in the fragment stage's own operation
// order — the only freedom left is the driver's fma contraction, worth at most one ulp of
// the argument and invisible at any amplitude. The tables come from common.wgsl (shared).
//
// Every slot rides tm, the monotonic clock, and NOTHING rides frame.time (owner
// report 0.17.56: "periodically the reflection has an abrupt shading shift"). The
// 0.17.21 law parked the sine slots on frame.time as "merely harmless" at the wrap,
// and that verdict was written for calm water: the ENV slot multiplies every
// octave's amplitude (0.65+/-0.35), so at the hourly wrap the sea's height jumped
// ~70% in one frame, everywhere, once an hour. A term linear in t re-phases the
// whole field at the wrap; a sine in t re-rolls its phase — both are discontinuous,
// the sine was just quieter. tm accumulates delta_time into slot 29 instead, so it
// never wraps within a session (f32 phase resolution stays comfortable past a day
// of uptime), and the only re-roll left is a buffer clear at world/pack load.
// The one frame.time consumer left in the water is material's puddle rain-ring
// (bounded pattern, gated to rain>0.05) — a bounded phase with no amplitude or
// geometry attached; its wrap shuffles a pattern with nothing riding it. (The
// caustic and pulse breaths ride tm with the rest of the spectrum now.) Sky/cloud
// drift and entity sway on frame.time are the
// sky stage's own hourly breath, not water's.
fn compute(input: ComputeInput) {
    if !input.in_bounds {
        return;
    }
    var tm = wave_clock[29u] + max(frame.delta_time, 0.0);
    // A garbage or absurd gap (paused-and-released delta, restored buffer) clamps to a
    // quarter second: the water may stutter a beat, it never skips an hour.
    if !(tm > 0.0) || tm > 600000.0 {
        tm = max(frame.delta_time, 0.0);
        if !(tm > 0.0) || tm > 0.25 {
            tm = 0.0167;
        }
    }
    wave_clock[29u] = tm;
    for (var i: u32 = 0u; i < 3u; i = i + 1u) {
        wave_clock[i] = 0.65 + 0.35 * sin(tm * WF_LIFER[i] + WF_LIFEP[i]);
        // Wave AGE breathing (0.17.57): the travel RATE rides the same life
        // envelope as the amplitude — closed-form integral of omega*(1+0.25*sin(R t+P)).
        // Instantaneous rate stays >= 75% of omega (never walks backwards); the
        // bounded term peaks under 19 rad (chop worst at 18.6), phase resolution unaffected.
        wave_clock[7u + i] = tm * WF_OMEGA[i]
            + WF_OMEGA[i] * 0.25
            * (cos(WF_LIFEP[i]) - cos(WF_LIFER[i] * tm + WF_LIFEP[i])) / WF_LIFER[i];
        wave_clock[14u + i] = WF_SWAYP[i] * sin(tm * WF_PULSE[i] + WF_LIFEP[i]);
    }
    wave_clock[21u] = sin(tm * 0.110) * 0.34 + sin(tm * 0.043) * 0.18;
    wave_clock[22u] = sin(tm * 0.090 + 1.3) * 0.30 + sin(tm * 0.031 + 2.4) * 0.16;
    wave_clock[23u] = sin(tm * 0.083 + 2.1) * 0.30 + sin(tm * 0.037 + 0.7) * 0.15;
    wave_clock[24u] = sin(tm * 0.075 + 4.0) * 0.28 + sin(tm * 0.029 + 5.1) * 0.14;
    wave_clock[25u] = tm * 0.115964;
    wave_clock[26u] = tm * 0.030924;
    wave_clock[27u] = tm * 0.277072;
    wave_clock[28u] = tm * 0.113348;
}
