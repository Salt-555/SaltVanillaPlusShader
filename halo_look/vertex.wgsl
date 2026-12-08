// Wind. Plants bend about their root; two-block plants ride ONE beam curve split
// across their block parts (ids 6 top / 7 bottom - see below). Stacked stalks
// (id 10, sugar cane) sway as rigid columns: one sprite repeated up a stack
// cannot take a per-part beam. Leaves sway as whole blocks. The manifest's
// [[materials]] map sprites to ids, and only the wind ids animate (1 leaves,
// 2 one-block plants, 3 vines, 6 two-block tops, 7 two-block bottoms, 10
// stacked stalks): every other id, including solid-block ids added for other
// stages (the ore glow's 8, the inert nether's 9, grass sides' 5),
// returns untouched. Wind must never key on "nonzero" - it would wave solid
// blocks. The field is world-anchored (camera_position added) so gusts do not
// swim with the camera.
override wave_strength: f32 = 1.0;

const LEAVES: u32 = 1u;
const PLANT: u32 = 2u;
const VINE: u32 = 3u;
const PLANT_TOP: u32 = 6u;
const PLANT_BASE: u32 = 7u;
const STACK: u32 = 10u;

fn vertex(input: VertexInput) -> vec3<f32> {
    if wave_strength <= 0.001 {
        return input.position;
    }
    let kind = input.material;
    if kind != LEAVES && kind != PLANT && kind != VINE
        && kind != PLANT_TOP && kind != PLANT_BASE && kind != STACK {
        // No table entry, or a solid-block id: the wind knows only leaves,
        // plants and vines. The pass-through is also the skip.
        return input.position;
    }

    let world = input.position + frame.camera_position;
    let t = frame.time;
    // Two slow noise scales for gust and lull; three phase terms so neighbours slide past
    // each other in wind fronts instead of one coherent sine field.
    let gust = 0.45 + 0.85 * vnoise(world.xz * 0.012 + vec2<f32>(t * 0.055, -t * 0.041));
    let w1 = sin(world.x * 0.16 + world.z * 0.09 + t * 1.25);
    let w2 = sin(world.x * 0.053 - world.z * 0.061 + t * 0.51 + 2.1);
    let w3 = sin(world.z * 0.21 - world.x * 0.12 + t * 1.73 + 0.6);

    var amp: f32 = 0.0;
    var anchor: f32 = 1.0;                       // 0 at the root, 1 at the tip
    // Sprites are named from the top left, so the root sits at uv.y 1.
    let f = 1.0 - clamp(input.uv.y, 0.0, 1.0);   // 0 at the sprite bottom, 1 at its top
    if kind == PLANT {
        amp = 0.085;
        anchor = pow(f, 1.6);
    } else if kind == PLANT_BASE {
        // Two-block plants (tall grass, large ferns, lilac, peony, rose bush,
        // sunflower, tall seagrass, pitcher crop) are two block parts with
        // separate sprites and separate uvs. A per-sprite self-root (the id-2
        // formula) sways the lower part's TOP at full amplitude while the
        // upper part's bottom stays pinned: a hard shear across the joint
        // line, which is the seam reported at 0.17.66. Whole-blade beam:
        // anchor = (H/2)^1.6 over plant height H in [0,2] - lower evaluates
        // H=f, upper H=1+f, and the halves agree at the joint (both 0.5^1.6)
        // while the true tip still reaches 1.
        amp = 0.085;
        anchor = pow(0.5 * f, 1.6);
    } else if kind == PLANT_TOP {
        amp = 0.085;
        anchor = pow(0.5 + 0.5 * f, 1.6);
    } else if kind == STACK {
        // Sugar cane stacks: every member of the column draws the SAME
        // sprite at the SAME id, so ids 6/7's whole-blade beam cannot span
        // the block parts. Per-block self-root pinned each member's bottom
        // while its top swayed at full amplitude - a hard shear across the
        // joint line, torn open on 2+ stacks (reported 0.17.79). The field
        // is xz-only, so a rigid column (anchor 1, the leaves' law) moves
        // every member identically and a seam can never open. Lateral only:
        // planty stays false, so no dy pump.
        amp = 0.085;
        anchor = 1.0;
    } else if kind == VINE {
        amp = 0.045;
        // Climers root at the bottom, droppers (weeping) at the top; split the difference
        // rather than guess the block, so every vine at least sways from somewhere fixed.
        anchor = 0.5 + 0.5 * f;
    } else if kind == LEAVES {                   // leaves: the whole block, a little
        amp = 0.028;
    }
    amp = amp * (0.35 + gust) * wave_strength;
    let dx = (w1 * 0.6 + w2 * 0.4) * amp * anchor;
    let dz = (w3 * 0.55 + w2 * 0.45) * amp * 0.8 * anchor;
    // Tips draw down as they lean: the arc of a bent blade, not a shear.
    let planty = kind == PLANT || kind == PLANT_TOP || kind == PLANT_BASE;
    let dy = select(0.0, abs(w1) * anchor * 0.12, planty);
    return input.position + vec3<f32>(dx, -dy, dz);
}
