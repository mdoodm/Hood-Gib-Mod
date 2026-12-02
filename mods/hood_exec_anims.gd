extends RefCounted
# hood_exec_anims.gd - keyframe tables for five executions (STOMP, KNIFE_STAB, PISTOL_HEAD, RIFLE_BUTT, RIFLE_SHOT).
# Pure data plus pure math helpers. Original poses. NOTHING here has been seen in game:
# every angle is a first-pass number derived from the rest pose of BaseCharacterPSX.glb (see CONVENTIONS).
#
# CONVENTIONS (fact = read in decompile/GLB, inference = reasoned)
# - Bones (Godot names, GLB nodes use '_' instead of '.'): body head upperarm.l/.r lowerarm.l/.r hand.l/.r
#   upperleg.l/.r lowerleg.l/.r foot.l/.r. Hierarchy (fact, GLB): body is the root; head, both upperarm, both
#   upperleg are children of body (legs are NOT under a pelvis/spine, so a body lean also tilts the legs:
#   leg keys below counter-rotate it where the foot must stay planted); lowerarm/hand and lowerleg/foot chain down.
# - Rest pose (fact, GLB): arms and legs have local rotation ~180 deg about Z, so every limb bone's local +Y runs
#   along the bone and points DOWN in skeleton space; foot bones point forward (+Z). Local axes differ per bone,
#   so offsets here are NOT in bone-local axes.
# - Offset frame (design): CANONICAL SKELETON-REST FRAME: +X = character's left, +Y = up, +Z = forward (the
#   direction toes point at rest). Euler degrees, Godot YXZ order (Quaternion.from_euler). A key's rotation is the
#   delta to the rest pose, expressed in that frame, applied BEFORE the parent's delta (D_child = D_parent * q), i.e.
#   a knee key is "knee flexion relative to the thigh" even when the thigh is swung.
#     up-pointing bones (body, head): +X leans FORWARD, -X leans back, +Y turns left, +Z rolls toward the right.
#     hanging limbs:                  -X swings FORWARD/up, +X backward, left arm +Z / right arm -Z = abduct (out).
#     lowerleg +X = knee flexion (shin back); lowerarm -X = elbow flexion (forearm forward/up).
#     foot +X = toes down, -X = toes up.
# - Converting to what Skeleton3D wants: new_pose_rot = rest_local_rot * (Rg^-1 * q * Rg), Rg = global rest rotation
#   of that bone (to_local_offset below). This matches how the game writes bones: set_bone_pose_rotation(i,
#   get_bone_pose_rotation(i) * extra) in character_visual.gd:1192, :2104, :3259 (right-multiply, local).
# - Body position offset: Vector3 metres in skeleton space added to the body bone rest origin (body's parent is the
#   skeleton root, so pose position == skeleton space). Only the `body` bone carries positions.
# - Key = [time_s, rotation, ease, body_pos]. rotation = Vector3 euler deg OR Quaternion. ease (optional, null =
#   "smooth") shapes the segment ARRIVING at this key: lin in out smooth snap back hold. body_pos optional Vector3
#   (missing = zero). Times strictly increasing, first key time 0.0, last <= duration. Holds before first/after last.
#   Keep |q| of consecutive keys < ~170 deg apart (slerp takes the short way).
# - Placement: start = {pos, yaw_deg} of the executor relative to the victim in the victim's character frame
#   (x left, y up, z forward = direction the standing victim faces). yaw_deg turns the executor's facing about +Y
#   starting from the victim's facing (positive = toward the victim's left). 180 = facing the victim's face.
# - Victim tracks start in their own downed pose (lying supine or kneeling) built from body rot/pos, not from the
#   stock sleep_position clip: when the victim is played with these keys, stop stock pose playback first.
# - Events (executor and victim tracks): {t, kind, ...}. kinds: contact (the visual lethal hit frame, exactly one per
#   execution, on the executor track), kill (victim track: apply the real lethal hit / ragdoll handoff, may be
#   after contact so the reaction keys can play; set kill == contact for an instant kill), blood {bone, amount, dir},
#   lens {amount}, decal {id}, sound {id}, camera {cue, ...}, fx {id}. dir is in the victim character frame.

# Loader contract (hood_exec.gd): MODE "delta" = sample() returns BONE-LOCAL quaternions to right-multiply onto the
# current bone pose (or the rest pose). sample() converts from the canonical frame using REST_G (global rest rotations
# of BaseCharacterPSX, derived by tools from the GLB) unless set_rest_from_skeleton() has replaced them with the live
# skeleton's. Body position offsets are NOT in sample(): call sample_body_pos(track, t) and add to the body bone's
# pose position. Top-level "duration"/"length"/"contact"/"contact_time" mirror the executor track.
const MODE = "delta"
const REST_G = {
	"body": Quaternion(-0.0228, 0.0, 0.0, 0.9997), "head": Quaternion(0.1765, 0.0, 0.0, 0.9843),
	"upperarm.l": Quaternion(-0.0005, -0.0082, 0.9897, -0.1429), "lowerarm.l": Quaternion(-0.0057, 0.0719, 0.9947, -0.0733), "hand.l": Quaternion(0.0048, 0.0877, 0.995, 0.0466),
	"upperarm.r": Quaternion(0.0005, -0.0082, 0.9897, 0.1429), "lowerarm.r": Quaternion(0.0057, 0.0719, 0.9947, 0.0733), "hand.r": Quaternion(-0.0048, 0.0877, 0.995, -0.0466),
	"upperleg.l": Quaternion(-0.0002, 0.0148, 0.9995, -0.0279), "lowerleg.l": Quaternion(0.0004, -0.0683, 0.9977, -0.0047), "foot.l": Quaternion(0.0133, 0.6515, 0.7581, 0.0233),
	"upperleg.r": Quaternion(0.0002, 0.0148, 0.9995, 0.0279), "lowerleg.r": Quaternion(-0.0004, -0.0683, 0.9977, 0.0047), "foot.r": Quaternion(-0.0133, 0.6515, 0.7581, -0.0233),
}
const BONES = ["body", "head", "upperarm.l", "upperarm.r", "lowerarm.l", "lowerarm.r", "hand.l", "hand.r", "upperleg.l", "upperleg.r", "lowerleg.l", "lowerleg.r", "foot.l", "foot.r"]
const EASES = ["lin", "in", "out", "smooth", "snap", "back", "hold"]
const Z = Vector3(0, 0, 0)

# ---------------------------------------------------------------------------------------------------------
# 1. STOMP: executor stands at the head end beside the victim, two boot stomps on the head (second is lethal).
#    Victim lies supine (body pitched -90, pelvis lowered to the floor).
# ---------------------------------------------------------------------------------------------------------
const STOMP = {
	"id": "stomp",
	"duration": 2.6, "length": 2.6, "contact_time": 1.85, "contact": 1.85, "mode": "delta",
	"weapon": "fists",
	"executor": {
		"duration": 2.6, "blend_in": 0.25, "blend_out": 0.35,
		"start": {"pos": Vector3(0.50, 0.0, -0.68), "yaw_deg": -90.0},
		"contact_time": 1.85,
		"bones": {
			"body": [[0.0, Z], [0.45, Vector3(-4, 0, 0)], [0.80, Vector3(-6, 0, 0)], [0.95, Vector3(12, 0, 0), "in", Vector3(0, -0.04, 0)], [1.15, Vector3(12, 0, 0), "lin", Vector3(0, -0.04, 0)], [1.55, Vector3(-6, 0, 0)], [1.72, Vector3(-8, 0, 0)], [1.85, Vector3(16, 0, 0), "in", Vector3(0, -0.06, 0)], [2.15, Vector3(16, 0, 0), "lin", Vector3(0, -0.06, 0)], [2.6, Z]],
			"head": [[0.0, Z], [0.5, Vector3(16, 0, 0)], [2.0, Vector3(20, 0, 0), "lin"], [2.6, Z]],
			"upperarm.l": [[0.0, Z], [0.8, Vector3(-18, 0, 22)], [1.85, Vector3(-30, 0, 30)], [2.15, Vector3(-30, 0, 30), "lin"], [2.6, Z]],
			"upperarm.r": [[0.0, Z], [0.8, Vector3(-18, 0, -22)], [1.85, Vector3(-30, 0, -30)], [2.15, Vector3(-30, 0, -30), "lin"], [2.6, Z]],
			"lowerarm.l": [[0.0, Z], [0.8, Vector3(-25, 0, 0)], [1.85, Vector3(-35, 0, 0)], [2.15, Vector3(-35, 0, 0), "lin"], [2.6, Z]],
			"lowerarm.r": [[0.0, Z], [0.8, Vector3(-25, 0, 0)], [1.85, Vector3(-35, 0, 0)], [2.15, Vector3(-35, 0, 0), "lin"], [2.6, Z]],
			"hand.l": [[0.0, Z]],
			"hand.r": [[0.0, Z]],
			"upperleg.l": [[0.0, Z], [0.8, Vector3(6, 0, 2)], [0.95, Vector3(-12, 0, 2)], [1.55, Vector3(6, 0, 2)], [1.85, Vector3(-16, 0, 2), "in"], [2.15, Vector3(-16, 0, 2), "lin"], [2.6, Z]],
			"upperleg.r": [[0.0, Z], [0.40, Vector3(-20, 0, 0)], [0.80, Vector3(-82, 0, -2)], [0.95, Vector3(-52, 0, 0), "in"], [1.15, Vector3(-52, 0, 0), "lin"], [1.55, Vector3(-84, 0, -2)], [1.72, Vector3(-86, 0, -2), "lin"], [1.85, Vector3(-56, 0, 0), "in"], [2.15, Vector3(-56, 0, 0), "lin"], [2.6, Z]],
			"lowerleg.l": [[0.0, Z], [0.8, Vector3(10, 0, 0)], [1.85, Vector3(14, 0, 0)], [2.15, Vector3(14, 0, 0), "lin"], [2.6, Z]],
			"lowerleg.r": [[0.0, Z], [0.40, Vector3(25, 0, 0)], [0.80, Vector3(85, 0, 0)], [0.95, Vector3(6, 0, 0), "in"], [1.15, Vector3(6, 0, 0), "lin"], [1.55, Vector3(88, 0, 0)], [1.72, Vector3(90, 0, 0), "lin"], [1.85, Vector3(4, 0, 0), "in"], [2.15, Vector3(4, 0, 0), "lin"], [2.6, Z]],
			"foot.l": [[0.0, Z]],
			"foot.r": [[0.0, Z], [0.80, Vector3(30, 0, 0)], [0.95, Vector3(-8, 0, 0), "in"], [1.15, Vector3(-8, 0, 0), "lin"], [1.55, Vector3(30, 0, 0)], [1.85, Vector3(-10, 0, 0), "in"], [2.15, Vector3(-10, 0, 0), "lin"], [2.6, Z]],
		},
		"events": [
			{"t": 0.0, "kind": "camera", "cue": "low_side", "blend": 0.4},
			{"t": 0.25, "kind": "sound", "id": "cloth_foley"},
			{"t": 0.95, "kind": "sound", "id": "stomp_light"},
			{"t": 0.95, "kind": "camera", "cue": "shake", "amp": 0.4},
			{"t": 1.30, "kind": "camera", "cue": "push_in", "amount": 0.10, "blend": 0.5},
			{"t": 1.85, "kind": "contact", "target": "head"},
			{"t": 1.85, "kind": "sound", "id": "skull_crunch"},
			{"t": 1.85, "kind": "camera", "cue": "shake", "amp": 1.0},
			{"t": 1.87, "kind": "blood", "bone": "head", "amount": 1.0, "dir": Vector3(0.3, 0.6, -0.4)},
			{"t": 1.90, "kind": "lens", "amount": 0.6},
			{"t": 2.00, "kind": "decal", "id": "pool_head"},
			{"t": 2.10, "kind": "camera", "cue": "release", "blend": 0.5},
		],
	},
	"victim": {
		"duration": 2.6, "blend_in": 0.25, "blend_out": 0.0,
		"start": {"pos": Z, "yaw_deg": 0.0},
		"kill_time": 2.30,
		"bones": {
			"body": [[0.0, Vector3(-90, 0, 0), null, Vector3(0, -0.85, 0)], [0.90, Vector3(-90, 0, 0), "lin", Vector3(0, -0.85, 0)], [0.97, Vector3(-92, 0, 0), "out", Vector3(0, -0.83, 0)], [1.20, Vector3(-90, 0, 0), null, Vector3(0, -0.85, 0)], [1.85, Vector3(-90, 0, 0), "lin", Vector3(0, -0.85, 0)], [1.93, Vector3(-96, 0, 0), "out", Vector3(0, -0.80, -0.04)], [2.20, Vector3(-90, 0, 0), null, Vector3(0, -0.85, 0)], [2.6, Vector3(-90, 0, 0), "lin", Vector3(0, -0.85, 0)]],
			"head": [[0.0, Vector3(-5, 0, 0)], [0.90, Vector3(-5, 0, 0), "lin"], [0.97, Vector3(-18, 10, 8), "out"], [1.30, Vector3(-6, 3, 2)], [1.85, Vector3(-6, 3, 2), "lin"], [1.93, Vector3(-26, 28, 18), "out"], [2.6, Vector3(-22, 24, 15)]],
			"upperarm.l": [[0.0, Vector3(0, 0, 10)], [0.95, Vector3(0, 0, 10), "lin"], [1.02, Vector3(-15, 0, 18), "out"], [1.30, Vector3(0, 0, 12)], [1.85, Vector3(0, 0, 12), "lin"], [1.95, Vector3(-30, 0, 28), "out"], [2.6, Vector3(0, 0, 32)]],
			"upperarm.r": [[0.0, Vector3(0, 0, -10)], [0.95, Vector3(0, 0, -10), "lin"], [1.02, Vector3(-15, 0, -18), "out"], [1.30, Vector3(0, 0, -12)], [1.85, Vector3(0, 0, -12), "lin"], [1.95, Vector3(-30, 0, -28), "out"], [2.6, Vector3(0, 0, -32)]],
			"lowerarm.l": [[0.0, Vector3(-10, 0, 0)], [0.95, Vector3(-10, 0, 0), "lin"], [1.02, Vector3(-45, 0, 0), "out"], [1.30, Vector3(-15, 0, 0)], [1.93, Vector3(-70, 0, 0), "out"], [2.6, Vector3(-5, 0, 0)]],
			"lowerarm.r": [[0.0, Vector3(-10, 0, 0)], [0.95, Vector3(-10, 0, 0), "lin"], [1.02, Vector3(-45, 0, 0), "out"], [1.30, Vector3(-15, 0, 0)], [1.93, Vector3(-70, 0, 0), "out"], [2.6, Vector3(-5, 0, 0)]],
			"hand.l": [[0.0, Z], [1.93, Vector3(0, 0, 15), "out"], [2.6, Z]],
			"hand.r": [[0.0, Z], [1.93, Vector3(0, 0, -15), "out"], [2.6, Z]],
			"upperleg.l": [[0.0, Vector3(-30, 0, 4)], [1.90, Vector3(-30, 0, 4), "lin"], [1.98, Vector3(-42, 0, 6), "out"], [2.6, Vector3(-12, 0, 8)]],
			"upperleg.r": [[0.0, Vector3(-22, 0, -6)], [1.90, Vector3(-22, 0, -6), "lin"], [1.98, Vector3(-36, 0, -8), "out"], [2.6, Vector3(-8, 0, -10)]],
			"lowerleg.l": [[0.0, Vector3(40, 0, 0)], [1.90, Vector3(40, 0, 0), "lin"], [1.98, Vector3(55, 0, 0), "out"], [2.6, Vector3(15, 0, 0)]],
			"lowerleg.r": [[0.0, Vector3(30, 0, 0)], [1.90, Vector3(30, 0, 0), "lin"], [1.98, Vector3(48, 0, 0), "out"], [2.6, Vector3(12, 0, 0)]],
			"foot.l": [[0.0, Z]],
			"foot.r": [[0.0, Z]],
		},
		"events": [
			{"t": 0.97, "kind": "sound", "id": "victim_grunt"},
			{"t": 1.20, "kind": "sound", "id": "victim_gurgle"},
			{"t": 0.97, "kind": "blood", "bone": "head", "amount": 0.25, "dir": Vector3(0.0, 0.5, -0.3)},
			{"t": 2.30, "kind": "kill", "ragdoll_impulse": Vector3(0.0, 0.1, -0.2)},
		],
	},
}

# ---------------------------------------------------------------------------------------------------------
# 2. KNIFE_STAB: executor kneels at the victim's left side (right knee down, left foot planted), raises the
#    blade, plunges it down into the chest (lethal), twists, pulls out, stands up. Victim lies supine.
# ---------------------------------------------------------------------------------------------------------
const KNIFE_STAB = {
	"id": "knife_stab",
	"duration": 2.8, "length": 2.8, "contact_time": 1.42, "contact": 1.42, "mode": "delta",
	"weapon": "knife",
	"executor": {
		"duration": 2.8, "blend_in": 0.25, "blend_out": 0.3,
		"start": {"pos": Vector3(0.62, 0.0, -0.35), "yaw_deg": -90.0},
		"contact_time": 1.42,
		"bones": {
			"body": [[0.0, Z], [0.5, Vector3(25, 0, 0), null, Vector3(0, -0.40, 0)], [1.1, Vector3(55, 0, 0), null, Vector3(0, -0.40, 0)], [1.3, Vector3(48, 0, 0), null, Vector3(0, -0.40, 0)], [1.42, Vector3(62, 0, 0), "in", Vector3(0, -0.40, 0)], [1.8, Vector3(64, 0, 0), null, Vector3(0, -0.40, 0)], [2.2, Vector3(40, 0, 0), null, Vector3(0, -0.40, 0)], [2.8, Z]],
			"head": [[0.0, Z], [0.5, Vector3(-10, 0, 0)], [1.42, Vector3(-40, 0, 0)], [2.2, Vector3(-20, 0, 0)], [2.8, Z]],
			"upperarm.l": [[0.0, Z], [0.5, Vector3(-40, 0, 0)], [1.1, Vector3(-90, 0, 0)], [1.3, Vector3(-83, 0, 0), "lin"], [1.42, Vector3(-97, 0, 0)], [1.8, Vector3(-99, 0, 0), "lin"], [2.2, Vector3(-60, 0, 0)], [2.8, Z]],
			"upperarm.r": [[0.0, Z], [0.5, Vector3(-45, 0, -5)], [1.1, Vector3(-160, 0, -5)], [1.3, Vector3(-160, 0, -5), "lin"], [1.42, Vector3(-62, 0, -5), "in"], [1.8, Vector3(-64, 0, -5), "lin"], [2.2, Vector3(-80, 0, -5)], [2.8, Z]],
			"lowerarm.l": [[0.0, Z], [0.5, Vector3(-10, 0, 0)], [1.1, Vector3(-12, 0, 0)], [2.2, Vector3(-10, 0, 0), "lin"], [2.8, Z]],
			"lowerarm.r": [[0.0, Z], [0.5, Vector3(-20, 0, 0)], [1.1, Vector3(-75, 0, 0)], [1.3, Vector3(-80, 0, 0)], [1.42, Vector3(-6, 0, 0), "in"], [1.8, Vector3(-6, 0, 0), "lin"], [2.2, Vector3(-30, 0, 0)], [2.8, Z]],
			"hand.l": [[0.0, Z]],
			"hand.r": [[0.0, Z], [1.42, Z, "lin"], [1.60, Vector3(0, 70, 0)], [1.80, Vector3(0, -20, 0)], [2.2, Z], [2.8, Z, "lin"]],
			"upperleg.l": [[0.0, Z], [0.5, Vector3(-110, 0, 3)], [1.1, Vector3(-140, 0, 3)], [1.3, Vector3(-133, 0, 3), "lin"], [1.42, Vector3(-147, 0, 3)], [1.8, Vector3(-149, 0, 3), "lin"], [2.2, Vector3(-125, 0, 3)], [2.8, Z]],
			"upperleg.r": [[0.0, Z], [0.5, Vector3(-25, 0, -3)], [1.1, Vector3(-55, 0, -3)], [1.3, Vector3(-48, 0, -3), "lin"], [1.42, Vector3(-62, 0, -3)], [1.8, Vector3(-64, 0, -3), "lin"], [2.2, Vector3(-40, 0, -3)], [2.8, Z]],
			"lowerleg.l": [[0.0, Z], [0.5, Vector3(85, 0, 0)], [2.2, Vector3(85, 0, 0), "lin"], [2.8, Z]],
			"lowerleg.r": [[0.0, Z], [0.5, Vector3(90, 0, 0)], [2.2, Vector3(90, 0, 0), "lin"], [2.8, Z]],
			"foot.l": [[0.0, Z]],
			"foot.r": [[0.0, Z], [0.5, Vector3(20, 0, 0)], [2.2, Vector3(20, 0, 0), "lin"], [2.8, Z]],
		},
		"events": [
			{"t": 0.0, "kind": "camera", "cue": "high_three_quarter", "blend": 0.4},
			{"t": 0.45, "kind": "sound", "id": "cloth_kneel"},
			{"t": 1.10, "kind": "sound", "id": "knife_draw"},
			{"t": 1.20, "kind": "camera", "cue": "push_in", "amount": 0.12, "blend": 0.4},
			{"t": 1.42, "kind": "contact", "target": "body"},
			{"t": 1.42, "kind": "sound", "id": "knife_stab_wet"},
			{"t": 1.44, "kind": "blood", "bone": "body", "amount": 0.7, "dir": Vector3(0.0, 0.8, 0.2)},
			{"t": 1.50, "kind": "lens", "amount": 0.3},
			{"t": 1.50, "kind": "fx", "id": "blood_on_knife"},
			{"t": 1.60, "kind": "sound", "id": "knife_twist"},
			{"t": 1.90, "kind": "fx", "id": "blood_drip_knife"},
			{"t": 2.00, "kind": "decal", "id": "pool_body"},
			{"t": 2.30, "kind": "camera", "cue": "release", "blend": 0.5},
		],
	},
	"victim": {
		"duration": 2.8, "blend_in": 0.25, "blend_out": 0.0,
		"start": {"pos": Z, "yaw_deg": 0.0},
		"kill_time": 2.45,
		"bones": {
			"body": [[0.0, Vector3(-90, 0, 0), null, Vector3(0, -0.85, 0)], [1.42, Vector3(-90, 0, 0), "lin", Vector3(0, -0.85, 0)], [1.48, Vector3(-82, 0, 0), "out", Vector3(0, -0.80, 0)], [1.70, Vector3(-88, 0, 0), null, Vector3(0, -0.84, 0)], [1.90, Vector3(-84, 0, 0), null, Vector3(0, -0.82, 0)], [2.20, Vector3(-90, 0, 0), null, Vector3(0, -0.85, 0)], [2.8, Vector3(-90, 0, 0), "lin", Vector3(0, -0.85, 0)]],
			"head": [[0.0, Vector3(-5, 0, 0)], [1.42, Vector3(-5, 0, 0), "lin"], [1.48, Vector3(-30, 10, 0), "out"], [1.90, Vector3(-22, -15, 6)], [2.30, Vector3(-12, 12, 0)], [2.8, Vector3(-10, 15, 0)]],
			"upperarm.l": [[0.0, Vector3(0, 0, 10)], [1.42, Vector3(0, 0, 10), "lin"], [1.58, Vector3(-50, 0, 25), "out"], [2.00, Vector3(-70, 0, 15)], [2.30, Vector3(-30, 0, 25)], [2.8, Vector3(0, 0, 35)]],
			"upperarm.r": [[0.0, Vector3(0, 0, -10)], [1.42, Vector3(0, 0, -10), "lin"], [1.58, Vector3(-50, 0, -25), "out"], [2.00, Vector3(-70, 0, -15)], [2.30, Vector3(-30, 0, -25)], [2.8, Vector3(0, 0, -35)]],
			"lowerarm.l": [[0.0, Vector3(-10, 0, 0)], [1.42, Vector3(-10, 0, 0), "lin"], [1.58, Vector3(-90, 0, 0), "out"], [2.00, Vector3(-110, 0, 0)], [2.30, Vector3(-60, 0, 0)], [2.8, Vector3(-5, 0, 0)]],
			"lowerarm.r": [[0.0, Vector3(-10, 0, 0)], [1.42, Vector3(-10, 0, 0), "lin"], [1.58, Vector3(-90, 0, 0), "out"], [2.00, Vector3(-110, 0, 0)], [2.30, Vector3(-60, 0, 0)], [2.8, Vector3(-5, 0, 0)]],
			"hand.l": [[0.0, Z]],
			"hand.r": [[0.0, Z]],
			"upperleg.l": [[0.0, Vector3(-30, 0, 4)], [1.50, Vector3(-30, 0, 4), "lin"], [1.60, Vector3(-45, 0, 4), "out"], [2.00, Vector3(-35, 0, 4)], [2.8, Vector3(-12, 0, 6)]],
			"upperleg.r": [[0.0, Vector3(-22, 0, -6)], [1.50, Vector3(-22, 0, -6), "lin"], [1.65, Vector3(-38, 0, -6), "out"], [2.05, Vector3(-28, 0, -6)], [2.8, Vector3(-8, 0, -8)]],
			"lowerleg.l": [[0.0, Vector3(40, 0, 0)], [1.50, Vector3(40, 0, 0), "lin"], [1.60, Vector3(55, 0, 0), "out"], [2.8, Vector3(15, 0, 0)]],
			"lowerleg.r": [[0.0, Vector3(30, 0, 0)], [1.50, Vector3(30, 0, 0), "lin"], [1.65, Vector3(50, 0, 0), "out"], [2.8, Vector3(12, 0, 0)]],
			"foot.l": [[0.0, Z]],
			"foot.r": [[0.0, Z]],
		},
		"events": [
			{"t": 1.48, "kind": "sound", "id": "victim_gasp"},
			{"t": 1.90, "kind": "sound", "id": "victim_wheeze"},
			{"t": 2.45, "kind": "kill", "ragdoll_impulse": Vector3(0.0, 0.0, 0.0)},
		],
	},
}

# ---------------------------------------------------------------------------------------------------------
# 3. PISTOL_HEAD: victim kneels facing the executor, executor stands in front with the pistol arm extended at
#    the forehead (about 10 cm), a beat, one shot, victim falls back. Execution ends with ragdoll handoff.
# ---------------------------------------------------------------------------------------------------------
const PISTOL_HEAD = {
	"id": "pistol_head",
	"duration": 2.4, "length": 2.4, "contact_time": 1.5, "contact": 1.5, "mode": "delta",
	"weapon": "pistol",
	"executor": {
		"duration": 2.4, "blend_in": 0.25, "blend_out": 0.3,
		"start": {"pos": Vector3(0.0, 0.0, 0.95), "yaw_deg": 180.0},
		"contact_time": 1.5,
		"bones": {
			"body": [[0.0, Z], [0.6, Vector3(8, 0, 0)], [1.5, Vector3(10, 0, 0), "lin"], [1.55, Vector3(6, 0, 0), "out"], [1.9, Vector3(8, 0, 0)], [2.4, Z]],
			"head": [[0.0, Z], [0.6, Vector3(10, 0, 0)], [1.9, Vector3(10, 0, 0), "lin"], [2.4, Z]],
			"upperarm.l": [[0.0, Z], [0.6, Vector3(-68, 0, -8)], [1.5, Vector3(-70, 0, -8), "lin"], [1.55, Vector3(-66, 0, -8)], [1.9, Vector3(-66, 0, -8), "lin"], [2.4, Z]],
			"upperarm.r": [[0.0, Z], [0.6, Vector3(-71, 0, -4)], [1.5, Vector3(-73, 0, -4), "lin"], [1.55, Vector3(-86, 0, -4), "out"], [1.9, Vector3(-71, 0, -4)], [2.4, Z]],
			"lowerarm.l": [[0.0, Z], [0.6, Vector3(-30, 0, 0)], [1.5, Vector3(-35, 0, 0), "lin"], [1.9, Vector3(-30, 0, 0), "lin"], [2.4, Z]],
			"lowerarm.r": [[0.0, Z], [0.6, Vector3(-3, 0, 0)], [1.5, Vector3(-3, 0, 0), "lin"], [1.55, Vector3(-8, 0, 0), "out"], [1.9, Vector3(-3, 0, 0)], [2.4, Z]],
			"hand.l": [[0.0, Z]],
			"hand.r": [[0.0, Z], [0.6, Vector3(-8, 0, 0)], [1.5, Vector3(-8, 0, 0), "lin"], [1.55, Vector3(-18, 0, 0), "out"], [1.9, Vector3(-8, 0, 0)], [2.4, Z]],
			"upperleg.l": [[0.0, Z], [0.6, Vector3(-8, 0, 3)], [1.5, Vector3(-10, 0, 3), "lin"], [1.55, Vector3(-6, 0, 3)], [1.9, Vector3(-8, 0, 3)], [2.4, Z]],
			"upperleg.r": [[0.0, Z], [0.6, Vector3(0, 0, -3)], [1.5, Vector3(-2, 0, -3), "lin"], [1.55, Vector3(2, 0, -3)], [1.9, Vector3(0, 0, -3)], [2.4, Z]],
			"lowerleg.l": [[0.0, Z], [0.6, Vector3(6, 0, 0)], [1.9, Vector3(6, 0, 0), "lin"], [2.4, Z]],
			"lowerleg.r": [[0.0, Z], [0.6, Vector3(6, 0, 0)], [1.9, Vector3(6, 0, 0), "lin"], [2.4, Z]],
			"foot.l": [[0.0, Z]],
			"foot.r": [[0.0, Z]],
		},
		"events": [
			{"t": 0.0, "kind": "camera", "cue": "tight_side_profile", "blend": 0.4},
			{"t": 0.30, "kind": "sound", "id": "cloth_foley"},
			{"t": 1.10, "kind": "sound", "id": "duck_all", "level": 0.3},
			{"t": 1.20, "kind": "camera", "cue": "timescale", "scale": 0.85, "until": 1.90},
			{"t": 1.50, "kind": "contact", "target": "head"},
			{"t": 1.50, "kind": "sound", "id": "pistol_shot_close"},
			{"t": 1.50, "kind": "fx", "id": "muzzle_flash"},
			{"t": 1.52, "kind": "blood", "bone": "head", "amount": 1.2, "dir": Vector3(0.0, 0.2, -1.0)},
			{"t": 1.52, "kind": "lens", "amount": 0.8},
			{"t": 1.55, "kind": "camera", "cue": "shake", "amp": 1.2},
			{"t": 1.65, "kind": "fx", "id": "shell_eject"},
			{"t": 1.95, "kind": "decal", "id": "pool_head"},
			{"t": 2.00, "kind": "sound", "id": "exhale"},
		],
	},
	"victim": {
		"duration": 2.4, "blend_in": 0.25, "blend_out": 0.0,
		"start": {"pos": Z, "yaw_deg": 0.0},
		"kill_time": 2.05,
		"bones": {
			"body": [[0.0, Vector3(4, 0, 0), null, Vector3(0, -0.47, 0)], [0.6, Vector3(2, 0, 0), null, Vector3(0, -0.47, 0)], [1.5, Vector3(2, 0, 0), "lin", Vector3(0, -0.47, 0)], [1.55, Vector3(-12, 0, 0), "out", Vector3(0, -0.47, -0.03)], [1.95, Vector3(-70, 0, 0), "in", Vector3(0, -0.62, -0.30)], [2.4, Vector3(-80, 0, 0), "out", Vector3(0, -0.70, -0.40)]],
			"head": [[0.0, Vector3(18, 0, 0)], [0.6, Vector3(10, 0, 0)], [0.9, Vector3(-8, 0, 0)], [1.5, Vector3(-8, 0, 0), "lin"], [1.55, Vector3(-40, 6, 0), "out"], [1.95, Vector3(-30, 6, 0)], [2.4, Vector3(-25, 10, 0)]],
			"upperarm.l": [[0.0, Vector3(-10, 0, 8)], [0.9, Vector3(-30, 0, 12)], [1.5, Vector3(-35, 0, 15), "lin"], [1.55, Vector3(-10, 0, 45), "out"], [1.95, Vector3(10, 0, 60)], [2.4, Vector3(15, 0, 65)]],
			"upperarm.r": [[0.0, Vector3(-10, 0, -8)], [0.9, Vector3(-30, 0, -12)], [1.5, Vector3(-35, 0, -15), "lin"], [1.55, Vector3(-10, 0, -45), "out"], [1.95, Vector3(10, 0, -60)], [2.4, Vector3(15, 0, -65)]],
			"lowerarm.l": [[0.0, Vector3(-20, 0, 0)], [0.9, Vector3(-45, 0, 0)], [1.5, Vector3(-55, 0, 0), "lin"], [1.55, Vector3(-15, 0, 0)], [2.4, Vector3(-5, 0, 0)]],
			"lowerarm.r": [[0.0, Vector3(-20, 0, 0)], [0.9, Vector3(-45, 0, 0)], [1.5, Vector3(-55, 0, 0), "lin"], [1.55, Vector3(-15, 0, 0)], [2.4, Vector3(-5, 0, 0)]],
			"hand.l": [[0.0, Z]],
			"hand.r": [[0.0, Z]],
			"upperleg.l": [[0.0, Vector3(-4, 0, 3)], [0.6, Vector3(-2, 0, 3)], [1.5, Vector3(-2, 0, 3), "lin"], [1.55, Vector3(12, 0, 3)], [1.95, Vector3(40, 0, 5)], [2.4, Vector3(55, 0, 6)]],
			"upperleg.r": [[0.0, Vector3(-4, 0, -3)], [0.6, Vector3(-2, 0, -3)], [1.5, Vector3(-2, 0, -3), "lin"], [1.55, Vector3(12, 0, -3)], [1.95, Vector3(40, 0, -5)], [2.4, Vector3(55, 0, -6)]],
			"lowerleg.l": [[0.0, Vector3(90, 0, 0)], [1.55, Vector3(90, 0, 0), "lin"], [1.95, Vector3(110, 0, 0)], [2.4, Vector3(120, 0, 0)]],
			"lowerleg.r": [[0.0, Vector3(90, 0, 0)], [1.55, Vector3(90, 0, 0), "lin"], [1.95, Vector3(110, 0, 0)], [2.4, Vector3(120, 0, 0)]],
			"foot.l": [[0.0, Z]],
			"foot.r": [[0.0, Z]],
		},
		"events": [
			{"t": 0.90, "kind": "sound", "id": "victim_plead"},
			{"t": 1.50, "kind": "sound", "id": "victim_cut"},
			{"t": 1.50, "kind": "kill_vox", "id": "stop_speech"},
			{"t": 2.05, "kind": "kill", "ragdoll_impulse": Vector3(0.0, 0.3, -1.5)},
		],
	},
}

# ---------------------------------------------------------------------------------------------------------
# 4. RIFLE_BUTT: executor stands over the downed (supine) victim and drives the rifle butt into the head with a
#    two-handed overhead swing: raise (hands up and back), a short pause with a small cock-back, a fast downward
#    strike (contact at the bottom), a short rebound/follow-through. Feet stay planted: body, legs and feet carry
#    NO keys (no hips drop, no kneel, no lean); the arms are the only lever.
#    GEOMETRY (executor frame: x left, y up, z forward, origin at the feet; all numbers derived from
#    BaseCharacterPSX.glb node data: shoulders at y 1.509 / x +-0.186 / z -0.092, upper arm 0.319, forearm 0.264,
#    plus an ESTIMATED 0.07 m wrist-to-grip; forward kinematics in tools/check_exec_anims.py, same composition as
#    sample(): D_forearm = D_upper * q_forearm, bone vector = D * REST_G * (0, length, 0)):
#    - virtual rifle 0.90 m, gripped as a club: rear hand (right) 0.68 m from the butt end, lead hand (left)
#      about 0.2 m further toward the muzzle; the butt tip = rear grip + 0.68 * unit(rear grip - lead grip).
#    - contact target = head centre of a supine victim, assumed 0.48 m ahead of the executor's feet at height 0.20
#      (start pos below puts the stock victim head there: executor facing -x at x 0.48, head at z -0.75). The
#      arms plus the club grip are nearly fully stretched at contact (shoulder-to-target 1.45 m, reach about 1.35 m),
#      so the predicted miss is about 0.11 m (mostly vertical, butt tip y 0.30 vs 0.20). A head lying higher helps.
#    - recommended EXEC_ROOT_NUDGE for this track: Vector3(0, 0, 0) (the start pos already puts the head ahead).
#    - head bone: looks up at the raise (-14/-18), down at the target (+24). Axis signs are UNVERIFIED in game.
# ---------------------------------------------------------------------------------------------------------
const RIFLE_BUTT = {
	"id": "rifle_butt",
	"duration": 2.3, "length": 2.3, "contact_time": 1.30, "contact": 1.30, "mode": "delta",
	"weapon": "rifle",
	"executor": {
		"duration": 2.3, "blend_in": 0.25, "blend_out": 0.3,
		"start": {"pos": Vector3(0.48, 0.0, -0.75), "yaw_deg": -90.0},
		"contact_time": 1.30,
		"bones": {
				"body": [[0.0, Z]],
				"head": [[0.0, Z], [0.6, Vector3(-14, 0, 0)], [0.95, Vector3(-18, 0, 0), "lin"], [1.3, Vector3(24, 0, 0), "in"], [1.95, Vector3(20, 0, 0), "lin"], [2.3, Z]],
				"upperarm.l": [[0.0, Z], [0.6, Vector3(-102, -29, -31)], [0.95, Vector3(-117, -33, -36), "lin"], [1.3, Vector3(-17, -60, -9), "in"], [1.52, Vector3(-48, -46, 1), "out"], [1.95, Vector3(-48, -46, 1), "lin"], [2.3, Z]],
				"upperarm.r": [[0.0, Z], [0.6, Vector3(-121, 27, 29)], [0.95, Vector3(-136, 30, 30), "lin"], [1.3, Vector3(-23, 28, 5), "in"], [1.52, Vector3(-30, 26, 0), "out"], [1.95, Vector3(-30, 26, 0), "lin"], [2.3, Z]],
				"lowerarm.l": [[0.0, Z], [0.6, Vector3(-76, 0, 0)], [0.95, Vector3(-76, 0, 0), "lin"], [1.3, Vector3(-52, 0, 0), "in"], [1.52, Vector3(-32, 0, 0), "out"], [1.95, Vector3(-32, 0, 0), "lin"], [2.3, Z]],
				"lowerarm.r": [[0.0, Z], [0.6, Vector3(-65, 0, 0)], [0.95, Vector3(-60, 0, 0), "lin"], [1.3, Vector3(-1, 0, 0), "in"], [1.52, Vector3(-30, 0, 0), "out"], [1.95, Vector3(-30, 0, 0), "lin"], [2.3, Z]],
				"hand.l": [[0.0, Z], [0.6, Vector3(-15, 0, -11)], [0.95, Vector3(-14, 0, -11), "lin"], [1.3, Vector3(-4, 0, -17), "in"], [1.52, Vector3(-2, 0, -10), "out"], [1.95, Vector3(-2, 0, -10), "lin"], [2.3, Z]],
				"hand.r": [[0.0, Z], [0.6, Vector3(-12, 0, 7)], [0.95, Vector3(-10, 0, 6), "lin"], [1.3, Vector3(1, 0, -13), "in"], [1.52, Vector3(0, 0, -9), "out"], [1.95, Vector3(0, 0, -9), "lin"], [2.3, Z]],
				"upperleg.l": [[0.0, Z]],
				"upperleg.r": [[0.0, Z]],
				"lowerleg.l": [[0.0, Z]],
				"lowerleg.r": [[0.0, Z]],
				"foot.l": [[0.0, Z]],
				"foot.r": [[0.0, Z]],
		},
		"events": [
			{"t": 0.0, "kind": "camera", "cue": "low_side", "blend": 0.4},
			{"t": 0.25, "kind": "sound", "id": "cloth_foley"},
			{"t": 0.60, "kind": "sound", "id": "rifle_raise"},
			{"t": 0.95, "kind": "camera", "cue": "push_in", "amount": 0.10, "blend": 0.35},
			{"t": 1.10, "kind": "sound", "id": "rifle_swing"},
			{"t": 1.30, "kind": "contact", "target": "head"},
			{"t": 1.30, "kind": "sound", "id": "rifle_butt_thud"},
			{"t": 1.30, "kind": "sound", "id": "skull_crunch"},
			{"t": 1.30, "kind": "camera", "cue": "shake", "amp": 1.0},
			{"t": 1.32, "kind": "blood", "bone": "head", "amount": 1.0, "dir": Vector3(0.2, 0.6, -0.3)},
			{"t": 1.35, "kind": "lens", "amount": 0.6},
			{"t": 1.40, "kind": "fx", "id": "blood_on_rifle"},
			{"t": 1.55, "kind": "decal", "id": "pool_head"},
			{"t": 1.80, "kind": "camera", "cue": "release", "blend": 0.5},
		],
	},
	"victim": {
		"duration": 2.3, "blend_in": 0.25, "blend_out": 0.0,
		"start": {"pos": Z, "yaw_deg": 0.0},
		"kill_time": 1.75,
		"bones": {
			"body": [[0.0, Vector3(-90, 0, 0), null, Vector3(0, -0.85, 0)], [1.30, Vector3(-90, 0, 0), "lin", Vector3(0, -0.85, 0)], [1.38, Vector3(-95, 0, 0), "out", Vector3(0, -0.81, -0.03)], [1.70, Vector3(-90, 0, 0), null, Vector3(0, -0.85, 0)], [2.3, Vector3(-90, 0, 0), "lin", Vector3(0, -0.85, 0)]],
			"head": [[0.0, Vector3(-5, 0, 0)], [1.30, Vector3(-5, 0, 0), "lin"], [1.38, Vector3(-28, 24, 14), "out"], [2.3, Vector3(-22, 20, 12)]],
			"upperarm.l": [[0.0, Vector3(0, 0, 10)], [1.30, Vector3(0, 0, 10), "lin"], [1.42, Vector3(-28, 0, 26), "out"], [2.3, Vector3(0, 0, 30)]],
			"upperarm.r": [[0.0, Vector3(0, 0, -10)], [1.30, Vector3(0, 0, -10), "lin"], [1.42, Vector3(-28, 0, -26), "out"], [2.3, Vector3(0, 0, -30)]],
			"lowerarm.l": [[0.0, Vector3(-10, 0, 0)], [1.30, Vector3(-10, 0, 0), "lin"], [1.42, Vector3(-65, 0, 0), "out"], [2.3, Vector3(-5, 0, 0)]],
			"lowerarm.r": [[0.0, Vector3(-10, 0, 0)], [1.30, Vector3(-10, 0, 0), "lin"], [1.42, Vector3(-65, 0, 0), "out"], [2.3, Vector3(-5, 0, 0)]],
			"hand.l": [[0.0, Z]],
			"hand.r": [[0.0, Z]],
			"upperleg.l": [[0.0, Vector3(-30, 0, 4)], [1.35, Vector3(-30, 0, 4), "lin"], [1.45, Vector3(-40, 0, 6), "out"], [2.3, Vector3(-12, 0, 8)]],
			"upperleg.r": [[0.0, Vector3(-22, 0, -6)], [1.35, Vector3(-22, 0, -6), "lin"], [1.45, Vector3(-34, 0, -8), "out"], [2.3, Vector3(-8, 0, -10)]],
			"lowerleg.l": [[0.0, Vector3(40, 0, 0)], [1.35, Vector3(40, 0, 0), "lin"], [1.45, Vector3(52, 0, 0), "out"], [2.3, Vector3(15, 0, 0)]],
			"lowerleg.r": [[0.0, Vector3(30, 0, 0)], [1.35, Vector3(30, 0, 0), "lin"], [1.45, Vector3(46, 0, 0), "out"], [2.3, Vector3(12, 0, 0)]],
			"foot.l": [[0.0, Z]],
			"foot.r": [[0.0, Z]],
		},
		"events": [
			{"t": 1.38, "kind": "sound", "id": "victim_grunt"},
			{"t": 1.38, "kind": "blood", "bone": "head", "amount": 0.25, "dir": Vector3(0.0, 0.5, -0.3)},
			{"t": 1.75, "kind": "kill", "ragdoll_impulse": Vector3(0.0, 0.1, -0.2)},
		],
	},
}

# ---------------------------------------------------------------------------------------------------------
# 5. RIFLE_SHOT: shouldered point-blank shot at the head of the victim held up by the grab (hips about 0.55 m
#    ahead of and 0.95 m above the executor's feet, head assumed at (0, 1.45, 0.55) in the executor frame, i.e.
#    "a bit above" the hold point). Low ready (rifle at the chest), shoulder it, a slow aim step from slightly off
#    to on target, the shot (contact, same frame), then recoil: shoulder pushed back about 0.015 m (butt), muzzle up about 0.2 m, and settle.
#    Feet planted, body/legs/feet unkeyed; arms and a small head roll (cheek weld) only.
#    GEOMETRY (see RIFLE_BUTT for the shoulder/bone numbers): virtual rifle 0.80 m (short rifle / carbine, ASSUMED),
#    rear hand (right) 0.22 m from the butt, lead hand (left) 0.34 m further along the axis; butt pocket =
#    right shoulder + (0.07, -0.05, 0.09) = (-0.12, 1.46, 0.00); muzzle = butt + 0.80 * aim axis (axis = rear to
#    lead grip). Predicted at contact: butt within about 0.03 m of the pocket and the aim line passes within about
#    0.03 m of the head centre, but the muzzle OVERSHOOTS the head centre by about 0.24 m (a 0.80 m rifle shouldered
#    at z 0 reaches z 0.80 while the head is at 0.55). That is inside the 0.25 m budget only for a short rifle:
#    a 0.90 m rifle overshoots about 0.34 m. Cure on the loader side: a per-track EXEC_GRAB_REACH of 0.75-0.85 for
#    RIFLE_SHOT (muzzle then 0.0-0.1 m from the head). EXEC_ROOT_NUDGE for this track: Vector3(0, 0, 0) (the hold
#    point is relative to the executor, so a nudge does not change the geometry).
#    The victim track is the limp hanging pose plus the shot reaction (the loader ignores it while held).
# ---------------------------------------------------------------------------------------------------------
const RIFLE_SHOT = {
	"id": "rifle_shot",
	"duration": 2.5, "length": 2.5, "contact_time": 1.60, "contact": 1.60, "mode": "delta",
	"weapon": "rifle",
	"executor": {
		"duration": 2.5, "blend_in": 0.25, "blend_out": 0.3,
		"start": {"pos": Vector3(0.0, 0.0, 0.95), "yaw_deg": 180.0},
		"contact_time": 1.60,
		"bones": {
				"body": [[0.0, Z]],
				"head": [[0.0, Z], [0.55, Z], [1, Vector3(6, 0, 8)], [1.6, Vector3(8, 0, 8), "lin"], [1.68, Vector3(2, 0, 8), "out"], [2, Vector3(6, 0, 8)], [2.5, Z]],
				"upperarm.l": [[0.0, Z], [0.55, Vector3(-45, -9, -17)], [1, Vector3(-78, -11, -11)], [1.55, Vector3(-73, -20, -9)], [1.6, Vector3(-73, -20, -9), "lin"], [1.68, Vector3(-86, -21, -9), "out"], [2, Vector3(-73, -20, -9)], [2.5, Z]],
				"upperarm.r": [[0.0, Z], [0.55, Vector3(-1, 7, 10)], [1, Vector3(-32, 36, 13)], [1.55, Vector3(-20, 34, 17)], [1.6, Vector3(-20, 34, 17), "lin"], [1.68, Vector3(-26, 43, 4), "out"], [2, Vector3(-20, 34, 17)], [2.5, Z]],
				"lowerarm.l": [[0.0, Z], [0.55, Vector3(-25, 0, 0)], [1, Vector3(-25, 0, 0)], [1.55, Vector3(-15, 0, 0)], [1.6, Vector3(-15, 0, 0), "lin"], [1.68, Vector3(-16, 0, 0), "out"], [2, Vector3(-15, 0, 0)], [2.5, Z]],
				"lowerarm.r": [[0.0, Z], [0.55, Vector3(-55, 0, 0)], [1, Vector3(-102, 0, 0)], [1.55, Vector3(-110, 0, 0)], [1.6, Vector3(-110, 0, 0), "lin"], [1.68, Vector3(-117, 0, 0), "out"], [2, Vector3(-110, 0, 0)], [2.5, Z]],
				"hand.l": [[0.0, Z], [0.55, Vector3(-4, 0, -1)], [1, Vector3(-5, 0, 8)], [1.55, Vector3(-1, 0, 10)], [1.6, Vector3(-1, 0, 10), "lin"], [1.68, Vector3(-5, 0, -1), "out"], [2, Vector3(-1, 0, 10)], [2.5, Z]],
				"hand.r": [[0.0, Z], [0.55, Vector3(-15, 0, 11)], [1, Vector3(-29, 0, 22)], [1.55, Vector3(-24, 0, 12)], [1.6, Vector3(-24, 0, 12), "lin"], [1.68, Vector3(-17, 0, 11), "out"], [2, Vector3(-24, 0, 12)], [2.5, Z]],
				"upperleg.l": [[0.0, Z]],
				"upperleg.r": [[0.0, Z]],
				"lowerleg.l": [[0.0, Z]],
				"lowerleg.r": [[0.0, Z]],
				"foot.l": [[0.0, Z]],
				"foot.r": [[0.0, Z]],
		},
		"events": [
			{"t": 0.0, "kind": "camera", "cue": "tight_side_profile", "blend": 0.4},
			{"t": 0.30, "kind": "sound", "id": "cloth_foley"},
			{"t": 0.60, "kind": "sound", "id": "rifle_shoulder"},
			{"t": 1.20, "kind": "sound", "id": "duck_all", "level": 0.3},
			{"t": 1.30, "kind": "camera", "cue": "timescale", "scale": 0.85, "until": 2.0},
			{"t": 1.60, "kind": "contact", "target": "head"},
			{"t": 1.60, "kind": "sound", "id": "rifle_shot_close"},
			{"t": 1.60, "kind": "fx", "id": "muzzle_flash"},
			{"t": 1.60, "kind": "fx", "id": "rifle"},
			{"t": 1.62, "kind": "blood", "bone": "head", "amount": 1.2, "dir": Vector3(0.0, 0.2, -1.0)},
			{"t": 1.62, "kind": "lens", "amount": 0.8},
			{"t": 1.65, "kind": "camera", "cue": "shake", "amp": 1.3},
			{"t": 1.75, "kind": "fx", "id": "shell_eject"},
			{"t": 2.05, "kind": "decal", "id": "pool_head"},
			{"t": 2.10, "kind": "sound", "id": "exhale"},
		],
	},
	"victim": {
		"duration": 2.5, "blend_in": 0.25, "blend_out": 0.0,
		"start": {"pos": Z, "yaw_deg": 0.0},
		"kill_time": 1.62,
		"bones": {
			"body": [[0.0, Z], [1.60, Z, "lin"], [1.68, Vector3(-12, 0, 0), "out"], [2.5, Vector3(-18, 0, 0)]],
			"head": [[0.0, Vector3(-8, 0, 0)], [1.60, Vector3(-8, 0, 0), "lin"], [1.68, Vector3(-38, 6, 0), "out"], [2.5, Vector3(-30, 8, 0)]],
			"upperarm.l": [[0.0, Vector3(0, 0, 10)], [1.60, Vector3(0, 0, 10), "lin"], [1.70, Vector3(-10, 0, 40), "out"], [2.5, Vector3(10, 0, 55)]],
			"upperarm.r": [[0.0, Vector3(0, 0, -10)], [1.60, Vector3(0, 0, -10), "lin"], [1.70, Vector3(-10, 0, -40), "out"], [2.5, Vector3(10, 0, -55)]],
			"lowerarm.l": [[0.0, Vector3(-10, 0, 0)], [1.70, Vector3(-30, 0, 0)], [2.5, Vector3(-5, 0, 0)]],
			"lowerarm.r": [[0.0, Vector3(-10, 0, 0)], [1.70, Vector3(-30, 0, 0)], [2.5, Vector3(-5, 0, 0)]],
			"hand.l": [[0.0, Z]],
			"hand.r": [[0.0, Z]],
			"upperleg.l": [[0.0, Vector3(-4, 0, 3)], [1.60, Vector3(-4, 0, 3), "lin"], [2.5, Vector3(20, 0, 5)]],
			"upperleg.r": [[0.0, Vector3(-4, 0, -3)], [1.60, Vector3(-4, 0, -3), "lin"], [2.5, Vector3(20, 0, -5)]],
			"lowerleg.l": [[0.0, Vector3(15, 0, 0)], [1.60, Vector3(15, 0, 0), "lin"], [2.5, Vector3(40, 0, 0)]],
			"lowerleg.r": [[0.0, Vector3(15, 0, 0)], [1.60, Vector3(15, 0, 0), "lin"], [2.5, Vector3(40, 0, 0)]],
			"foot.l": [[0.0, Z]],
			"foot.r": [[0.0, Z]],
		},
		"events": [
			{"t": 1.00, "kind": "sound", "id": "victim_plead"},
			{"t": 1.60, "kind": "sound", "id": "victim_cut"},
			{"t": 1.60, "kind": "kill_vox", "id": "stop_speech"},
			{"t": 1.62, "kind": "kill", "ragdoll_impulse": Vector3(0.0, 0.3, -1.5)},
		],
	},
}

const ALL = {"STOMP": STOMP, "KNIFE_STAB": KNIFE_STAB, "PISTOL_HEAD": PISTOL_HEAD, "RIFLE_BUTT": RIFLE_BUTT, "RIFLE_SHOT": RIFLE_SHOT}

#==CODE== (everything below is pure math helpers; the python stub check ignores it)

static func _ease(name, u: float) -> float:
	u = clampf(u, 0.0, 1.0)
	match str(name):
		"lin":
			return u
		"in":
			return u * u
		"out":
			return 1.0 - (1.0 - u) * (1.0 - u)
		"snap":
			var v: float = 1.0 - u
			return 1.0 - v * v * v * v
		"back":
			var c1: float = 1.70158
			var c3: float = c1 + 1.0
			var w: float = u - 1.0
			return 1.0 + c3 * w * w * w + c1 * w * w
		"hold":
			return 1.0 if u >= 1.0 else 0.0
		_:
			return u * u * (3.0 - 2.0 * u)

static func key_rot(key: Array) -> Quaternion:
	var r = key[1]
	if r is Quaternion:
		return (r as Quaternion).normalized()
	var v: Vector3 = r
	return Quaternion.from_euler(Vector3(deg_to_rad(v.x), deg_to_rad(v.y), deg_to_rad(v.z)))

static func _key_ease(key: Array):
	return key[2] if key.size() > 2 else null

static func _key_pos(key: Array) -> Vector3:
	if key.size() > 3 and key[3] is Vector3:
		return key[3]
	return Vector3.ZERO

# Locate the segment holding t. Returns [i0, i1, eased_u]; i0 == i1 when clamped to an end key.
static func _segment(keys: Array, t: float) -> Array:
	var n: int = keys.size()
	if n == 0:
		return [-1, -1, 0.0]
	if t <= float(keys[0][0]):
		return [0, 0, 0.0]
	if t >= float(keys[n - 1][0]):
		return [n - 1, n - 1, 0.0]
	for i in range(1, n):
		var k1: Array = keys[i]
		if t <= float(k1[0]):
			var k0: Array = keys[i - 1]
			var span: float = float(k1[0]) - float(k0[0])
			var u: float = 0.0 if span <= 0.0 else (t - float(k0[0])) / span
			return [i - 1, i, _ease(_key_ease(k1), u)]
	return [n - 1, n - 1, 0.0]

static func sample_bone(keys: Array, t: float) -> Quaternion:
	var seg: Array = _segment(keys, t)
	if seg[0] < 0:
		return Quaternion.IDENTITY
	var a: Quaternion = key_rot(keys[seg[0]])
	if seg[0] == seg[1]:
		return a
	return a.slerp(key_rot(keys[seg[1]]), float(seg[2])).normalized()

static var _rest_g: Dictionary = {}

# Optional: replace the baked REST_G with the live skeleton's global rest rotations (handles other rigs).
static func set_rest_from_skeleton(skel: Skeleton3D) -> void:
	_rest_g = {}
	for b in BONES:
		var idx: int = skel.find_bone(b)
		if idx >= 0:
			_rest_g[b] = skel.get_bone_global_rest(idx).basis.orthonormalized().get_rotation_quaternion()

# bone name -> Quaternion delta in the canonical skeleton-rest frame (see CONVENTIONS). Missing bones -> identity.
static func sample_canonical(track: Dictionary, t: float) -> Dictionary:
	var out: Dictionary = {}
	var bones: Dictionary = track["bones"]
	for b in BONES:
		out[b] = sample_bone(bones[b], t) if bones.has(b) else Quaternion.IDENTITY
	return out

# Loader entry point: bone name -> BONE-LOCAL Quaternion (MODE "delta": multiply onto the current/rest local pose).
static func sample(track: Dictionary, t: float) -> Dictionary:
	var canon: Dictionary = sample_canonical(track, t)
	var rg: Dictionary = _rest_g if not _rest_g.is_empty() else REST_G
	var out: Dictionary = {}
	for b in BONES:
		out[b] = to_local_offset(rg[b], canon[b]) if rg.has(b) else canon[b]
	return out

static func sample_body_pos(track: Dictionary, t: float) -> Vector3:
	var keys: Array = track["bones"]["body"]
	var seg: Array = _segment(keys, t)
	if seg[0] < 0:
		return Vector3.ZERO
	var a: Vector3 = _key_pos(keys[seg[0]])
	if seg[0] == seg[1]:
		return a
	return a.lerp(_key_pos(keys[seg[1]]), float(seg[2]))

# Events with t0 < t <= t1 (pass t0 = -1.0 on the first call to include events at 0.0).
static func events_in(track: Dictionary, t0: float, t1: float) -> Array:
	var out: Array = []
	for e in track["events"]:
		var et: float = float(e["t"])
		if et > t0 and et <= t1:
			out.append(e)
	return out

# Canonical delta -> bone-local extra rotation to right-multiply onto the rest (or current) local pose.
static func to_local_offset(rest_global: Quaternion, q: Quaternion) -> Quaternion:
	return (rest_global.inverse() * q * rest_global).normalized()

# Executor placement. victim_fwd = horizontal direction the standing victim faces (verify with probe A1).
# Returns {"pos": Vector3, "fwd": Vector3} in world space.
static func start_transform(victim_pos: Vector3, victim_fwd: Vector3, start: Dictionary) -> Dictionary:
	var f: Vector3 = Vector3(victim_fwd.x, 0.0, victim_fwd.z).normalized()
	var left: Vector3 = Vector3.UP.cross(f)
	var p: Vector3 = start["pos"]
	return {
		"pos": victim_pos + left * p.x + Vector3.UP * p.y + f * p.z,
		"fwd": f.rotated(Vector3.UP, deg_to_rad(float(start["yaw_deg"]))),
	}

# Thin scene helper (the only non-pure function). Writes sampled deltas onto a Skeleton3D, based on the REST pose
# (full override of those 14 bones; weight 0..1 blends from the rest pose). Call from a SkeletonModifier3D
# _process_modification or after the AnimationTree, like AimOffset does. Skips bones that do not exist.
# rots here are CANONICAL (use sample_canonical), converted with the live skeleton rest.
static func apply_to_skeleton(skel: Skeleton3D, rots: Dictionary, body_pos: Vector3, weight: float = 1.0) -> void:
	for b in BONES:
		var idx: int = skel.find_bone(b)
		if idx < 0 or not rots.has(b):
			continue
		var rest_local: Transform3D = skel.get_bone_rest(idx)
		var rest_g: Quaternion = skel.get_bone_global_rest(idx).basis.orthonormalized().get_rotation_quaternion()
		var off: Quaternion = Quaternion.IDENTITY.slerp(to_local_offset(rest_g, rots[b]), clampf(weight, 0.0, 1.0))
		skel.set_bone_pose_rotation(idx, rest_local.basis.orthonormalized().get_rotation_quaternion() * off)
		if b == "body":
			skel.set_bone_pose_position(idx, rest_local.origin + body_pos * clampf(weight, 0.0, 1.0))
