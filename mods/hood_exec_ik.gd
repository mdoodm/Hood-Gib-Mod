extends RefCounted
# hood_exec_ik.gd - pure-math helpers for the held-victim executions (pistol / rifle shot). Original work.
# Static funcs only, no class_name, no scene access: load("user://mods/hood_exec_ik.gd") and call the statics.
# Mirrored 1:1 by tools/check_exec_ik.py (python3 -I) which is the only thing that has run so far.
# NOTHING here has been seen in game: bone axis signs, PhysicalBone3D body_offset and joint behaviour are UNVERIFIED.
#
# FRAMES AND UNITS
# - World frame: Godot, metres, +Y up, gravity (0,-9.8,0). Velocities m/s, angular velocities rad/s, dt seconds.
# - "Executor frame" (canonical, same as hood_exec_anims.gd CONVENTIONS): +X = character's LEFT, +Y up, +Z = forward
#   (the direction the executor faces). Basis(left, UP, f) with left = UP.cross(f) (same as hood_exec.gd _snap_executor).
# - Yaw convention: hood_exec.gd calls player.set_look_angles(atan2(-f.x, -f.z), 0.0); aim_at returns "yaw" in that form.
# - Quaternions follow hood_exec_anims.gd: a "canonical" key is a world-aligned delta on the rest pose; D_child = D_parent * q_child;
#   the bone vector is D * (REST_G * (0,1,0)) * length. "local" = to_local_offset(REST_G, q) = rg^-1 * q * rg, i.e. the BONE-LOCAL
#   quaternion that ExecMod right-multiplies onto the current bone pose (MODE "delta", absolute=false).

# ---- 14-bone geometry, metres, read from BaseCharacterPSX.glb node data (rest pose, character frame, +X left) ----
const UPPER_ARM := 0.319            # shoulder -> elbow (upperarm origin -> lowerarm origin)
const FOREARM := 0.264              # elbow -> wrist (lowerarm origin -> hand origin)
const GRIP_FROM_WRIST := 0.07       # wrist -> palm grip point (ESTIMATE, not in the glb)
const THIGH := 0.425                # hip -> knee (0.960 -> 0.535)
const SHIN := 0.488                 # knee -> ankle (0.535 -> 0.047)
const SHOULDER_X := 0.186           # shoulder half width (upperarm origin x)
const HIP_X := 0.099                # hip half width
const SHOULDER_UP := 0.541          # body origin (y 0.968) -> shoulder line (y 1.509)
const SHOULDER_BACK := 0.074        # shoulder line is this far BEHIND the body origin (z -0.092 vs -0.018)
const HIP_UP := -0.008              # upperleg origin relative to body origin, y
const HIP_FWD := 0.005
const HEAD_UP_FROM_SHOULDER := 0.101   # head origin (y 1.610) above the shoulder line
const HEAD_FWD_FROM_SHOULDER := 0.044  # head origin is this far ahead of the shoulder line (z -0.048 vs -0.092)
const HEAD_CENTER_UP := 0.12        # head bone origin (neck base) -> skull centre along the head axis (ESTIMATE, verify with probe)
const REST_G_BODY := Quaternion(-0.0228, 0.0, 0.0, 0.99974)   # (normalised) from hood_exec_anims.gd REST_G (global rest rotation)
# Arm REST_G copied from hood_exec_anims.gd (derived from the glb by the project's tools): used for bone rest directions.
const REST_G := {
	"upperarm.l": Quaternion(-0.0005, -0.0082, 0.9897, -0.1429), "lowerarm.l": Quaternion(-0.0057, 0.0719, 0.9947, -0.0733), "hand.l": Quaternion(0.0048, 0.0877, 0.995, 0.0466),
	"upperarm.r": Quaternion(0.0005, -0.0082, 0.9897, 0.1429), "lowerarm.r": Quaternion(0.0057, 0.0719, 0.9947, 0.0733), "hand.r": Quaternion(-0.0048, 0.0877, 0.995, -0.0466),
}
const BONES := ["body", "head", "upperarm.l", "upperarm.r", "lowerarm.l", "lowerarm.r", "hand.l", "hand.r", "upperleg.l", "upperleg.r", "lowerleg.l", "lowerleg.r", "foot.l", "foot.r"]
const G := Vector3(0.0, -9.8, 0.0)

# Per-bone controller tuning: [omega rad/s (kp = omega^2), zeta (kd = 2*zeta*omega), max speed m/s, spin damping 1/s].
# Mass independent on purpose (velocity-level control); heavier bones just need a bigger impulse. zeta >= 1 = no oscillation.
const GAINS := {
	"body": [10.0, 1.15, 3.0, 8.0], "head": [9.0, 1.1, 4.0, 7.0],
	"upperarm.l": [8.0, 1.1, 4.0, 5.0], "upperarm.r": [8.0, 1.1, 4.0, 5.0],
	"lowerarm.l": [7.0, 1.1, 5.0, 5.0], "lowerarm.r": [7.0, 1.1, 5.0, 5.0],
	"hand.l": [6.0, 1.1, 5.0, 4.0], "hand.r": [6.0, 1.1, 5.0, 4.0],
	"upperleg.l": [8.0, 1.1, 4.0, 5.0], "upperleg.r": [8.0, 1.1, 4.0, 5.0],
	"lowerleg.l": [7.0, 1.1, 5.0, 5.0], "lowerleg.r": [7.0, 1.1, 5.0, 5.0],
	"foot.l": [6.0, 1.1, 5.0, 4.0], "foot.r": [6.0, 1.1, 5.0, 4.0],
}


# ================================================================================================================
# small math helpers
# ================================================================================================================
static func _flat(v: Vector3, fallback: Vector3) -> Vector3:
	var h := Vector3(v.x, 0.0, v.z)
	if h.length() < 1e-5:
		return fallback
	return h.normalized()


# shortest-arc rotation taking unit vector a onto unit vector b (own implementation: the engine constructor misbehaves for a ~ -b).
static func arc(a: Vector3, b: Vector3) -> Quaternion:
	var d: float = a.dot(b)
	if d < -0.999999:
		var ax: Vector3 = a.cross(Vector3.RIGHT)
		if ax.length() < 1e-3:
			ax = a.cross(Vector3.UP)
		ax = ax.normalized()
		return Quaternion(ax.x, ax.y, ax.z, 0.0)
	var c: Vector3 = a.cross(b)
	return Quaternion(c.x, c.y, c.z, 1.0 + d).normalized()


# canonical delta -> bone-local extra rotation (same as hood_exec_anims.gd to_local_offset)
static func to_local_offset(rest_global: Quaternion, q: Quaternion) -> Quaternion:
	return (rest_global.inverse() * q * rest_global).normalized()


static func gains_for(bone: String) -> Dictionary:
	var g: Array = GAINS.get(bone, [8.0, 1.1, 4.0, 5.0])
	var w: float = g[0]
	return {"kp": w * w, "kd": 2.0 * float(g[1]) * w, "max_speed": float(g[2]), "spin_k": float(g[3])}


# ================================================================================================================
# (1) held_targets: where every one of the 14 PhysicalBone3D origins should be for a limp victim held up by the collar.
# Inputs (world, metres): victim_hips_world / victim_head_world = CURRENT bone origins (diagnostics only: lean, distances),
#   hold_point_world = the point the executor's grabbing hand holds = the victim's COLLAR (shoulder line midpoint, upper back),
#   executor_forward (unit, horizontal enough), executor_right (unit, = -(UP.cross(forward))).
# victim_faces_executor: true = the victim hangs facing the executor (grabbed from the front), false = back to the executor.
# Result: {"pos": {bone: Vector3 world target}, "body_basis": Basis (character frame upright), "body_quat": Quaternion (character frame),
#   "body_quat_bone": Quaternion (body_quat * REST_G_BODY: use this for the PhysicalBone3D if its rest basis == the glb bone rest; UNVERIFIED,
#   calibrate: measure the bone's global quaternion at an upright moment and use the ratio), "head_quat": Quaternion (neck droop),
#   "head_center": Vector3 (skull centre target, for aiming), "collar_to_ankle": float (1.46 m), "torso_lean_deg": float, "hips_error": float,
#   "forward": Vector3 (victim forward in the world)}.
# Pose: torso vertical, head drooping 25 deg forward, arms hanging along gravity 6 deg splayed, legs hanging 3 deg splayed.
# HEIGHT: the collar target should be about 1.55 m above the floor so the toes are ~0.1 m off the ground (feet bone at 0.047 m at rest, ankle
#   to collar 1.46 m). Lower the hold point to let the toes drag.
# Use: each physics frame, for each bone b: r = pd_velocity(bone.global_position, pos[b], bone.linear_velocity, bone.mass, dt, kp, kd, vmax);
#   bone.apply_central_impulse(r.impulse). Ramp hold_point_world from the current collar position over ~0.6 s so there is no pop.
# ================================================================================================================
static func held_targets(victim_hips_world: Vector3, victim_head_world: Vector3, hold_point_world: Vector3, executor_forward: Vector3, executor_right: Vector3, victim_faces_executor: bool = true) -> Dictionary:
	var ef: Vector3 = _flat(executor_forward, Vector3(0.0, 0.0, -1.0))
	var vf: Vector3 = -ef if victim_faces_executor else ef
	# victim's left: UP.cross(vf). Executor left = -executor_right, so: facing the executor -> victim left == executor right.
	var vleft: Vector3 = Vector3.UP.cross(vf)
	var er: Vector3 = executor_right.normalized()
	if vleft.dot(er if victim_faces_executor else -er) < 0.0:
		vleft = -vleft      # trust executor_right if the two disagree (sign guard against a flipped forward)
	var up: Vector3 = Vector3.UP
	var collar: Vector3 = hold_point_world
	var body: Vector3 = collar - up * SHOULDER_UP + vf * SHOULDER_BACK
	var pos: Dictionary = {}
	pos["body"] = body
	var head_o: Vector3 = collar + up * HEAD_UP_FROM_SHOULDER + vf * (HEAD_FWD_FROM_SHOULDER + 0.03)
	pos["head"] = head_o
	var droop: float = deg_to_rad(25.0)
	var head_dir: Vector3 = up * cos(droop) + vf * sin(droop)
	var down: Vector3 = -up
	for s in [1.0, -1.0]:
		var sfx: String = ".l" if s > 0.0 else ".r"
		var out: Vector3 = vleft * s
		var sh: Vector3 = collar + out * SHOULDER_X
		var ad: Vector3 = (down * cos(deg_to_rad(6.0)) + out * sin(deg_to_rad(6.0)) - vf * 0.03).normalized()
		pos["upperarm" + sfx] = sh
		var elbow: Vector3 = sh + ad * UPPER_ARM
		pos["lowerarm" + sfx] = elbow
		pos["hand" + sfx] = elbow + ad * FOREARM
		var hip: Vector3 = body + up * HIP_UP + vf * HIP_FWD + out * HIP_X
		var ld: Vector3 = (down * cos(deg_to_rad(3.0)) + out * sin(deg_to_rad(3.0))).normalized()
		pos["upperleg" + sfx] = hip
		var knee: Vector3 = hip + ld * THIGH
		pos["lowerleg" + sfx] = knee
		pos["foot" + sfx] = knee + ld * SHIN
	var basis := Basis(vleft, up, vf)
	var q: Quaternion = basis.get_rotation_quaternion()
	var q_head: Quaternion = Quaternion(vleft, droop) * q     # +angle about victim-left tips "up" toward forward (left x up = forward)
	var cur_up: Vector3 = (victim_head_world - victim_hips_world)
	var lean: float = 0.0
	if cur_up.length() > 1e-4:
		lean = rad_to_deg(acos(clampf(cur_up.normalized().dot(up), -1.0, 1.0)))
	return {
		"pos": pos, "body_basis": basis, "body_quat": q, "body_quat_bone": q * REST_G_BODY, "head_quat": q_head,
		"head_center": head_o + head_dir * HEAD_CENTER_UP, "collar_to_ankle": SHOULDER_UP - HIP_UP + THIGH + SHIN,
		"torso_lean_deg": lean, "hips_error": victim_hips_world.distance_to(body), "forward": vf,
	}


# ================================================================================================================
# (2a) pd_velocity: critically damped spring toward a target, solved IMPLICITLY so it is stable at any dt and cannot overshoot for kd >= 2*sqrt(kp).
#   v' = (v + dt*kp*(target - x) + dt*kd*target_vel) / (1 + dt*kd + dt*dt*kp)      (implicit Euler of  a = kp*e - kd*(v - tv))
# cur_pos/target_pos metres, cur_vel m/s, mass kg, dt s, kp 1/s^2, kd 1/s, max_speed m/s (clamps |v'|), gravity m/s^2 vector (Vector3.ZERO disables
# the feed-forward that makes the bone hang exactly at the target; with it off the bone sags g/kp metres), lin_damp = the body's linear_damp (0.85),
# target_vel = velocity of a moving target (feed-forward, m/s).
# Result: {"v_des": desired velocity AFTER the next physics step, "impulse": Vector3 N*s for apply_central_impulse (includes mass, gravity
#   feed-forward and the engine damping 1/(1+c*dt)), "dv", "err": float metres, "clamped": bool, "spin_factor": float (see spin_factor)}.
# Engine step assumed: v1 = v + impulse/m; v2 = (v1 + g*dt) / (1 + lin_damp*dt); x += v2*dt (Jolt-like; UNVERIFIED for Godot's Jolt build).
# ================================================================================================================
static func pd_velocity(cur_pos: Vector3, target_pos: Vector3, cur_vel: Vector3, mass: float, dt: float, kp: float, kd: float, max_speed: float, gravity: Vector3 = G, lin_damp: float = 0.85, target_vel: Vector3 = Vector3.ZERO, spin_k: float = 5.0) -> Dictionary:
	var e: Vector3 = target_pos - cur_pos
	var den: float = 1.0 + dt * kd + dt * dt * kp
	var v_des: Vector3 = (cur_vel + e * (dt * kp) + target_vel * (dt * kd)) / den
	var clamped: bool = false
	if v_des.length() > max_speed:
		v_des = v_des.normalized() * max_speed
		clamped = true
	# the engine will turn v1 into v2 = (v1 + g dt)/(1 + c dt); we want v2 == v_des
	var v1: Vector3 = v_des * (1.0 + lin_damp * dt) - gravity * dt
	var dv: Vector3 = v1 - cur_vel
	return {"v_des": v_des, "impulse": dv * mass, "dv": dv, "err": e.length(), "clamped": clamped, "spin_factor": spin_factor(spin_k, dt)}


# (2b) spin damping advice: multiply bone.angular_velocity by this every physics frame (exp(-k dt); k from GAINS[bone][3]).
# k=8 body at 60 Hz -> 0.875/frame, at 120 Hz -> 0.936/frame (same decay per second). The engine already applies angular_damp 2.35 on top.
static func spin_factor(k: float, dt: float) -> float:
	return exp(-k * dt)


# (2c) orient_velocity: torque-free orientation hold. Returns the angular velocity (WORLD frame, rad/s) to ASSIGN to bone.angular_velocity.
# cur_quat / target_quat = world orientation of the bone (use body_quat_bone or the calibrated target), cur_ang = current angular velocity,
# dt s, kp 1/s^2, kd 1/s, max_w rad/s. Error = shortest rotation q_err = target * cur^-1 (world frame), rotation vector theta = axis*angle.
# Implicit solve: w' = (w + dt*kp*theta) / (1 + dt*kd + dt^2*kp); clamped to max_w. Result: {"w_des", "angle_deg", "clamped"}.
# Why not apply_torque_impulse: the inertia tensor is unknown (not exposed); assigning the velocity needs no inertia and is guarded in stock.
static func orient_velocity(cur_quat: Quaternion, target_quat: Quaternion, cur_ang: Vector3, dt: float, kp: float, kd: float, max_w: float) -> Dictionary:
	var qe: Quaternion = (target_quat * cur_quat.inverse()).normalized()
	if qe.w < 0.0:
		qe = Quaternion(-qe.x, -qe.y, -qe.z, -qe.w)
	var s: float = sqrt(qe.x * qe.x + qe.y * qe.y + qe.z * qe.z)
	var ang: float = 2.0 * atan2(s, qe.w)
	var theta := Vector3.ZERO
	if s > 1e-7:
		theta = Vector3(qe.x, qe.y, qe.z) / s * ang
	var den: float = 1.0 + dt * kd + dt * dt * kp
	var w: Vector3 = (cur_ang + theta * (dt * kp)) / den
	var clamped: bool = false
	if w.length() > max_w:
		w = w.normalized() * max_w
		clamped = true
	return {"w_des": w, "angle_deg": rad_to_deg(ang), "clamped": clamped}


# ================================================================================================================
# (3) aim_at: executor yaw + two-bone IK so the held weapon points from the grip at the target.
# muzzle_world = current world position of the weapon muzzle (used only to report how far the muzzle will move), target_world = skull centre,
# shoulder_world = world position of the AIMING arm's shoulder (upperarm bone origin) AT THE FINAL YAW. The yaw moves the shoulder, so call twice:
#   pass 1 with the current shoulder -> yaw; apply yaw (set_look_angles); pass 2 with the re-read shoulder -> IK. Yaw moves ~1 deg on pass 2 and < 0.2 deg on pass 3 (python check).
# arm_lengths = [upper, fore] or [upper, fore, grip_from_wrist] metres (defaults UPPER_ARM, FOREARM, GRIP_FROM_WRIST).
# mode: "pistol" (right hand, one-handed), "pistol_l" (left hand), "rifle" (right hand rear grip + left hand support on the same line).
# opts (all optional): "weapon_len" grip->muzzle metres (pistol 0.14, rifle 0.60), "gap" muzzle->target metres at the shot (0.04),
#   "reach" shoulder->grip metres (overrides the gap rule), "support_dist" left hand distance ahead of the rear grip (0.35),
#   "pitch_free": bool (unused, arms swing freely; the body is never pitched).
# The rule that places the hand: grip point G = S + u*reach, u = unit(target - S): the grip is ON the line shoulder->target; the hand bone is
#   aligned so its rest bone axis (REST_G*Y, the finger direction) lies along u (the weapon axis); the wrist is G - u*grip. Reach = gap rule:
#   reach = |T-S| - weapon_len - gap, clamped to [min_reach, max_reach]; when clamped, "clamped" is true, "reach_used" is what was used and
#   "stand_back_m" says how far the executor must step away from the target (positive) to make the wanted reach legal (0 when fine).
# Elbow pole: down and outward (right arm -X, left arm +X in the executor frame).
# Result: {"yaw", "facing", "u", "reachable", "clamped", "reach_wanted", "reach_used", "reach_min", "reach_max", "stand_back_m",
#   "muzzle_pred", "muzzle_shift", "muzzle_overshoot", "arms": {"r": {...}, "l": {...}}} where each arm = {"q_canonical": {bone: q}, "q_local": {bone: q},
#   "elbow", "wrist", "grip" (world), "line_err" (m, distance of the grip from the aim line), "support_shortened": bool}. Bones: upperarm.X lowerarm.X hand.X.
# SIGN CHOICES: (a) twist about each bone axis is not constrained (shortest arc from the REST_G direction), (b) the forearm quaternion is relative to
#   the upper arm (q_f = Du^-1 * Df), the hand relative to the forearm, matching D_child = D_parent * q_child, (c) the +angle direction is the engine's
#   right-handed Quaternion(axis, angle) with +X = left, so -X on a hanging arm swings it forward (consistent with the anims table).
# ================================================================================================================
static func aim_at(muzzle_world: Vector3, target_world: Vector3, shoulder_world: Vector3, arm_lengths: Array = [], mode: String = "pistol", opts: Dictionary = {}) -> Dictionary:
	var l1: float = UPPER_ARM
	var l2: float = FOREARM
	var lg: float = GRIP_FROM_WRIST
	if arm_lengths.size() >= 2:
		l1 = float(arm_lengths[0])
		l2 = float(arm_lengths[1])
	if arm_lengths.size() >= 3:
		lg = float(arm_lengths[2])
	var is_rifle: bool = (mode == "rifle")
	var aim_right: bool = (mode != "pistol_l")
	var weapon_len: float = float(opts.get("weapon_len", 0.60 if is_rifle else 0.14))
	var gap: float = float(opts.get("gap", 0.04))
	var support: float = float(opts.get("support_dist", 0.35))
	# yaw: face the target from the BODY AXIS (shoulder is 0.186 off the axis); fixed point because the offset depends on the facing
	var f: Vector3 = _flat(target_world - shoulder_world, Vector3(0.0, 0.0, -1.0))
	for i in range(4):
		var lft: Vector3 = Vector3.UP.cross(f)
		var c: Vector3 = shoulder_world + (lft * SHOULDER_X if aim_right else -lft * SHOULDER_X)
		f = _flat(target_world - c, f)
	var left: Vector3 = Vector3.UP.cross(f)
	var basis := Basis(left, Vector3.UP, f)
	var to_t: Vector3 = target_world - shoulder_world
	var dist: float = to_t.length()
	var u_w: Vector3 = to_t / maxf(dist, 1e-6)
	var u: Vector3 = basis.transposed() * u_w           # aim direction in the executor frame
	# reach limits for the aiming arm (grip distance from the shoulder)
	var reach_max: float = (l1 + l2) * 0.9995 + lg
	var reach_min: float = absf(l1 - l2) + 0.002 + lg
	var wanted: float = float(opts["reach"]) if opts.has("reach") else dist - weapon_len - gap
	var used: float = clampf(wanted, reach_min, reach_max)
	var clamped: bool = absf(used - wanted) > 1e-6
	# stand-back: moving the executor away from the target by s lengthens dist by s and the gap rule's wanted reach by s
	var stand_back: float = 0.0
	if not opts.has("reach"):
		if wanted < reach_min:
			stand_back = reach_min - wanted
		elif wanted > reach_max:
			stand_back = -(wanted - reach_max)    # negative: step TOWARD the target
	var arms: Dictionary = {}
	var side_a: String = "r" if aim_right else "l"
	var side_s: String = "l" if aim_right else "r"
	var sgn_a: float = -1.0 if aim_right else 1.0          # executor-frame x sign of the aiming shoulder relative to the body axis
	var grip_a: Vector3 = u * used                         # relative to the aiming shoulder (frame origin)
	arms[side_a] = _arm_ik(Vector3.ZERO, grip_a, u, sgn_a, l1, l2, lg, side_a)
	if is_rifle:
		# support hand: the same line, `support` ahead of the rear grip, shortened if the other arm cannot reach that far
		var s_sh: Vector3 = Vector3(-sgn_a * 2.0 * SHOULDER_X, 0.0, 0.0)     # other shoulder, executor frame
		var rmax: float = (l1 + l2) * 0.9995        # the WRIST must stay within this of the support shoulder
		var p0: Vector3 = grip_a - u * lg - s_sh
		var b: float = p0.dot(u)
		var cc: float = p0.dot(p0) - rmax * rmax
		var disc: float = b * b - cc
		var s_max: float = (-b + sqrt(maxf(disc, 0.0))) if disc > 0.0 else 0.0
		var s_use: float = minf(support, maxf(s_max, 0.0))
		var shortened: bool = s_use < support - 1e-6
		var g2: Vector3 = grip_a + u * s_use
		arms[side_s] = _arm_ik(s_sh, g2, u, -sgn_a, l1, l2, lg, side_s)
		var sa: Dictionary = arms[side_s]
		sa["support_shortened"] = shortened
		sa["support_used"] = s_use
	# convert positions to world
	for k in arms.keys():
		var a: Dictionary = arms[k]
		for key in ["elbow", "wrist", "grip"]:
			a[key] = shoulder_world + basis * (a[key] as Vector3)
		a["line_err"] = _line_dist(a["grip"], shoulder_world, u_w)
	var grip_world: Vector3 = (arms[side_a] as Dictionary)["grip"]
	var muzzle_pred: Vector3 = grip_world + u_w * weapon_len
	return {
		"yaw": atan2(-f.x, -f.z), "facing": f, "u": u_w, "reachable": not clamped, "clamped": clamped,
		"reach_wanted": wanted, "reach_used": used, "reach_min": reach_min, "reach_max": reach_max, "stand_back_m": stand_back,
		"muzzle_pred": muzzle_pred, "muzzle_shift": muzzle_pred.distance_to(muzzle_world),
		"muzzle_overshoot": (muzzle_pred - target_world).dot(u_w) > 0.0, "arms": arms,
	}


static func _line_dist(p: Vector3, a: Vector3, dir_unit: Vector3) -> float:
	var d: Vector3 = p - a
	return (d - dir_unit * d.dot(dir_unit)).length()


# Two-bone IK in the executor frame. s = shoulder, grip = grip point, u = weapon/finger axis (unit), outward_x = +1 left arm / -1 right arm.
static func _arm_ik(s: Vector3, grip: Vector3, u: Vector3, outward_x: float, l1: float, l2: float, lg: float, side: String) -> Dictionary:
	var sfx: String = "." + side
	var wrist: Vector3 = grip - u * lg
	var v: Vector3 = wrist - s
	var d: float = v.length()
	var dmax: float = (l1 + l2) * 0.9995
	var dmin: float = absf(l1 - l2) + 0.002
	var flag: bool = false
	if d > dmax or d < dmin:
		flag = true
		d = clampf(d, dmin, dmax)
	var ev: Vector3 = v.normalized() if v.length() > 1e-6 else u
	wrist = s + ev * d
	var pole: Vector3 = Vector3(outward_x * 0.35, -1.0, 0.0)
	var p: Vector3 = pole - ev * pole.dot(ev)
	if p.length() < 1e-5:
		p = ev.cross(Vector3.RIGHT)
	p = p.normalized()
	var a: float = (d * d + l1 * l1 - l2 * l2) / (2.0 * d)
	var h: float = sqrt(maxf(l1 * l1 - a * a, 0.0))
	var elbow: Vector3 = s + ev * a + p * h
	var du: Vector3 = (elbow - s).normalized()
	var df: Vector3 = (wrist - elbow).normalized()
	var rgu: Quaternion = (REST_G["upperarm" + sfx] as Quaternion).normalized()   # the stored values are rounded to 4 digits: normalise before rotating
	var rgf: Quaternion = (REST_G["lowerarm" + sfx] as Quaternion).normalized()
	var rgh: Quaternion = (REST_G["hand" + sfx] as Quaternion).normalized()
	var d0u: Vector3 = rgu * Vector3.UP
	var d0f: Vector3 = rgf * Vector3.UP
	var d0h: Vector3 = rgh * Vector3.UP
	var duq: Quaternion = arc(d0u, du)
	var dfq: Quaternion = arc(d0f, df)
	var dhq: Quaternion = arc(d0h, u)
	var qu: Quaternion = duq
	var qf: Quaternion = (duq.inverse() * dfq).normalized()
	var qh: Quaternion = (dfq.inverse() * dhq).normalized()
	var qc: Dictionary = {"upperarm" + sfx: qu, "lowerarm" + sfx: qf, "hand" + sfx: qh}
	var ql: Dictionary = {}
	for k in qc.keys():
		ql[k] = to_local_offset((REST_G[k] as Quaternion).normalized(), qc[k] as Quaternion)
	return {"q_canonical": qc, "q_local": ql, "elbow": elbow, "wrist": wrist, "grip": wrist + u * lg, "ik_clamped": flag, "support_shortened": false}


# ================================================================================================================
# (4) shot_geometry: ONE line for the lethal hit, the blood burst and the muzzle flash.
# muzzle_world = world position of the muzzle at the shot frame (weapon muzzle, or the predicted one from aim_at "muzzle_pred"),
# head_world = the victim's head position at the SAME frame. head_is_bone_origin: true when head_world is the head PhysicalBone3D origin
# (that is the NECK BASE, not the skull: the centre is HEAD_CENTER_UP along head_up); false when it is already the skull centre.
# Result: {"hit_from": muzzle (pass as apply_player_hit's hit_from: stock uses it as the SHOOTER position, npc.gd _attacker_for_hit measures
#   player distance to it), "shot_dir": unit muzzle->head (apply_player_hit's shot_dir), "fx_pos": head centre (blood burst / decal origin),
#   "exit_pos": the far side of the skull (exit wound / spray start), "blood_dir": = shot_dir, "flash_pos": muzzle, "dist": muzzle->head metres,
#   "valid": false when the muzzle is inside 0.01 m of the head (direction then falls back to `fallback_dir`)}.
# ================================================================================================================
static func shot_geometry(muzzle_world: Vector3, head_world: Vector3, head_is_bone_origin: bool = true, head_up: Vector3 = Vector3.UP, fallback_dir: Vector3 = Vector3(0.0, 0.0, -1.0)) -> Dictionary:
	var centre: Vector3 = head_world + head_up.normalized() * HEAD_CENTER_UP if head_is_bone_origin else head_world
	var d: Vector3 = centre - muzzle_world
	var dist: float = d.length()
	var valid: bool = dist > 0.01
	var dir: Vector3 = d / dist if valid else fallback_dir.normalized()
	return {"hit_from": muzzle_world, "shot_dir": dir, "fx_pos": centre, "exit_pos": centre + dir * 0.10, "blood_dir": dir, "flash_pos": muzzle_world, "dist": dist, "valid": valid}


# ================================================================================================================
# (5) SKELETON-SPACE IK (used in game since 2026-12-01). Works on the live Skeleton3D after the clip pose is written,
# in skeleton MODEL space (sk.get_bone_global_pose), so no rest-quaternion tables and no axis-sign guesses: every rotation is
# the shortest arc between two vectors measured on the posed skeleton. Points/directions passed in are model space
# (convert world -> model with sk.global_transform.affine_inverse() / basis.inverse()).
# ================================================================================================================
static func bone_q(sk: Skeleton3D, i: int) -> Quaternion:
	return sk.get_bone_global_pose(i).basis.orthonormalized().get_rotation_quaternion()


# rotate bone i so its MODEL-space rotation becomes q_delta * current (children follow)
static func rotate_bone_model(sk: Skeleton3D, i: int, q_delta: Quaternion) -> void:
	var qg: Quaternion = (q_delta * bone_q(sk, i)).normalized()
	var p: int = sk.get_bone_parent(i)
	var qp: Quaternion = bone_q(sk, p) if p >= 0 else Quaternion.IDENTITY
	sk.set_bone_pose_rotation(i, (qp.inverse() * qg).normalized())


# two-bone IK: put the origin of bone i_end (wrist) at target_m. pole_m = direction (model space) the elbow should bend toward.
# Returns {"clamped": bool, "err": metres (model units) between the wrist and the target after solving}.
static func two_bone(sk: Skeleton3D, i_up: int, i_lo: int, i_end: int, target_m: Vector3, pole_m: Vector3) -> Dictionary:
	var s: Vector3 = sk.get_bone_global_pose(i_up).origin
	var e: Vector3 = sk.get_bone_global_pose(i_lo).origin
	var w: Vector3 = sk.get_bone_global_pose(i_end).origin
	var l1: float = s.distance_to(e)
	var l2: float = e.distance_to(w)
	var to_t: Vector3 = target_m - s
	var d: float = to_t.length()
	var dmax: float = (l1 + l2) * 0.999
	var dmin: float = absf(l1 - l2) + 0.01
	var clamped: bool = d > dmax or d < dmin
	d = clampf(d, dmin, dmax)
	var dir: Vector3 = to_t.normalized() if to_t.length() > 1e-5 else (w - s).normalized()
	var p: Vector3 = pole_m - dir * pole_m.dot(dir)
	if p.length() < 1e-4:
		p = dir.cross(Vector3.RIGHT)
	p = p.normalized()
	var a: float = (d * d + l1 * l1 - l2 * l2) / (2.0 * d)
	var h: float = sqrt(maxf(l1 * l1 - a * a, 0.0))
	var elbow: Vector3 = s + dir * a + p * h
	var wrist: Vector3 = s + dir * d
	rotate_bone_model(sk, i_up, arc((e - s).normalized(), (elbow - s).normalized()))
	var e2: Vector3 = sk.get_bone_global_pose(i_lo).origin
	var w2: Vector3 = sk.get_bone_global_pose(i_end).origin
	rotate_bone_model(sk, i_lo, arc((w2 - e2).normalized(), (wrist - e2).normalized()))
	return {"clamped": clamped, "err": sk.get_bone_global_pose(i_end).origin.distance_to(target_m)}


# turn bone i (the hand) about its own origin so the line {point_local + s*axis_local} (e.g. the weapon muzzle and barrel, given in
# the hand bone frame, s >= 0) passes through target_m. Closed form: the hand-frame point Q = p + s*a with |Q| = |target - origin| is
# the point that must land on the target, so ONE shortest-arc rotation taking (basis*Q) onto (target - origin) solves it exactly
# (no solution when the target is nearer the hand than the barrel's side offset: then the closest Q is used).
# Returns the residual angle in degrees between the barrel and the muzzle->target line, measured after the rotation.
static func aim_bone(sk: Skeleton3D, i: int, point_local: Vector3, axis_local: Vector3, target_m: Vector3, _iters: int = 1) -> float:
	var hx: Transform3D = sk.get_bone_global_pose(i)
	var to_t: Vector3 = target_m - hx.origin
	var dd: float = to_t.length()
	if dd < 1e-4:
		return 0.0
	var bs: Basis = hx.basis
	var sx: Vector3 = bs.get_scale()
	var p: Vector3 = point_local * sx          # bone basis may carry the rig scale: work in model units
	var a: Vector3 = (axis_local * sx).normalized()
	var pa: float = p.dot(a)
	var disc: float = pa * pa - p.length_squared() + dd * dd
	var s: float = maxf(-pa + sqrt(maxf(disc, 0.0)), 0.0)
	var q_hand: Vector3 = p + a * s
	var q_model: Vector3 = (bs.orthonormalized() * q_hand).normalized()
	rotate_bone_model(sk, i, arc(q_model, to_t / dd))
	var hx2: Transform3D = sk.get_bone_global_pose(i)
	return rad_to_deg((hx2.basis * axis_local).normalized().angle_to((target_m - hx2 * point_local).normalized()))


# rigid-body velocity drive toward a target transform (world). Returns {"v": linear velocity, "w": angular velocity, "err": m, "ang": deg}.
# kl/ka 1/s, max_v m/s, max_w rad/s, ff = feed-forward linear velocity (the target's own velocity).
static func drive_to(cur: Transform3D, tgt: Transform3D, kl: float, ka: float, max_v: float, max_w: float, ff: Vector3 = Vector3.ZERO) -> Dictionary:
	var e: Vector3 = tgt.origin - cur.origin
	var v: Vector3 = (e * kl + ff).limit_length(max_v)
	var qc: Quaternion = cur.basis.orthonormalized().get_rotation_quaternion()
	var qt: Quaternion = tgt.basis.orthonormalized().get_rotation_quaternion()
	var qe: Quaternion = (qt * qc.inverse()).normalized()
	if qe.w < 0.0:
		qe = -qe
	var s: float = Vector3(qe.x, qe.y, qe.z).length()
	var ang: float = 2.0 * atan2(s, qe.w)
	var w := Vector3.ZERO
	if s > 1e-6:
		w = (Vector3(qe.x, qe.y, qe.z) / s * ang * ka).limit_length(max_w)
	return {"v": v, "w": w, "err": e.length(), "ang": rad_to_deg(ang)}


# two-bone IK that keeps the elbow a PURE HINGE (2026-12-01, replaces the free shortest-arc two_bone for the arms):
# 1) bend the elbow about its CURRENT hinge axis (upper x fore, i.e. the plane the clip already bends in) to the law-of-cosines angle,
#    clamped to [min_bend, max_bend] deg (0 = straight); 2) swing the whole chain at the shoulder so the wrist lands on the target;
# 3) swivel the chain about the shoulder->wrist axis so the elbow points toward pole_m. Steps 2-3 rotate the chain rigidly, so the elbow
# never twists or bends sideways. Returns {"clamped", "err" (model units), "bend_deg"}.
static func two_bone_hinge(sk: Skeleton3D, i_up: int, i_lo: int, i_end: int, target_m: Vector3, pole_m: Vector3, min_bend: float = 4.0, max_bend: float = 145.0) -> Dictionary:
	var s: Vector3 = sk.get_bone_global_pose(i_up).origin
	var e: Vector3 = sk.get_bone_global_pose(i_lo).origin
	var w: Vector3 = sk.get_bone_global_pose(i_end).origin
	var l1: float = s.distance_to(e)
	var l2: float = e.distance_to(w)
	var dt: float = (target_m - s).length()
	var d: float = clampf(dt, absf(l1 - l2) + 0.01, (l1 + l2) * 0.999)
	var a: Vector3 = (e - s).normalized()
	var b: Vector3 = (w - e).normalized()
	var cur: float = a.angle_to(b)
	var want: float = acos(clampf((d * d - l1 * l1 - l2 * l2) / (2.0 * l1 * l2), -1.0, 1.0))
	want = clampf(want, deg_to_rad(min_bend), deg_to_rad(max_bend))
	var hx: Vector3 = a.cross(b)
	if hx.length() < 1e-3:
		hx = pole_m.cross(a)            # straight arm in the clip: bend away from the pole (the elbow then points at it)
	if hx.length() > 1e-6:
		rotate_bone_model(sk, i_lo, Quaternion(hx.normalized(), want - cur))
	var w2: Vector3 = sk.get_bone_global_pose(i_end).origin
	if (target_m - s).length() > 1e-4 and (w2 - s).length() > 1e-4:
		rotate_bone_model(sk, i_up, arc((w2 - s).normalized(), (target_m - s).normalized()))
	var n: Vector3 = (sk.get_bone_global_pose(i_end).origin - s).normalized()
	var pe: Vector3 = sk.get_bone_global_pose(i_lo).origin - s
	pe -= n * pe.dot(n)
	var pp: Vector3 = pole_m - n * pole_m.dot(n)
	if pe.length() > 1e-4 and pp.length() > 1e-4:
		rotate_bone_model(sk, i_up, Quaternion(n, pe.signed_angle_to(pp, n)))
	return {"clamped": absf(dt - d) > 1e-4 or absf(want - acos(clampf((d * d - l1 * l1 - l2 * l2) / (2.0 * l1 * l2), -1.0, 1.0))) > 1e-4,
		"err": sk.get_bone_global_pose(i_end).origin.distance_to(target_m), "bend_deg": rad_to_deg(want)}


# set the hand's MODEL rotation to rh while keeping the wrist natural: the twist of (rh vs a straight wrist) about the forearm axis is
# moved into the forearm (pronation, clamped to max_twist deg; the wrist position does not move), the remaining swing is the wrist bend.
# "Straight wrist" = the hand's rest local rotation. Returns {"wrist_deg": wrist bend left, "twist_deg": forearm twist applied}.
static func hand_to(sk: Skeleton3D, i_lo: int, i_hand: int, rh: Quaternion, max_twist: float = 80.0, neutral_local: Quaternion = Quaternion(0, 0, 0, 0)) -> Dictionary:
	# neutral_local: the wrist pose that counts as "straight" (local rotation); default the rest pose. hood_exec.gd passes the game's own
	# third-person hold pose for the drawn weapon, captured before the clip starts, so the grip stays as the game's animations hold it.
	var neutral: Quaternion = neutral_local.normalized() if neutral_local.length_squared() > 0.5 else sk.get_bone_rest(i_hand).basis.orthonormalized().get_rotation_quaternion()
	var ax: Vector3 = (sk.get_bone_global_pose(i_hand).origin - sk.get_bone_global_pose(i_lo).origin).normalized()
	var nq: Quaternion = (bone_q(sk, i_lo) * neutral).normalized()
	var dq: Quaternion = (rh * nq.inverse()).normalized()
	if dq.w < 0.0:
		dq = -dq
	var tw_ang: float = 2.0 * atan2(Vector3(dq.x, dq.y, dq.z).dot(ax), dq.w)
	tw_ang = clampf(wrapf(tw_ang, -PI, PI), -deg_to_rad(max_twist), deg_to_rad(max_twist))
	if absf(tw_ang) > 1e-4:
		rotate_bone_model(sk, i_lo, Quaternion(ax, tw_ang))
	var p: int = sk.get_bone_parent(i_hand)
	sk.set_bone_pose_rotation(i_hand, (bone_q(sk, p).inverse() * rh).normalized())
	var nq2: Quaternion = (bone_q(sk, i_lo) * neutral).normalized()
	return {"wrist_deg": rad_to_deg(nq2.angle_to(rh)), "twist_deg": rad_to_deg(tw_ang)}


# pose for a held weapon: hand rotation that keeps the weapon upright (Muzzle +Y toward up_m) with the barrel (Muzzle +Z) along d_m.
# m_in_hand = Muzzle transform in the hand frame. Returns the hand MODEL rotation.
static func weapon_hand_rot(d_m: Vector3, up_m: Vector3, m_in_hand: Transform3D) -> Quaternion:
	var d: Vector3 = d_m.normalized()
	var y: Vector3 = (up_m - d * up_m.dot(d)).normalized()
	var rm := Basis(y.cross(d), y, d)
	return (rm * m_in_hand.basis.orthonormalized().inverse()).orthonormalized().get_rotation_quaternion()


# ---------------------------------------------------------------------------------------------------------------------------------
# solve_weapon_arm: right arm + hand so the held weapon's barrel (Muzzle +Z, given as m_in_hand = Muzzle transform in the hand bone
# frame) points at target_m. MODEL space throughout. Writes the arm bones (upperarm, lowerarm, hand = rb[0..2]).
# opts: "up" (model up, unit), "down_out" (unit, the natural elbow side: down + outward), "gap" (muzzle -> target, model units),
#   "mode" "pistol" | "rifle", "pocket" (rifle: butt point target, model), "stock" (rifle: butt point in the Muzzle frame),
#   "twist_max" deg (forearm pronation/supination limit), "bend_min"/"bend_max" deg (elbow).
# Method (all measured on the live skeleton, no axis-sign constants):
#   pistol: STRAIGHT WRIST by construction. The elbow is put on the intersection circle of the sphere |E-S| = upper-arm length and the
#     sphere |T-E| = forearm + hand-to-muzzle + gap (forearm, hand and barrel in one line), at the point most toward "down_out"; the
#     barrel direction is then T - E. If the target is too near/far the gap is shortened/lengthened (logged as gap_used).
#   rifle: butt in the shoulder pocket, weapon upright, barrel at the target; the wrist position follows from the weapon.
#   Both: hinge two-bone IK to that wrist; the elbow swivel (rotation about the shoulder->wrist axis) is searched in 15 deg steps for the
#     smallest wrist deviation, with a penalty for raising the elbow above the shoulder; hand set to the weapon rotation with its twist
#     moved into the forearm (limited); residual barrel error removed by turning the hand.
# Returns {"gap_used", "bend_deg", "wrist_deg", "twist_deg", "swivel_deg", "elbow_drop" (model units the elbow is below the shoulder),
#   "clamped", "err", "barrel_res_deg"}.
static func _swing_twist_dev(sk: Skeleton3D, i_lo: int, i_hand: int, rh: Quaternion, neutral: Quaternion, twist_max: float) -> float:
	# wrist deviation (deg) that would remain after moving up to twist_max of the twist into the forearm (no writes)
	var ax: Vector3 = (sk.get_bone_global_pose(i_hand).origin - sk.get_bone_global_pose(i_lo).origin).normalized()
	var nq: Quaternion = (bone_q(sk, i_lo) * neutral).normalized()
	var dq: Quaternion = (rh * nq.inverse()).normalized()
	if dq.w < 0.0:
		dq = -dq
	var tw: float = wrapf(2.0 * atan2(Vector3(dq.x, dq.y, dq.z).dot(ax), dq.w), -PI, PI)
	var use: float = clampf(tw, -deg_to_rad(twist_max), deg_to_rad(twist_max))
	var nq2: Quaternion = (Quaternion(ax, use) * nq).normalized()
	return rad_to_deg(nq2.angle_to(rh))


static func solve_weapon_arm(sk: Skeleton3D, rb: Array, m_in_hand: Transform3D, target_m: Vector3, opts: Dictionary) -> Dictionary:
	var up: Vector3 = opts.get("up", Vector3.UP)
	var dout: Vector3 = (opts.get("down_out", Vector3.DOWN) as Vector3).normalized()
	var twist_max: float = float(opts.get("twist_max", 85.0))
	var s: Vector3 = sk.get_bone_global_pose(rb[0]).origin
	var l1: float = s.distance_to(sk.get_bone_global_pose(rb[1]).origin)
	var hsc: Vector3 = sk.get_bone_global_pose(rb[2]).basis.get_scale()
	var neutral: Quaternion = sk.get_bone_rest(rb[2]).basis.orthonormalized().get_rotation_quaternion()
	if opts.get("neutral") is Quaternion and (opts["neutral"] as Quaternion).length_squared() > 0.5:
		neutral = (opts["neutral"] as Quaternion).normalized()     # "straight" wrist = the game's own hold pose for this weapon
	var hro: Vector3 = sk.get_bone_rest(rb[2]).origin
	var l2: float = hro.length() * sk.get_bone_global_pose(rb[1]).basis.get_scale().y
	var mz: Vector3 = m_in_hand.origin * hsc
	var gap: float = float(opts.get("gap", 0.15))
	var rhq: Quaternion
	var wpos: Vector3
	var gap_used := gap
	if String(opts.get("mode", "pistol")) == "rifle" and opts.has("pocket") and opts.has("stock"):
		var pocket: Vector3 = opts["pocket"]
		var d: Vector3 = (target_m - pocket).normalized()
		rhq = weapon_hand_rot(d, up, m_in_hand)
		wpos = pocket - Basis(rhq) * ((m_in_hand * (opts["stock"] as Vector3)) * hsc)
		gap_used = -1.0
	else:
		var lm: float = mz.length()
		var dd: float = s.distance_to(target_m)
		var n: Vector3 = (target_m - s) / maxf(dd, 1e-5)
		var lf: float = l2 + lm + gap
		if lf > dd + l1 - 1e-3:            # too close: shorten the gap (min 0.06)
			gap_used = maxf(dd + l1 - 1e-3 - l2 - lm, 0.06)
		elif lf < dd - l1 + 1e-3:          # too far: the arm points straight at it, the gap grows
			gap_used = dd - l1 + 1e-3 - l2 - lm
		lf = l2 + lm + gap_used
		var e: Vector3
		if lf > dd + l1 or lf < absf(dd - l1):
			e = s + n * l1
		else:
			var a: float = (dd * dd + l1 * l1 - lf * lf) / (2.0 * dd)
			var h: float = sqrt(maxf(l1 * l1 - a * a, 0.0))
			var pp: Vector3 = dout - n * dout.dot(n)
			pp = pp.normalized() if pp.length() > 1e-4 else n.cross(up).normalized()
			e = s + n * a + pp * h
		var d2: Vector3 = (target_m - e).normalized()
		rhq = weapon_hand_rot(d2, up, m_in_hand)
		wpos = target_m - d2 * gap_used - Basis(rhq) * mz
	# hinge IK + swivel search (dry runs, then the best one for real)
	var saved: Array = []
	for i in rb:
		saved.append(sk.get_bone_pose_rotation(i))
	var axis: Vector3 = (wpos - s).normalized()
	var base: Vector3 = dout - axis * dout.dot(axis)
	if base.length() < 1e-4:
		base = axis.cross(up)
	base = base.normalized()
	var best := 1e9
	var best_ang := 0.0
	for k in range(-6, 7):
		var ang: float = deg_to_rad(15.0 * k)
		for j in rb.size():
			sk.set_bone_pose_rotation(rb[j], saved[j])
		two_bone_hinge(sk, rb[0], rb[1], rb[2], wpos, base.rotated(axis, ang), float(opts.get("bend_min", 4.0)), float(opts.get("bend_max", 145.0)))
		var dev: float = _swing_twist_dev(sk, rb[1], rb[2], rhq, neutral, twist_max)
		var el: Vector3 = sk.get_bone_global_pose(rb[1]).origin
		var rise: float = maxf((el - s).dot(up), 0.0) / maxf(l1, 1e-4)
		var cost: float = dev + 60.0 * rise + 0.5 * absf(15.0 * k)
		if cost < best:
			best = cost
			best_ang = ang
	for j in rb.size():
		sk.set_bone_pose_rotation(rb[j], saved[j])
	var r: Dictionary = two_bone_hinge(sk, rb[0], rb[1], rb[2], wpos, base.rotated(axis, best_ang), float(opts.get("bend_min", 4.0)), float(opts.get("bend_max", 145.0)))
	var hres: Dictionary = hand_to(sk, rb[1], rb[2], rhq, twist_max, neutral)
	var hx: Transform3D = sk.get_bone_global_pose(rb[2])
	var res: float = rad_to_deg((hx.basis * m_in_hand.basis.z).normalized().angle_to(target_m - hx * m_in_hand.origin))
	if res > 0.5:
		res = aim_bone(sk, rb[2], m_in_hand.origin, m_in_hand.basis.z.normalized(), target_m)
	var el2: Vector3 = sk.get_bone_global_pose(rb[1]).origin
	return {"gap_used": gap_used, "bend_deg": r["bend_deg"], "wrist_deg": _swing_twist_dev(sk, rb[1], rb[2], bone_q(sk, rb[2]), neutral, 0.0),
		"twist_deg": hres["twist_deg"], "swivel_deg": rad_to_deg(best_ang), "elbow_drop": -(el2 - s).dot(up), "clamped": r["clamped"],
		"err": sk.get_bone_global_pose(rb[2]).origin.distance_to(wpos), "barrel_res_deg": res}


# ---------------------------------------------------------------------------------------------------------------------------------
# SUPPORT-HAND GRIP (2026-12-01): the left hand wraps a rifle foregrip: palm up under the barrel, fingers across it toward the far
# (right) side and a little forward, thumb along the near (left) side pointing at the muzzle. The hands are single bones (no fingers),
# so the grip is an ORIENTATION of the whole hand plus a palm contact point.
# HAND FRAME (fact, from the rig glb mesh): finger axis = hand local +Y (wrist -> fingertips, 0.19 m); the hand is thinnest along
#   local X (0.066 m); the thumb vertices lie on the +X side of hand.l and on the -X side of hand.r, pointing along local +Z.
#   So the PALM NORMAL is local +X on hand.l and local -X on hand.r (rest pose, arms hanging: both palms face the thighs, thumbs forward).
#   palm_sign = +1 uses this convention; -1 flips the palm (use it only if the live check reads the back of the hand against the barrel).
# ---------------------------------------------------------------------------------------------------------------------------------
const PALM_POINT_L := Vector3(0.032, 0.070, 0.008)  # hand.l palm surface centre, hand-local metres (mesh: palm face x 0.030-0.035, y 0.04-0.10)
const FOREGRIP_RADIUS := 0.025                      # barrel axis -> underside of the handguard, metres (ESTIMATE, not measured on the weapon)


# the model-space direction that was v_rest_m in the rest pose, carried along by bone i's rotation since rest
static func carried_axis(sk: Skeleton3D, i: int, v_rest_m: Vector3) -> Vector3:
	var cur: Basis = sk.get_bone_global_pose(i).basis.orthonormalized()
	var rest: Basis = sk.get_bone_global_rest(i).basis.orthonormalized()
	return (cur * (rest.inverse() * v_rest_m)).normalized()


# Hand MODEL rotation (hand.l) for a support grip under a barrel. barrel_m = barrel direction (rear -> muzzle), gun_up_m = the weapon's
# top (Muzzle +Y), finger_fwd_deg = fingers turned from straight across the barrel toward the muzzle (0 = across, 90 = along it),
# finger_up = how far the finger axis tips up the far side of the barrel (the wrap), palm_sign = see the convention above.
static func grip_hand_rot(barrel_m: Vector3, gun_up_m: Vector3, finger_fwd_deg: float = 40.0, finger_up: float = 0.25, palm_sign: float = 1.0) -> Quaternion:
	var bz: Vector3 = barrel_m.normalized()
	var g: Vector3 = gun_up_m - bz * gun_up_m.dot(bz)
	if g.length() < 1e-4:
		g = Vector3.UP - bz * bz.y
	g = g.normalized()
	var right: Vector3 = bz.cross(g)                    # the shooter's right side of the barrel (+X = left convention)
	var a: float = deg_to_rad(finger_fwd_deg)
	var y: Vector3 = (right * cos(a) + bz * sin(a) + g * finger_up).normalized()
	var pn: Vector3 = -g if palm_sign < 0.0 else g      # local +X must point here so that the palm faces the barrel
	var x: Vector3 = (pn - y * pn.dot(y)).normalized()
	return Basis(x, y, x.cross(y)).orthonormalized().get_rotation_quaternion()


# Left arm + hand onto a foregrip. MODEL space. lb = [upperarm.l, lowerarm.l, hand.l] bone ids; grip_axis_m = the point ON the barrel
# axis where the hand holds; barrel_m / gun_up_m as in grip_hand_rot.
# opts: "palm_sign" (1.0), "finger_fwd_deg" (40), "finger_up" (0.25), "radius" (FOREGRIP_RADIUS, model units), "pole" (elbow side,
#   model; default down), "up" (model up), "twist_max" (85), "bend_min"/"bend_max" (4/150), "palm_point" (hand-local, PALM_POINT_L).
# Method: wanted hand rotation from grip_hand_rot; wrist target = (grip point - gun_up * radius) - R * palm_point; hinge two-bone IK to
# that wrist with the elbow swivel searched in 15 deg steps for the smallest wrist deviation (elbow above the shoulder penalised); then
# hand_to moves the twist into the forearm (supination, clamped) and sets the hand rotation exactly.
# Returns {"err": palm contact miss (model units), "wrist_err", "bend_deg", "wrist_deg" (vs the rest wrist), "twist_deg", "swivel_deg",
#   "clamped", "palm_up": palm normal . gun up (want > 0.8), "fingers_across": finger axis . shooter's right (want > 0.5),
#   "palm_point_m": the palm contact point after solving}.
static func solve_support_grip(sk: Skeleton3D, lb: Array, grip_axis_m: Vector3, barrel_m: Vector3, gun_up_m: Vector3, opts: Dictionary = {}) -> Dictionary:
	var ps: float = -1.0 if float(opts.get("palm_sign", 1.0)) < 0.0 else 1.0
	var rh: Quaternion = grip_hand_rot(barrel_m, gun_up_m, float(opts.get("finger_fwd_deg", 40.0)), float(opts.get("finger_up", 0.25)), ps)
	var bz: Vector3 = barrel_m.normalized()
	var g: Vector3 = gun_up_m - bz * gun_up_m.dot(bz)
	g = g.normalized() if g.length() > 1e-4 else (Vector3.UP - bz * bz.y).normalized()
	var hsc: Vector3 = sk.get_bone_global_pose(lb[2]).basis.get_scale()
	var pp: Vector3 = opts.get("palm_point", PALM_POINT_L)
	pp.x = absf(pp.x) * ps
	var contact: Vector3 = grip_axis_m - g * float(opts.get("radius", FOREGRIP_RADIUS))
	var wpos: Vector3 = contact - Basis(rh) * (pp * hsc)
	var up: Vector3 = opts.get("up", Vector3.UP)
	var pole: Vector3 = opts.get("pole", Vector3.DOWN)
	var twist_max: float = float(opts.get("twist_max", 85.0))
	var bmin: float = float(opts.get("bend_min", 4.0))
	var bmax: float = float(opts.get("bend_max", 150.0))
	var neutral: Quaternion = sk.get_bone_rest(lb[2]).basis.orthonormalized().get_rotation_quaternion()
	var s: Vector3 = sk.get_bone_global_pose(lb[0]).origin
	var l1: float = s.distance_to(sk.get_bone_global_pose(lb[1]).origin)
	var saved: Array = []
	for i in lb:
		saved.append(sk.get_bone_pose_rotation(i))
	var axis: Vector3 = (wpos - s).normalized()
	var base: Vector3 = pole - axis * pole.dot(axis)
	if base.length() < 1e-4:
		base = axis.cross(up)
	base = base.normalized()
	var best := 1e9
	var best_ang := 0.0
	for k in range(-6, 7):
		var ang: float = deg_to_rad(15.0 * k)
		for j in lb.size():
			sk.set_bone_pose_rotation(lb[j], saved[j])
		two_bone_hinge(sk, lb[0], lb[1], lb[2], wpos, base.rotated(axis, ang), bmin, bmax)
		var dev: float = _swing_twist_dev(sk, lb[1], lb[2], rh, neutral, twist_max)
		var rise: float = maxf((sk.get_bone_global_pose(lb[1]).origin - s).dot(up), 0.0) / maxf(l1, 1e-4)
		var cost: float = dev + 60.0 * rise + 0.5 * absf(15.0 * k)
		if cost < best:
			best = cost
			best_ang = ang
	for j in lb.size():
		sk.set_bone_pose_rotation(lb[j], saved[j])
	var r: Dictionary = two_bone_hinge(sk, lb[0], lb[1], lb[2], wpos, base.rotated(axis, best_ang), bmin, bmax)
	var hres: Dictionary = hand_to(sk, lb[1], lb[2], rh, twist_max, neutral)
	var hx: Transform3D = sk.get_bone_global_pose(lb[2])
	var hb: Basis = hx.basis.orthonormalized()
	var pm: Vector3 = hx * pp
	return {"err": pm.distance_to(contact), "wrist_err": hx.origin.distance_to(wpos), "bend_deg": r["bend_deg"],
		"wrist_deg": _swing_twist_dev(sk, lb[1], lb[2], bone_q(sk, lb[2]), neutral, 0.0), "twist_deg": hres["twist_deg"],
		"swivel_deg": rad_to_deg(best_ang), "clamped": r["clamped"], "palm_up": (hb.x * ps).dot(g), "fingers_across": hb.y.dot(bz.cross(g)),
		"palm_point_m": pm}


# ---------------------------------------------------------------------------------------------------------------------------------
# KNEE GUARD (2026-12-01): repairs a leg whose knee bends backwards. MODEL space, measured on the posed skeleton.
# Fires when the leg is bent more than min_bend deg AND either
#   "hyperextended": the shin is bent the wrong way about the thigh's knee hinge axis (the rest +X carried by the thigh; fact on this
#      rig: a correct knee bend turns the shin about +X, the ankle goes back), or
#   "knee behind": the knee lies behind the hip->ankle line relative to the pelvis forward (tipped 0.3 up) AND either behind it relative
#      to the toe direction or the toes themselves point backwards against the pelvis (a leg rolled about its own axis, e.g. by a leg IK
#      solve with a backward pole, carries the foot round with it).
# Repair: the shin is put back to its rest pose relative to the thigh (no shin twist), bent the right way about the hinge to keep the
# hip-ankle distance, the chain is swung back so the ankle lands where it was, swivelled so the knee points toward the pelvis forward
# (and the toes when they agree), and the foot keeps its previous MODEL rotation (the sole does not move) unless its toes pointed
# backwards, in which case it keeps its LOCAL rotation and follows the repaired shin.
# Returns {"fired", "why", "bend_deg", "knee_dot" (knee direction . pelvis reference before), "toe_dot", "err" (ankle shift, model units)}.
static func knee_guard(sk: Skeleton3D, i_up: int, i_lo: int, i_ft: int, min_bend: float = 10.0, up_m: Vector3 = Vector3.UP) -> Dictionary:
	var hip: Vector3 = sk.get_bone_global_pose(i_up).origin
	var knee: Vector3 = sk.get_bone_global_pose(i_lo).origin
	var ank: Vector3 = sk.get_bone_global_pose(i_ft).origin
	var a: Vector3 = knee - hip
	var b: Vector3 = ank - knee
	if a.length() < 1e-5 or b.length() < 1e-5 or (ank - hip).length() < 1e-5:
		return {"fired": false, "why": "", "bend_deg": 0.0, "knee_dot": 1.0, "toe_dot": 1.0, "err": 0.0}
	var bend: float = rad_to_deg(a.angle_to(b))
	var flex: float = a.normalized().cross(b.normalized()).dot(carried_axis(sk, i_up, Vector3(1, 0, 0)))
	var n: Vector3 = (ank - hip).normalized()
	var kp: Vector3 = a - n * a.dot(n)
	var pel: int = sk.get_bone_parent(i_up)
	var fwd: Vector3 = carried_axis(sk, pel, Vector3(0, 0, 1)) if pel >= 0 else Vector3(0, 0, 1)
	fwd -= up_m * fwd.dot(up_m)
	fwd = fwd.normalized() if fwd.length() > 1e-3 else Vector3(0, 0, 1)
	var ref: Vector3 = (fwd + up_m * 0.3).normalized()
	var toe: Vector3 = carried_axis(sk, i_ft, Vector3(0, 0, 1))
	var refp: Vector3 = ref - n * ref.dot(n)
	var toep: Vector3 = toe - n * toe.dot(n)
	var kd: float = kp.normalized().dot(refp.normalized()) if (kp.length() > 1e-4 and refp.length() > 1e-3) else 1.0
	var td: float = kp.normalized().dot(toep.normalized()) if (kp.length() > 1e-4 and toep.length() > 0.2) else kd
	var toe_h: Vector3 = toe - up_m * toe.dot(up_m)
	var toe_back: bool = toe_h.length() > 0.3 and toe_h.normalized().dot(fwd) < -0.3   # toes turned backwards against the pelvis
	var why := ""
	if bend > min_bend:
		if flex < 0.0:
			why = "hyperextended"
		elif kd < -0.1 and (td < 0.0 or toe_back):
			why = "knee behind"
	if why == "":
		return {"fired": false, "why": "", "bend_deg": bend, "knee_dot": kd, "toe_dot": td, "err": 0.0}
	var qf: Quaternion = bone_q(sk, i_ft)
	var qf_local: Quaternion = sk.get_bone_pose_rotation(i_ft)   # used instead of the model rotation when the toes point backwards

	var l1: float = a.length()
	var l2: float = b.length()
	var d: float = clampf((ank - hip).length(), absf(l1 - l2) + 0.01, (l1 + l2) * 0.999)
	var want: float = acos(clampf((d * d - l1 * l1 - l2 * l2) / (2.0 * l1 * l2), -1.0, 1.0))
	sk.set_bone_pose_rotation(i_lo, sk.get_bone_rest(i_lo).basis.orthonormalized().get_rotation_quaternion())
	var h2: Vector3 = carried_axis(sk, i_up, Vector3(1, 0, 0))
	var a2: Vector3 = sk.get_bone_global_pose(i_lo).origin - hip
	var b2: Vector3 = sk.get_bone_global_pose(i_ft).origin - sk.get_bone_global_pose(i_lo).origin
	var cur: float = atan2(a2.normalized().cross(b2.normalized()).dot(h2), a2.normalized().dot(b2.normalized()))
	rotate_bone_model(sk, i_lo, Quaternion(h2, want - cur))
	var w2: Vector3 = sk.get_bone_global_pose(i_ft).origin
	if (w2 - hip).length() > 1e-5:
		rotate_bone_model(sk, i_up, arc((w2 - hip).normalized(), n))
	var pole: Vector3 = ref
	if toe_h.length() > 0.3 and toe_h.normalized().dot(fwd) > 0.0:
		pole = (ref + toe_h.normalized() * 0.5).normalized()
	var pe: Vector3 = sk.get_bone_global_pose(i_lo).origin - hip
	pe -= n * pe.dot(n)
	var pp: Vector3 = pole - n * pole.dot(n)
	if pe.length() > 1e-4 and pp.length() > 1e-4:
		rotate_bone_model(sk, i_up, Quaternion(n, pe.signed_angle_to(pp, n)))
	if toe_back:
		sk.set_bone_pose_rotation(i_ft, qf_local)   # the foot follows the repaired shin (keeps its ankle angle, toes come forward)
	else:
		sk.set_bone_pose_rotation(i_ft, (bone_q(sk, sk.get_bone_parent(i_ft)).inverse() * qf).normalized())
	return {"fired": true, "why": why, "bend_deg": bend, "knee_dot": kd, "toe_dot": td, "err": sk.get_bone_global_pose(i_ft).origin.distance_to(ank)}


# ---------------------------------------------------------------------------------------------------------------------------------
# LEG TWIST METRIC + ANATOMICAL LEG SOLVE (2026-12-02). MODEL space, measured on the posed skeleton.
# Canonical delta of bone i: D(i) = R_pose(i) * R_rest(i)^-1 (both model-space rotations; a key of the generated tables is exactly this,
# tools/pin_rig.py "Frames"). The table audit (tools/strike_rig.py leg_twist_audit, limits thigh 25 / foot 20) measures
#   thigh twist = twist of D(pelvis)^-1 * D(thigh) about the thigh's REST axis (its rest +Y in model space),
#   foot twist  = twist of D(shin)^-1 * D(foot) about the SHIN's REST axis.
# leg_twist() returns these two numbers for a live skeleton, so in-game logs can be compared with the audit limits. (The older in-game
# metric took the twist of the LOCAL pose rotation about the global rest axis: the thigh's local rest rotation is ~180 deg about Z on
# this rig, which is why it printed 162..176 for a thigh that the audit reads as -1..-7 deg.)
# ---------------------------------------------------------------------------------------------------------------------------------
static func _rest_q(sk: Skeleton3D, i: int) -> Quaternion:
	return sk.get_bone_global_rest(i).basis.orthonormalized().get_rotation_quaternion()


static func _delta_q(sk: Skeleton3D, i: int) -> Quaternion:
	if i < 0:
		return Quaternion.IDENTITY
	return (bone_q(sk, i) * _rest_q(sk, i).inverse()).normalized()


static func _rest_axis(sk: Skeleton3D, i: int) -> Vector3:
	return (sk.get_bone_global_rest(i).basis.orthonormalized() * Vector3.UP).normalized()


# twist angle (deg, -180..180) of q about the unit axis (swing-twist decomposition), same as tools/strike_rig.py twist_deg
static func twist_about(q: Quaternion, axis: Vector3) -> float:
	var qq: Quaternion = q if q.w >= 0.0 else Quaternion(-q.x, -q.y, -q.z, -q.w)
	return rad_to_deg(2.0 * atan2(Vector3(qq.x, qq.y, qq.z).dot(axis), qq.w))


# {"thigh": deg, "foot": deg} comparable with the table audit limits (thigh 25, foot 20)
static func leg_twist(sk: Skeleton3D, i_up: int, i_lo: int, i_ft: int) -> Dictionary:
	var qt: Quaternion = _delta_q(sk, sk.get_bone_parent(i_up)).inverse() * _delta_q(sk, i_up)
	var qf: Quaternion = _delta_q(sk, i_lo).inverse() * _delta_q(sk, i_ft)
	return {"thigh": twist_about(qt, _rest_axis(sk, i_up)), "foot": twist_about(qf, _rest_axis(sk, i_lo))}


# Limit the foot's twist about the shin (canonical, as leg_twist "foot") to +-max_deg: the swing part of the foot (ankle flexion, sole
# tilt) is kept, only the excess twist about the shin axis is removed. max_swing_deg > 0 also limits the swing (the foot's bend away from
# its rest relation to the shin: ankle flexion / sole tilt) to that angle, so a foot that arrives upside down or turned back by a swing
# (twist alone cannot see it) is brought back toward the rest ankle. The ankle position does not move.
# Returns {"before", "after"} twist deg and {"swing_before", "swing_after"} deg.
static func clamp_foot_twist(sk: Skeleton3D, i_lo: int, i_ft: int, max_deg: float, max_swing_deg: float = 0.0) -> Dictionary:
	var ax: Vector3 = _rest_axis(sk, i_lo)
	var ds: Quaternion = _delta_q(sk, i_lo)
	var q: Quaternion = (ds.inverse() * _delta_q(sk, i_ft)).normalized()
	if q.w < 0.0:
		q = Quaternion(-q.x, -q.y, -q.z, -q.w)
	var tw: float = twist_about(q, ax)
	var p: Vector3 = ax * Vector3(q.x, q.y, q.z).dot(ax)
	var tq := Quaternion(p.x, p.y, p.z, q.w)
	if tq.length() < 1e-6:
		tq = Quaternion.IDENTITY                     # pure 180 deg swing: twist undefined (0)
	var swing: Quaternion = (q * tq.normalized().inverse()).normalized()
	if swing.w < 0.0:
		swing = Quaternion(-swing.x, -swing.y, -swing.z, -swing.w)
	var sw0: float = rad_to_deg(2.0 * acos(clampf(swing.w, -1.0, 1.0)))
	var sw1: float = sw0
	if absf(tw) <= max_deg and (max_swing_deg <= 0.0 or sw0 <= max_swing_deg):
		return {"before": tw, "after": tw, "swing_before": sw0, "swing_after": sw0}
	if max_swing_deg > 0.0 and sw0 > max_swing_deg:
		swing = Quaternion.IDENTITY.slerp(swing, max_swing_deg / sw0)
		sw1 = max_swing_deg
	var q2: Quaternion = (swing * Quaternion(ax, deg_to_rad(clampf(tw, -max_deg, max_deg)))).normalized()
	var g: Quaternion = (ds * q2 * _rest_q(sk, i_ft)).normalized()
	var par: int = sk.get_bone_parent(i_ft)
	sk.set_bone_pose_rotation(i_ft, (bone_q(sk, par).inverse() * g).normalized())
	var q3: Quaternion = _delta_q(sk, i_lo).inverse() * _delta_q(sk, i_ft)
	return {"before": tw, "after": twist_about(q3, ax), "swing_before": sw0, "swing_after": sw1}


# ANATOMICAL two-bone LEG solve (replaces two_bone_hinge for legs). two_bone_hinge bends about the CURRENT bend plane (upper x lower,
# sign included) and then swivels the knee to the pole: when the incoming pose has the knee bent the wrong way (a clip key, or the
# game's own pose under a delta-mode clip) the result is a knee that points at the pole with the thigh rolled ~180 deg about itself and
# the shin flexed backwards relative to it (the knee guard's "hyperextended"), and the foot, kept at its old model rotation, ends up
# turned against the knee (toe_dot < 0). Here instead:
#   1) the shin is put back to its REST rotation relative to the thigh (no shin twist or abduction) and bent the RIGHT way about the
#      thigh's own hinge axis (rest model +X carried by the thigh; fact on this rig: a forward knee turns the shin about +X) to the
#      law-of-cosines angle for the hip->target distance, clamped to [min_bend, max_bend];
#   2) the chain is swung at the hip so the ankle lands on target_m, then swivelled about the hip->ankle line so the knee points
#      toward pole_m (both rigid, so the knee stays a forward hinge);
#   3) the foot gets the wanted MODEL rotation (opts.foot_q, default: its model rotation before the solve, i.e. the sole is kept) and
#      its twist about the shin is limited to opts.foot_twist_max (deg, default 20; <= 0 = no limit) and its swing away from the rest
#      ankle to opts.foot_swing_max (deg, default 75; <= 0 = no limit).
# opts: "foot_q" (Quaternion, model), "min_bend" (4), "max_bend" (150), "foot_twist_max" (20), "foot_swing_max" (75).
# Returns {"err" (ankle miss, model units), "clamped", "bend_deg", "thigh_twist", "foot_twist", "foot_twist_before", "knee_flex" (> 0 =
#   forward hinge), "knee_pole_dot" (knee offset . pole, both perpendicular to hip->ankle)}.
#
# opts "min_twist" (false): MINIMUM-TWIST mode (2026-12-02, run 4: the procedural pin still logged canonical thigh twist 33..66 after
#   solve_leg). The thigh is first put back to its REST rotation relative to the pelvis (the clip's thigh roll is dropped), then the knee
#   swivel about the hip->ankle line is searched (coarse 15 deg over +-120 around the pole, then 3 deg) for the smallest canonical thigh
#   twist (leg_twist "thigh"), subject to the knee pointing forward relative to the PELVIS (knee offset . pelvis forward >= opts
#   "knee_fwd_min", default 0.3, both perpendicular to hip->ankle), with a small preference for the given pole (0.1 deg per deg). The
#   pole alone cannot do this: it is given in the executor frame, and when the clip turns the pelvis away from that frame a knee aimed
#   at the pole is a thigh rolled against the pelvis. Extra return keys: "swivel_deg" (chosen offset from the pole), "knee_fwd" (pelvis).
static func solve_leg(sk: Skeleton3D, i_up: int, i_lo: int, i_ft: int, target_m: Vector3, pole_m: Vector3, opts: Dictionary = {}) -> Dictionary:
	if bool(opts.get("min_twist", false)):
		return _solve_leg_min_twist(sk, i_up, i_lo, i_ft, target_m, pole_m, opts)
	var qf0: Quaternion = opts.get("foot_q", bone_q(sk, i_ft))
	var bmin: float = deg_to_rad(float(opts.get("min_bend", 4.0)))
	var bmax: float = deg_to_rad(float(opts.get("max_bend", 150.0)))
	var ftmax: float = float(opts.get("foot_twist_max", 20.0))
	var fsmax: float = float(opts.get("foot_swing_max", 75.0))
	var hip: Vector3 = sk.get_bone_global_pose(i_up).origin
	sk.set_bone_pose_rotation(i_lo, sk.get_bone_rest(i_lo).basis.orthonormalized().get_rotation_quaternion())
	var knee: Vector3 = sk.get_bone_global_pose(i_lo).origin
	var ank: Vector3 = sk.get_bone_global_pose(i_ft).origin
	var l1: float = hip.distance_to(knee)
	var l2: float = knee.distance_to(ank)
	var dt: float = (target_m - hip).length()
	var d: float = clampf(dt, absf(l1 - l2) + 0.01, (l1 + l2) * 0.999)
	var want0: float = acos(clampf((d * d - l1 * l1 - l2 * l2) / (2.0 * l1 * l2), -1.0, 1.0))
	var want: float = clampf(want0, bmin, bmax)
	var h: Vector3 = carried_axis(sk, i_up, Vector3(1, 0, 0))
	var a: Vector3 = (knee - hip).normalized()
	var b: Vector3 = (ank - knee).normalized()
	var cur: float = atan2(a.cross(b).dot(h), a.dot(b))
	rotate_bone_model(sk, i_lo, Quaternion(h, want - cur))
	var w2: Vector3 = sk.get_bone_global_pose(i_ft).origin
	if (target_m - hip).length() > 1e-4 and (w2 - hip).length() > 1e-4:
		rotate_bone_model(sk, i_up, arc((w2 - hip).normalized(), (target_m - hip).normalized()))
	var n: Vector3 = (sk.get_bone_global_pose(i_ft).origin - hip).normalized()
	var pe: Vector3 = sk.get_bone_global_pose(i_lo).origin - hip
	pe -= n * pe.dot(n)
	var pp: Vector3 = pole_m - n * pole_m.dot(n)
	if pe.length() > 1e-4 and pp.length() > 1e-4:
		rotate_bone_model(sk, i_up, Quaternion(n, pe.signed_angle_to(pp, n)))
	var par: int = sk.get_bone_parent(i_ft)
	sk.set_bone_pose_rotation(i_ft, (bone_q(sk, par).inverse() * qf0).normalized())
	var ft: Dictionary = clamp_foot_twist(sk, i_lo, i_ft, ftmax if ftmax > 0.0 else 360.0, fsmax)
	var k2: Vector3 = sk.get_bone_global_pose(i_lo).origin
	var a2: Vector3 = (k2 - hip).normalized()
	var b2: Vector3 = (sk.get_bone_global_pose(i_ft).origin - k2).normalized()
	var pe2: Vector3 = (k2 - hip) - n * (k2 - hip).dot(n)
	var tw: Dictionary = leg_twist(sk, i_up, i_lo, i_ft)
	return {"err": sk.get_bone_global_pose(i_ft).origin.distance_to(target_m), "clamped": absf(dt - d) > 1e-4 or absf(want - want0) > 1e-4,
		"bend_deg": rad_to_deg(want), "thigh_twist": tw["thigh"], "foot_twist": tw["foot"], "foot_twist_before": ft["before"],
		"foot_swing": ft["swing_after"], "foot_swing_before": ft["swing_before"],
		"knee_flex": a2.cross(b2).dot(carried_axis(sk, i_up, Vector3(1, 0, 0))),
		"knee_pole_dot": pe2.normalized().dot(pp.normalized()) if (pe2.length() > 1e-4 and pp.length() > 1e-4) else 1.0}


# knee offset (perpendicular to hip->ankle) . pelvis forward (rest +Z carried by the pelvis, also perpendicular to hip->ankle)
static func _knee_fwd_pelvis(sk: Skeleton3D, i_up: int, i_lo: int, i_ft: int) -> float:
	var hip: Vector3 = sk.get_bone_global_pose(i_up).origin
	var n: Vector3 = (sk.get_bone_global_pose(i_ft).origin - hip).normalized()
	var kp: Vector3 = sk.get_bone_global_pose(i_lo).origin - hip
	kp -= n * kp.dot(n)
	var pel: int = sk.get_bone_parent(i_up)
	var fw: Vector3 = carried_axis(sk, pel, Vector3(0, 0, 1)) if pel >= 0 else Vector3(0, 0, 1)
	fw -= n * fw.dot(n)
	if kp.length() < 1e-4 or fw.length() < 1e-3:
		return 1.0
	return kp.normalized().dot(fw.normalized())


static func _solve_leg_min_twist(sk: Skeleton3D, i_up: int, i_lo: int, i_ft: int, target_m: Vector3, pole_m: Vector3, opts: Dictionary) -> Dictionary:
	# the canonical thigh twist is close to linear in the swivel offset (slope ~ -1): secant steps from the pole find the zero in 3-4
	# solves; a coarse/fine grid is the fallback when the secant ends with the knee behind the pelvis or the twist still above 5 deg
	var o: Dictionary = opts.duplicate()
	o["min_twist"] = false
	o["foot_q"] = opts.get("foot_q", bone_q(sk, i_ft))
	var kmin: float = float(opts.get("knee_fwd_min", 0.3))
	var q_rest_up: Quaternion = sk.get_bone_rest(i_up).basis.orthonormalized().get_rotation_quaternion()
	var hip: Vector3 = sk.get_bone_global_pose(i_up).origin
	var ax: Vector3 = (target_m - hip).normalized() if (target_m - hip).length() > 1e-4 else Vector3.DOWN
	var ev := func(a: float) -> Array:
		sk.set_bone_pose_rotation(i_up, q_rest_up)
		var r: Dictionary = solve_leg(sk, i_up, i_lo, i_ft, target_m, pole_m.rotated(ax, deg_to_rad(a)), o)
		return [float(r["thigh_twist"]), _knee_fwd_pelvis(sk, i_up, i_lo, i_ft)]
	var a0 := 0.0
	var e0: Array = ev.call(a0)
	var a1 := -clampf(float(e0[0]), -60.0, 60.0) if absf(float(e0[0])) > 1.0 else 0.0
	var best_a := a0
	var best: Array = e0
	var n_eval := 1
	if a1 != a0:
		var e1: Array = ev.call(a1)
		n_eval += 1
		for it in 3:
			if absf(float(e1[0])) < absf(float(best[0])):
				best = e1
				best_a = a1
			if absf(float(e1[0])) < 0.5:
				break
			var den: float = float(e1[0]) - float(e0[0])
			if absf(den) < 1e-3:
				break
			var a2: float = clampf(a1 - float(e1[0]) * (a1 - a0) / den, -150.0, 150.0)
			a0 = a1
			e0 = e1
			a1 = a2
			e1 = ev.call(a1)
			n_eval += 1
		if absf(float(e1[0])) < absf(float(best[0])):
			best = e1
			best_a = a1
	if float(best[1]) < kmin or absf(float(best[0])) > 5.0:
		var bc := 1e9
		for pass_i in 2:
			var tries: Array = []
			for k in range(-8, 9):
				tries.append(15.0 * k if pass_i == 0 else best_a + 3.0 * float(k) * 0.625)
			for a in tries:
				var e: Array = ev.call(float(a))
				n_eval += 1
				var cost: float = absf(float(e[0])) + 0.1 * absf(float(a)) + (1000.0 + 100.0 * (kmin - float(e[1])) if float(e[1]) < kmin else 0.0)
				if cost < bc:
					bc = cost
					best_a = float(a)
	sk.set_bone_pose_rotation(i_up, q_rest_up)
	var rf: Dictionary = solve_leg(sk, i_up, i_lo, i_ft, target_m, pole_m.rotated(ax, deg_to_rad(best_a)), o)
	rf["swivel_deg"] = best_a
	rf["knee_fwd"] = _knee_fwd_pelvis(sk, i_up, i_lo, i_ft)
	rf["evals"] = n_eval + 1
	return rf
