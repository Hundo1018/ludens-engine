# Animation retargeting

Issue #151. `game/retarget.mojo` plays a clip made for one skeleton on another skeleton.

## Steps

1. **Read both rigs.** `app/assets.mojo` gives the parents and rest pose with `parse_character(bytes, 100)`, and the
   names with `joint_names(bytes)`. Build `Rig(names, parents, rest)`.
2. **Map the bones.** `auto_map(src, dst)` pairs the joints that have the same canonical name. `canonical_bone`
   reads:
   - Mixamo (`mixamorig:LeftUpLeg`)
   - Unreal (thigh_l, calf_r, spine_01)
   - Blender and Rigify (`upper_arm.L`, `DEF-forearm.R`)
   - Biped (`Bip01 L Thigh`)
   - the starter pack (`upper_leg_l`)

   It returns `hips`, `spine`, `chest`, `upper_chest`, `neck` or `head`. The other bones also get a side (`.l`, `.r`):
   `shoulder`, `upper_arm`, `lower_arm`, `hand`, `upper_leg`, `lower_leg`, `foot` and `toe`. An unknown bone gets
   `""` and stays unmapped.
3. **Edit the map by hand** (optional). `map_text(map, src, dst)` writes one line per source joint, in the form
   `source = target` or `source = -`. `apply_map_text` reads such lines back, so a game can keep a `.bonemap` file
   next to the clip.
4. **Retarget the clip.** `retarget(src, dst, map, clip)` returns the clip in the target's joint order, 10 numbers per
   joint per frame:
   - A mapped joint gets the source's world rotation change from its own rest: `R_src(t) * R_src_rest^-1 * R_dst_rest`.
     The two rigs' bones may use different local axes, as Blender bones and Mixamo bones do.
   - An unmapped joint keeps its rest rotation relative to its parent.
   - Every joint except the root keeps the target's rest offset, so the target keeps its own proportions.
   - The root's movement away from its rest position is scaled by `root_scale`. That is the target's leg length
     (hip to knee plus knee to ankle) divided by the source's. If either rig has no complete leg, the ratio of the root
     heights is used instead.
5. **Keep foot contacts.** Uneven proportions make a planted foot slide. Fix it on each leg:
   1. Find the planted frames: `contacts(ankle_track(src, clip, ankle), 0.02)` marks the frames where the source ankle
      is within 2 cm of its lowest height.
   2. Compute where the ankle should be: `contact_path(src_track, dst_track, on, k)`. On each planted run, it is the
      target ankle at the first frame plus `k` times what the source ankle moved since then.
   3. Move the ankle onto that path: `plant_feet(dst, clip, leg_chain(dst, "l"), on, path)` uses ludens-core's
      two-bone IK (`procedural/ik_pose.two_bone_pose`). It writes only the hip, knee and foot rotations, and the foot
      keeps its world rotation.

   `contact_drift(track, path, on)` measures the slide, before and after.

The rest postures must match. A T-pose source on an A-pose target carries the arm difference into every frame. Pose
one rig to the other's posture first, or export both in the same posture.

## Tests

`pixi run -e wasm test-retarget` (CI, editor workflow group 1) runs `tests/retarget.mojo`, 37 checks.

Rig A is the starter pack's humanoid (`assets/starter/humanoid.lcharacter`). Rig B is built in the test:
- Mixamo names
- thighs 1.35 times longer, shins 1.15 times longer, spine 1.2, arms 0.9
- a different rest rotation on every joint
- one extra joint, a hand

| What | Measured |
|---|---|
| Canonical names | 16 names across the schemes, each mapped to the expected canonical name |
| Auto map | 14 of 14 joints, B's hand unmapped; `map_text` then `apply_map_text` gives the same map; an unknown name raises |
| Root scale | 1.25 |
| A -> B -> A, every joint's world position, every frame | idle 8.4e-7 m, walk 4.9e-7 m, run 3.9e-7 m, jump 1.1e-6 m (tolerance 0.1 mm) |
| A -> B bone directions (thighs, shin, upper arm), 1 - cos | at most 1.2e-7 on every clip |
| Walk on B, left foot | planted on 9 of 31 frames; drift 8.8 mm without IK, 3.5e-7 m with it; only the leg's three joints change |

## Not done

- At the end of a planted run, the foot moves from the pinned path back to the animated position within one frame.
  There is no blend over a few frames yet.
- Hands are not pinned, for example on a held prop.
- The bone map handles single-chain spines up to `upper_chest`. Extra spine joints, and a finger map for Mixamo,
  are left unmapped.
- Retargeting runs on clips as data (as an import step or at load). It is not hooked to `procedural/anim_graph`
  at play time.
