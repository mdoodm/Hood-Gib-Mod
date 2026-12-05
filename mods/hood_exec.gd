extends Node
## HOOD knockdown + execution (host authoritative, no @rpc, mod-only visuals).
##
## - Knocks an NPC down (stock apply_prop_knock ragdoll) when it takes one heavy hit, or its health
##   first falls to KNOCKDOWN_HP_FRAC or below (rolled once).
## - The execution kill takes the head off through the game's native dismemberment (HOOD 0.14.33+,
##   CharacterVisual.dismember; respects the in-game Dismemberment setting).
## - A knocked-down NPC stays down until executed; after DOWNED_TIMEOUT_SEC it gets up through the
##   game's own get-up. No bleeding out.
## - While down, a hold-to-use "Execute" prompt appears (copy of the player's Revive Interactable).
## - Execution: a leg-stomp keyframe table drives the executioner's third-person skeleton through a
##   SkeletonModifier3D; the lethal hit lands on the contact frame through the stock apply_player_hit.
##
## Remove the Exec= line from override.cfg to uninstall.

const TAG := "[Exec] "

# ---------------------------------------------------------------- flags
var ENABLED := true
var KNOCKDOWN_ENABLED := true
var KNOCKDOWN_HP_FRAC := 0.10          # health at or below this fraction of max triggers ONE roll
var KNOCKDOWN_LOWHP_CHANCE := 0.25     # chance that roll knocks the NPC down (otherwise it fights on, nothing forced)
var KNOCKDOWN_HEAVY_DMG := 40.0        # one hit (that does not kill) at least this big always knocks down
var EXEC_KNOCKDOWN_GUN_CHANCE := 0.125 # a heavy hit from the player's GUN knocks down with this chance (1 in 8), rolled once per hit; melee, explosions and
                                       # other sources keep "heavy hit always knocks down". The low-health rule is not affected
var DOWNED_TIMEOUT_SEC := 30.0         # then the stock get-up runs; 0 = stay down (not recommended)
var EXECUTE_ENABLED := true            # prompt + execution
var EXECUTE_HOLD_SEC := 0.8
var EXECUTE_REACH := 2.4
var EXEC_ANIM_SOURCE := "auto"         # "auto": use the user-supplied table user://mods/hood_exec_anims_custom.gd if it exists, else "original"; or force "custom" / "original"
var EXEC_TRACK := "STOMP"              # track name looked up in the external table (STOMP, KNIFE_STAB, PISTOL_HEAD)
var EXEC_LOCK_INPUT := true            # UIManager.set_cinematic(true) for the duration (always cleared on abort/finish)
var EXEC_GODMODE := true               # executor is invulnerable during the cutscene (Player.dev_immortal, restored to its previous value after)
var EXEC_IK_FAST_SWIVEL := false       # right-arm swivel search warm-started around the last frame (needs the matching hood_exec_ik.gd patch). Off until probe L4
var _swivel_last = null
var EXEC_CAM_INTERP := true           # ExecCam opts into physics interpolation (placed at 60 Hz, drawn smoothly). Off until probe L3
var EXEC_ROOT_SMOOTH := true          # root motion sets the position without Player.teleport (which resets view smoothing every tick). Off until probe L3
var EXEC_CINEMATIC_CAM := true         # private third-person camera so the stomp is visible
var EXEC_SNAP := true                  # place the executor where the animation table wants them (Player.teleport)
var SQUIRM_ENABLED := true             # physics writhing of downed NPCs (hood_squirm.gd)
var EXEC_TRACK_BY_WEAPON := true            # pick STOMP / KNIFE_STAB / PISTOL_HEAD from the player's drawn weapon
var EXEC_FLIP_XZ := false              # mirror external poses about the Y axis (if the game rig faces -Z): q -> (-x, y, -z, w)
var EXEC_ROOT_MOTION := true           # apply the clip's hips travel (root[]) to the executor node, so feet can reach the head
var EXEC_ROOT_NUDGE := {"STOMP": Vector3(0.0, 0.0, 0.6), "KNIFE_STAB": Vector3(-0.2, 0.0, -0.36), "PISTOL_HEAD": Vector3(0.5, 0.0, 0.38), "RIFLE": Vector3(0.69, 0.0, -0.77), "RIFLE_ALT": Vector3(0.11, 0.0, 0.02)}   # RIFLE* nudges are estimates from the research frame, not yet measured in game   # per track: extra executor travel (left, up, forward in the executor frame), measured in game; the clip alone left the foot ~0.6 m short of the head
# kneel/bend: lowers the executor's Skeleton3D node (measured: hips and feet both fall by the same amount). [drop_m, ramp_start, ramp_end, hold_end, release_end] in seconds; max drop 0.5 m
var EXEC_DROP := {}   # off: the drop sank the feet ~0.4 m into the floor. Experimental: {"KNIFE_STAB": [0.45, 0.5, 1.4, 2.4, 3.2], "PISTOL_HEAD": [0.45, 0.8, 2.0, 3.2, 4.0]}
# Per-track timing (seconds). EXEC_CONTACT_SHIFT moves the lethal hit + impulse + head sever later than the clip's contact value
# (STOMP: the foot is nearest the head ~0.04 s after the HeadExplode notify, measured 1.04-1.06 s vs contact 1.02 s).
# EXEC_HEAD_DELAY is the extra wait between the lethal hit and the head crush (0 = same frame, retried on the next frames if the ragdoll bones are not ready yet; unlisted tracks use 0.3).
var EXEC_CONTACT_SHIFT := {"STOMP": 0.04}
var EXEC_HEAD_DELAY := {"STRIKE_BUTT": 0.0, "STRIKE_BAT": 0.0, "RIFLE_PIN": 0.0, "PISTOL_HEAD": 0.0, "STOMP": 0.0, "RIFLE": 0.0, "RIFLE_ALT": 0.0, "RIFLE_SHOT": 0.0, "RIFLE_BUTT": 0.0}
var EXEC_SHOW_WEAPON := true           # show the held weapon in the executor's third-person hand during the cinematic (local-only: CharacterVisual.set_held_item, nothing replicated)
var EXEC_RIFLE_VARIANT := "pin"        # held rifle: "pin" = victim stays on the floor, the executor plants a foot on its chest and shoots down
                                       # (no grab); "lift" = old grab-and-shove (RIFLE_ALT); "butt" = butt strike to the head (needs EXEC_STRIKE_TABLE, else "pin")
var EXEC_PIN_FOOT_LEAD := 1.0          # pin: seconds before the shot the foot starts moving onto the chest (planted 0.4 s later, lifted 0.5 s after the shot)
var EXEC_PIN_TABLE := true            # rifle pin: use the authored foot-on-chest track user://mods/hood_exec_anims_pin.gd (RIFLE_PIN: legs, body and
                                       # approach from the table, sole planted on the live chest point). Off until the in-game probes pass;
                                       # off = the procedural pin (clip legs + foot IK onto the chest)
var EXEC_PIN_FREEZE_T := -1.0          # debug probe: >= 0 freezes the RIFLE_PIN pose at this time (P1)
var EXEC_PIN_PRESS := 3.0              # RIFLE_PIN: extra downward velocity per second on the victim torso while the foot is planted, m/s^2
var EXEC_PIN_STAND := 0.42             # pin: executor stands this far (m, horizontal) back from the victim's chest, so the foot reaches it
var EXEC_AIM_YAW := true               # shot tracks: executor turns to face the downed victim before the grab (yaw frozen while holding; own look angles restored afterwards)
var EXEC_AIM_YAW_RATE := 10.0          # 1/s turn rate
var EXEC_SHOT_FROM_MUZZLE := true      # lethal hit: hit_from = the weapon's Muzzle node, direction muzzle -> skull centre; flash + sound at the muzzle
var EXEC_STRIKE_TABLE := true        # rifle butt / knife / bat (and other melee): use the authored strike tracks in user://mods/hood_exec_anims_strike.gd
                                       # (victim stays down, weapon tip IK onto the live head or chest). Off until the in-game checks pass: then
                                       # knife and melee play STOMP and the rifle "butt" variant plays the foot pin
var EXEC_STRIKE_SNAP := 1.0            # OFF (1.0) for the current strike table (its downswing is already short and accelerating; 0.45 would double-warp). Fraction of table time for [strike_from_t -> contact_t], ease-in (u^2);
                                       # the contact time is unchanged (the earlier part is stretched slightly to fill the gap). 1.0 = as authored
var EXEC_STRIKE_FREEZE_T := -1.0       # debug probe S1: >= 0 freezes the strike track pose at this time
var EXEC_RIFLE_BUTT_CHANCE := 0.35      # rifle, EXEC_RIFLE_VARIANT "pin" or "auto": chance (0..1) that an execution is the butt strike instead of the foot pin
                                       # (needs EXEC_STRIKE_TABLE). The butt is also used whenever the foot pin has no room (pin plan refused), if the strike table is on
var EXEC_STRIKE_REMOUNT := true        # strike tracks whose weapon_geom has remount=true (rifle butt, knife): set the held visual to weapon_geom.visual_in_grip for
                                       # the execution, restore it afterwards. Off = stock grip (known miss). Only used with EXEC_STRIKE_TABLE
var EXEC_STRIKE_IK := true             # strike tracks: move the weapon tip onto the live target in the contact window
var EXEC_STRIKE_KILL_ON_POSE := true  # strike tracks: kill + sever from the first modifier frame that poses t >= contact (the visible hit), clip clock
                                       # only as a fallback 0.25 s later. OFF until probed (handoff/strike_fluid)
var EXEC_STRIKE_BODY_POLE := true     # strike arm IK: elbow poles in the torso frame (down-out) instead of the current elbow + 5 cm down. OFF until probed
var EXEC_STRIKE_TIP_TOL := 0.15        # use the weapon tip measured on the held weapon if within this of the table's contact point, m
var EXEC_SEVER_BY_TRACK := {"STRIKE_KNIFE": false}   # head cut at the kill per track (default: EXEC_CRUSH_HEAD)
var EXEC_AIM_IK := true                # shot tracks: after the clip pose, solve the right arm (two-bone IK) and turn the hand so the barrel of the
                                       # held weapon (Muzzle node +Z) points at the victim's skull; left hand holds the victim (and the rifle foregrip).
                                       # Needs user://mods/hood_exec_ik.gd
var EXEC_AIM_GAP := {"pistol": 0.22, "rifle": 0.30}   # wanted muzzle -> skull distance at the shot, m (the arm is clamped to what it can reach)
var EXEC_RIFLE_BLADE_DEG := 15.0      # rifle (procedural pin / lift): torso turned this far right while aiming so the left hand reaches the foregrip
var EXEC_GRIP_NEUTRAL_DEG := {"rifle": -50.0, "pistol": 0.0}   # "straight wrist" for the arm solver: rest hand turned this far about its X axis
                                       # (a rifle pistol-grip sits ~50 deg off the forearm; measured: the game's own hold pose equals the rest pose here)
var EXEC_LEFT_PALM_SIGN := 1.0         # rifle foregrip: +1 = hand.l palm normal is its local +X (rig mesh: thumb on +X), palm up under the barrel;
                                       # -1 flips the palm (only if the live check reads the back of the hand on the barrel); 0 = old open-hand hinge IK
var EXEC_SHOT_CLIP_CLOCK := true      # OFF until probed. Fire the shot/kill when the CLIP clock (te, real ms) reaches the contact, in _exec_phys, instead of a
                                       # SceneTreeTimer (game time). Run 3: the timer fired 0.33-0.41 s after the clip contact, after the grab release and
                                       # inside the aim fade-out. Aim, grab-hand, foregrip and pin weights also hold until the shot has really fired.
var EXEC_LEG_SOLVE := true            # OFF until probed. Pin legs via hood_exec_ik.gd solve_leg (knee bent the right way about the thigh hinge, knee to the
                                       # pole, foot twist about the shin <= EXEC_FOOT_TWIST_MAX) instead of two_bone_hinge + the clip foot rotation
var EXEC_PIN_LEG_CLEAN := true        # OFF until probed. Procedural pin: both legs always solved with solve_leg min_twist (clip ankles blended to the pin
                                       # targets), the clip leg rotations are never shown (they carry canon thigh 65-82 / foot -111..-117)
var EXEC_FOOT_TWIST_MAX := 20.0        # deg, solve_leg foot twist limit (the table audit limit)
var EXEC_KNEE_GUARD := true            # ExecMod post-pass: re-solve any leg whose knee bends backwards (hood_exec_ik.gd knee_guard); logged when it fires
var EXEC_PIN_SIDE_UP := 0.25           # pin table: |body front . UP| above this counts as supine/prone (was 0.5); below 0.5 the chest ray must hit the body
var EXEC_PIN_YAWS := [0.0, -15.0, -30.0]   # pin table: executor turns about the chest point tried in order (deg; offline G/I checks pass for these, +10 fails)
var EXEC_PIN_FLOOR_TOL := 0.15         # pin table: start/end floor must be within this of the floor under the victim (m)
var EXEC_FOREARM_TWIST_MAX := 85.0     # forearm pronation/supination limit (deg) used to roll the weapon upright; the rest stays in the wrist
var EXEC_SKULL_UP := 0.12              # skull centre = head bone origin (neck base) + this along the head bone axis, m
var EXEC_GRAB := true                  # shot tracks: the executor's LEFT hand grabs the downed victim; the victim ragdoll is then driven from that hand
var EXEC_GRAB_START := 0.5             # seconds into the clip when the hand closes on the victim (the arm reaches for 0.35 s before)
var EXEC_GRAB_START_BY_TRACK := {"RIFLE_ALT": 0.3, "RIFLE_SHOT": 0.3}
var EXEC_GRAB_LIFT_SEC := 0.6          # lift from the floor to the hold pose
var EXEC_HOLD_TOE_CLEAR := -0.08      # held victim: collar target = the rig's standing collar height (scaled) + this. Calibrated in game: -0.08 leaves the lowest foot bone ~0.12 m above the floor (toes ~0.08 m)
var EXEC_HOLD_REACH := 0.40            # held victim: left hand this far in front of the executor's left shoulder (horizontal), m
var EXEC_RIFLE_SHOVE := true           # rifle: the executor shoves the victim back to EXEC_RIFLE_STAND_DIST before the shot, the left hand goes to the foregrip
var EXEC_RIFLE_STAND_DIST := 1.1       # victim collar this far in front of the executor's RIGHT shoulder after the shove, m (a shouldered rifle cannot reach a head 0.5 m away)
var EXEC_RIFLE_SHOVE_LEAD := 0.6       # seconds before the shot the shove starts
var EXEC_HIT_IMPULSE := true            # physical reaction of the victim ragdoll at the contact frame
var EXEC_LEAN := {}   # disabled: lean applied (verified) but hand height unchanged; experimental {"KNIFE_STAB": 45.0, "PISTOL_HEAD": 30.0}
var _EXEC_LEAN_EXPERIMENT := {"KNIFE_STAB": 45.0, "PISTOL_HEAD": 30.0}   # extra forward lean of the "body" bone (degrees about its local X), same time profile as EXEC_DROP
var EXEC_KNEEL := false                # experimental, no measurable effect (legs/body writes did not move the feet); needs the optional table user://mods/hood_exec_kneel.gd
var EXEC_KNIFE_USES_STOMP := false      # knife held: play STOMP instead of KNIFE_STAB (the stab clip is not reliable yet)
var EXEC_NUDGE_RAMP := 1.0             # seconds over which the nudge is blended in
var EXEC_PISTOL_FX := true             # PISTOL_HEAD track: play the stock shot effects (sound, muzzle flash) at contact via CombatController._fx
var EXEC_FLIP_FWD := false             # flip the victim "forward" direction used to place the executor
var EXEC_SNAP_YAW_OFFSET := 0.0        # extra executor yaw (radians) after snapping, for tuning
var EXEC_ANIM := true                  # stomp keyframes on the executioner's skeleton
var EXEC_CRUSH_HEAD := true            # the kill takes the head off through the game's native dismemberment (needs HOOD 0.14.33+ and the
                                       # in-game Dismemberment setting on)
const DISMEMBER_HEAD := 1              # = Dismember.HEAD (gameplay/dismember.gd); literal so this script still parses on builds without that class
var DEBUG := false                      # writes user://mods/exec_log.txt
var DEBUG_PRINT := false               # also echo every log line to stdout (slow under Proton; off)
var PERF := false                       # one summary line per second in exec_log: per-stage cost (ms total, calls, max) while an execution plays
var _pf_acc := {}                      # stage -> [total_us, calls, max_us]
var _pf_next := 0
var _last_shot_ms := 0          # set by the harness at each screenshot (HITCH lines report since_shot)
var _kill_ms := 0              # msec of the last kill frame (HITCH lines say how long after it a long frame came)
var _kill_stages := {}        # ms spent on the kill frame: fx, hit, react, sever (GDScript side only; render-side cost shows in the HITCH line instead)
var PERF_SCAN := false                 # also time the 10 Hz NPC scan outside executions
var _pf_frames := 0
var _pf_dt_max := 0.0
var _pf_hitch := 0
var _pf_cam_still := 0
var _pf_exec_still := 0
var _pf_cam_last := Vector3.INF
var _pf_exec_last := Vector3.INF
var _pf_phys0 := 0

# stomp table: bone -> [[time_s, Vector3(pitch_deg, yaw_deg, roll_deg) added to the current pose]]
# Bone axes are NOT verified in game (offline build): flip signs here if the leg bends the wrong way.
const ANIMS_ORIGINAL := "user://mods/hood_exec_anims.gd"
const ANIMS_PRIVATE := "user://mods/hood_exec_anims_custom.gd"
const ANIMS_PIN := "user://mods/hood_exec_anims_pin.gd"
const STOMP_LEN := 1.3
const STOMP_CONTACT := 0.5
const STOMP := {
	"upperleg.r": [[0.0, Vector3(0, 0, 0)], [0.35, Vector3(-75, 0, 0)], [0.5, Vector3(-8, 0, 0)], [0.8, Vector3(-8, 0, 0)], [1.2, Vector3(0, 0, 0)]],
	"lowerleg.r": [[0.0, Vector3(0, 0, 0)], [0.35, Vector3(70, 0, 0)], [0.5, Vector3(8, 0, 0)], [0.8, Vector3(8, 0, 0)], [1.2, Vector3(0, 0, 0)]],
	"body": [[0.0, Vector3(0, 0, 0)], [0.35, Vector3(-8, 0, 0)], [0.5, Vector3(12, 0, 0)], [0.8, Vector3(12, 0, 0)], [1.2, Vector3(0, 0, 0)]],
	"upperarm.l": [[0.0, Vector3(0, 0, 0)], [0.35, Vector3(0, 0, 25)], [0.8, Vector3(0, 0, 25)], [1.2, Vector3(0, 0, 0)]],
	"upperarm.r": [[0.0, Vector3(0, 0, 0)], [0.35, Vector3(0, 0, -25)], [0.8, Vector3(0, 0, -25)], [1.2, Vector3(0, 0, 0)]],
}

# ---------------------------------------------------------------- state
var _npcs: Dictionary = {}       # npc instance id -> state
var _scan_t := 0.0
var _scan_dt := 0.1
var _logf: FileAccess
var _stats := {"knockdowns": 0, "executions": 0, "rolls": 0, "rolls_hit": 0, "errors": 0}


class ExecMod extends SkeletonModifier3D:
	func _kneel_key(bn: String, s: float) -> Quaternion:
		var lo: Array = kneel_keys[0]
		var hi: Array = kneel_keys[kneel_keys.size() - 1]
		for i in range(kneel_keys.size() - 1):
			if s >= float(kneel_keys[i][0]) and s <= float(kneel_keys[i + 1][0]):
				lo = kneel_keys[i]
				hi = kneel_keys[i + 1]
				break
		var qa: Quaternion = (lo[1] as Dictionary)[bn]
		var qb: Quaternion = (hi[1] as Dictionary)[bn]
		if qa.dot(qb) < 0.0:
			qb = -qb
		var f := clampf((s - float(lo[0])) / maxf(float(hi[0]) - float(lo[0]), 0.0001), 0.0, 1.0)
		return qa.slerp(qb, f)


	var table: Dictionary = {}
	var start_ms := 0
	var length := 1.3
	var sampler: Callable            # external table: t -> {bone: Quaternion}
	var absolute := false            # external poses are absolute local rotations (else multiplied onto the current pose)
	var pos_sampler: Callable        # t -> Vector3 offset added to the body bone position
	var flip_xz := false
	var base_pos := Vector3.ZERO
	var base_set := false
	var logger: Callable
	var lean_fn: Callable            # t -> Quaternion extra rotation on "body" (post-multiplied)
	var _logged := 0
	var _lean_log := 0
	var post_fn: Callable            # called after the clip pose was written: (skeleton, t)
	var kneel_keys: Array = []       # optional user table: [[s, {bone: Quaternion}], ...] absolute local leg poses for a two-knee kneel
	var kneel_s_fn: Callable         # t -> drop fraction s in 0..1 (shares the EXEC_DROP profile)
	var _lean_dbg := 0

	func _process_modification() -> void:
		var sk := get_skeleton()
		if sk == null:
			return
		var t := float(Time.get_ticks_msec() - start_ms) / 1000.0
		if t > length:
			return
		if sampler.is_valid():
			if pos_sampler.is_valid():
				var bpi := sk.find_bone("body")
				if bpi >= 0:
					if not base_set:
						base_pos = sk.get_bone_pose_position(bpi)
						base_set = true
					var off: Vector3 = pos_sampler.call(t)
					sk.set_bone_pose_position(bpi, base_pos + off)
					if logger.is_valid() and _logged < 3 and t >= float(_logged):
						_logged += 1
						logger.call("ExecMod t=%.2f body pose pos=%s base=%s off=%s" % [t, str(sk.get_bone_pose_position(bpi)), str(base_pos), str(off)])
			var poses = sampler.call(t)
			if poses is Dictionary:
				poses = (poses as Dictionary).duplicate()
				for bn in (poses as Dictionary).keys():
					var bi2 := sk.find_bone(String(bn))
					if bi2 < 0 or not (poses[bn] is Quaternion):
						continue
					if flip_xz:
						var qq: Quaternion = poses[bn]
						poses[bn] = Quaternion(-qq.x, qq.y, -qq.z, qq.w)
					if absolute:
						sk.set_bone_pose_rotation(bi2, poses[bn])
					else:
						sk.set_bone_pose_rotation(bi2, sk.get_bone_pose_rotation(bi2) * (poses[bn] as Quaternion))
				if _lean_log < 3 and logger.is_valid() and t >= float(_lean_log) * 0.6:
					_lean_log += 1
					logger.call("ExecMod poses keys=%s body type=%d" % [str((poses as Dictionary).keys()), typeof((poses as Dictionary).get("body"))])
			if lean_fn.is_valid():
				var lb := sk.find_bone("body")
				if lb >= 0:
					var lq: Quaternion = lean_fn.call(t)   # pitch about the skeleton-space X axis (character faces +Z, +X is its left), applied in model space
					var qb: Quaternion = sk.get_bone_pose_rotation(lb)
					var qn: Quaternion = lq * qb
					sk.set_bone_pose_rotation(lb, qn)
					var cancel: Quaternion = qn.inverse() * qb   # keeps the thighs where the clip put them in model space
					for ln in ["upperleg.l", "upperleg.r"]:
						var li := sk.find_bone(ln)
						if li >= 0:
							sk.set_bone_pose_rotation(li, cancel * sk.get_bone_pose_rotation(li))
			if post_fn.is_valid():
				post_fn.call(sk, t)
			if kneel_s_fn.is_valid() and not kneel_keys.is_empty():
				var ks: float = kneel_s_fn.call(t)
				if ks > 0.001:
					var kb := sk.find_bone("body")
					var rb: Quaternion = sk.get_bone_pose_rotation(kb) if kb >= 0 else Quaternion.IDENTITY
					var ry := Quaternion(0.0, rb.y, 0.0, rb.w).normalized()
					var pre: Quaternion = rb.inverse() * ry
					var wk := clampf(4.0 * ks, 0.0, 1.0)
					for kn in (kneel_keys[0][1] as Dictionary).keys():
						var ki := sk.find_bone(String(kn))
						if ki < 0:
							continue
						var tgt: Quaternion = pre * _kneel_key(String(kn), ks)
						var cq: Quaternion = sk.get_bone_pose_rotation(ki)
						if cq.dot(tgt) < 0.0:
							tgt = -tgt
						sk.set_bone_pose_rotation(ki, cq.slerp(tgt, wk))
					if _lean_dbg < 8 and logger.is_valid() and ks > 0.9:
						_lean_dbg = 8
						logger.call("kneel applied s=%.2f t=%.2f foot.l world y(local pose)=%s" % [ks, t, str(sk.get_bone_global_pose(sk.find_bone("foot.l")).origin)])
			return
		for bone_name in table.keys():
			var bi := sk.find_bone(String(bone_name))
			if bi < 0:
				continue
			var keys: Array = table[bone_name]
			var e := Vector3.ZERO
			for k in range(keys.size() - 1):
				var a: Array = keys[k]
				var b: Array = keys[k + 1]
				if t >= float(a[0]) and t <= float(b[0]):
					var f := (t - float(a[0])) / maxf(float(b[0]) - float(a[0]), 0.0001)
					e = (a[1] as Vector3).lerp(b[1] as Vector3, f)
					break
			if e != Vector3.ZERO:
				var q := Quaternion.from_euler(Vector3(deg_to_rad(e.x), deg_to_rad(e.y), deg_to_rad(e.z)))
				sk.set_bone_pose_rotation(bi, sk.get_bone_pose_rotation(bi) * q)


var _squirm = null
var _lib = null              # external animation script, if any
var _pin_lib = null          # RIFLE_PIN table (hood_exec_anims_pin.gd), optional
var _exec_lib = null         # table used by the running execution (_lib, or _pin_lib for RIFLE_PIN)
var _lib_track: Dictionary = {}
var _lib_name := "original"
var _lib_mode := "delta"
var _lib_map: Dictionary = {}
var _kneel_keys: Array = []
var _ik = null
const IK_TABLE := "user://mods/hood_exec_ik.gd"
var _ik_log := 0
const KNEEL_TABLE := "user://mods/hood_exec_kneel.gd"   # optional: leg poses for a kneel while the executor is lowered


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	# a script reload mid-cutscene must not leave a player immortal
	for pn in get_tree().get_nodes_in_group(&"local_player"):
		if pn.has_meta("exec_prev_immortal"):
			pn.set("dev_immortal", bool(pn.get_meta("exec_prev_immortal")))
			pn.remove_meta("exec_prev_immortal")
			_log("restored dev_immortal after reload")
	_resolve_anims()
	if FileAccess.file_exists(ANIMS_PIN):
		var pl = load(ANIMS_PIN)
		if pl != null and pl is Script and (pl as Script).get_script_constant_map().get("RIFLE_PIN") is Dictionary:
			_pin_lib = pl
	_log("pin table: %s" % str(_pin_lib != null))
	if FileAccess.file_exists(ANIMS_STRIKE):
		var sl = load(ANIMS_STRIKE)
		if sl != null and sl is Script:
			var cm2: Dictionary = (sl as Script).get_script_constant_map()
			if cm2.get("RIFLE_BUTT") is Dictionary or cm2.get("KNIFE_STAB") is Dictionary or cm2.get("BAT_SMASH") is Dictionary:
				_strike_lib = sl
	_log("strike table: %s" % str(_strike_lib != null))
	if FileAccess.file_exists(IK_TABLE):
		var ik = load(IK_TABLE)
		if ik != null and ik is Script and (ik as Script).can_instantiate():
			_ik = ik
	_log("aim ik helper: %s" % str(_ik != null))
	if FileAccess.file_exists(KNEEL_TABLE):
		var kt = load(KNEEL_TABLE)
		if kt != null and kt is Script:
			var kc: Dictionary = (kt as Script).get_script_constant_map()
			if kc.get("KEYS") is Array:
				_kneel_keys = kc["KEYS"]
	_log("kneel table: %s" % str(not _kneel_keys.is_empty()))
	if FileAccess.file_exists("user://mods/hood_squirm.gd"):
		var sq = load("user://mods/hood_squirm.gd")
		if sq != null and sq is Script and (sq as Script).can_instantiate():
			_squirm = sq
			_squirm.call("set_duration", DOWNED_TIMEOUT_SEC)
	_log("squirm module: %s" % str(_squirm != null))
	_log("loaded, animation source: %s" % _lib_name)


func _resolve_anims() -> void:
	var want := EXEC_ANIM_SOURCE
	if want == "auto":
		want = "custom" if FileAccess.file_exists(ANIMS_PRIVATE) else "original"
	var path := ANIMS_PRIVATE if want == "custom" else ANIMS_ORIGINAL
	_lib_name = "original"
	if FileAccess.file_exists(path):
		var sc = load(path)
		if sc != null and sc is Script:
			var cm: Dictionary = (sc as Script).get_script_constant_map()
			var tr = cm.get(EXEC_TRACK)
			if tr is Dictionary:
				_lib = sc
				_lib_track = tr
				_lib_mode = String(cm.get("MODE", "delta"))
				_lib_map = cm
				_lib_name = want
				return
		_log("animation table %s present but unusable (needs %s and sample())" % [path, EXEC_TRACK])
	elif want == "custom":
		_log("private table missing, using original")


func _log(a) -> void:
	if not DEBUG:
		return
	if DEBUG_PRINT:
		print(TAG, a)
	if _logf == null:
		_logf = FileAccess.open("user://mods/exec_log.txt", FileAccess.WRITE)
	if _logf != null:
		_logf.store_line(str(a))
		_logf.flush()


func _pf(stage: String, t0: int) -> void:
	# usage: var t0 := Time.get_ticks_usec() ... _pf("ik_post", t0)
	if not PERF:
		return
	var us := Time.get_ticks_usec() - t0
	var a = _pf_acc.get(stage)
	if a == null:
		a = [0, 0, 0]
		_pf_acc[stage] = a
	a[0] += us
	a[1] += 1
	a[2] = maxi(a[2], us)
	var now := Time.get_ticks_msec()
	if now >= _pf_next:
		if _pf_next > 0 and not _pf_acc.is_empty():
			var parts: Array = []
			for k in _pf_acc:
				parts.append("%s %.1fms/%d max %.1f" % [k, a_ms(_pf_acc[k][0]), _pf_acc[k][1], a_ms(_pf_acc[k][2])])
			_log("PERF ms=%d pf=%d exec#%d %s te=%.1f interp=%d smooth=%d fps=%d frames=%d dt_max=%.1fms hitch>25ms=%d cam_still=%d exec_still=%d phys=%d | " % [now, Engine.get_physics_frames(),
				int(_stats["executions"]), _exec_track_name if _exec_active else "-", float(now - _exec_t0_ms) / 1000.0 if _exec_active else -1.0, int(EXEC_CAM_INTERP), int(EXEC_ROOT_SMOOTH),
				int(Engine.get_frames_per_second()), _pf_frames, _pf_dt_max * 1000.0, _pf_hitch, _pf_cam_still, _pf_exec_still, Engine.get_physics_frames() - _pf_phys0] + " | ".join(parts))
		_pf_acc = {}
		_pf_frames = 0
		_pf_dt_max = 0.0
		_pf_hitch = 0
		_pf_cam_still = 0
		_pf_exec_still = 0
		_pf_phys0 = Engine.get_physics_frames()
		_pf_next = now + 1000


func a_ms(us) -> float:
	return float(us) / 1000.0


func _is_host() -> bool:
	return multiplayer.multiplayer_peer == null or multiplayer.is_server()


func _gore():
	return get_node_or_null("/root/Gore")


func _process(dt: float) -> void:
	_dt_max_recent = maxf(_dt_max_recent * exp(-dt / 0.5), dt * 1000.0)
	if PERF and _exec_active:
		_pf_frames += 1
		_pf_dt_max = maxf(_pf_dt_max, dt)
		if dt > 0.025:
			_pf_hitch += 1
			var vrid := get_viewport().get_viewport_rid()
			_log("HITCH ms=%d pf=%d exec#%d %s te=%.2f dt=%.1fms since_kill=%.2fs since_shot=%dms render_cpu=%.1fms render_gpu=%.1fms last_kill_stages=%s" % [Time.get_ticks_msec(), Engine.get_physics_frames(), int(_stats["executions"]), _exec_track_name,
				float(Time.get_ticks_msec() - _exec_t0_ms) / 1000.0, dt * 1000.0, float(Time.get_ticks_msec() - _kill_ms) / 1000.0 if _kill_ms > 0 else -1.0, (Time.get_ticks_msec() - _last_shot_ms) if _last_shot_ms > 0 else -1,
				RenderingServer.viewport_get_measured_render_time_cpu(vrid), RenderingServer.viewport_get_measured_render_time_gpu(vrid), str(_kill_stages)])
		if _exec_cam != null and is_instance_valid(_exec_cam):
			var cpos: Vector3 = _exec_cam.get_global_transform_interpolated().origin
			if cpos.is_equal_approx(_pf_cam_last):
				_pf_cam_still += 1
			_pf_cam_last = cpos
		if _exec_player != null and is_instance_valid(_exec_player):
			var epos: Vector3 = (_exec_player as Node3D).global_position
			if epos.is_equal_approx(_pf_exec_last):
				_pf_exec_still += 1
			_pf_exec_last = epos
	if EXEC_TEST_GIVE_KNIFE and not _knife_given:
		_give_test_knife(dt)
	if not ENABLED or not _is_host():
		return
	_scan_t += dt
	if _scan_t < 0.1:
		return
	_scan_dt = _scan_t
	_scan_t = 0.0
	var now := Time.get_ticks_msec()
	var t_scan := Time.get_ticks_usec()
	for n in get_tree().get_nodes_in_group(&"npc"):
		if n is Node3D and n.is_inside_tree():
			_step(n, now)
	if PERF_SCAN or _exec_active:
		_pf("scan", t_scan)
	# forget freed NPCs
	for id in _npcs.keys():
		if not is_instance_valid(_npcs[id]["npc"]):
			_npcs.erase(id)


func _state(n) -> Dictionary:
	var id: int = n.get_instance_id()
	if not _npcs.has(id):
		var h = n.get("health")
		_npcs[id] = {"npc": n, "hp": float(h) if h != null else 0.0, "rolled": false, "down": false,
			"down_ms": 0, "area": null, "exec": false, "until_ms": 0, "reknocks": 0, "gone_ms": 0}
	return _npcs[id]


func _step(n, now: int) -> void:
	var h = n.get("health")
	if h == null:
		return
	var hp := float(h)
	var st := _state(n)
	var dealt: float = float(st["hp"]) - hp
	st["hp"] = hp
	if hp <= 0.0:
		if st["down"]:
			_clear_down(st)
		return
	var ragdoll: bool = n.get("_ragdolling") == true
	# ---- downed bookkeeping
	if st["down"]:
		if _squirm != null and SQUIRM_ENABLED and not st["exec"]:
			_squirm.call("update", n, _scan_dt)
		var want: float = float(int(st["until_ms"]) - now) / 1000.0
		if st["exec"]:
			want = maxf(want, 3.0)          # never stand up mid-execution
		if ragdoll:
			st["gone_ms"] = 0
			var left = n.get("_ragdoll_left")
			# stock apply_prop_knock (vehicle 4, explosion 2.8, prop 2.8) overwrites the timer: re-assert it
			if left != null and want > 0.3 and float(left) < want - 0.5 and int(n.get("net_carried_by")) == 0:
				_log("%s hold overwritten (left %.1f, want %.1f): re-asserted" % [str(n.name), float(left), want])
				n.set("_ragdoll_left", want)
		else:
			# stood up early: give the stock RPC 0.6 s, then re-knock (at most 4 times)
			if int(st["gone_ms"]) == 0:
				st["gone_ms"] = now
			elif want > 1.0 and now - int(st["gone_ms"]) > 600 and int(st["reknocks"]) < 4 and not bool(n.get("_vacant")) and n.has_method("apply_prop_knock"):
				st["reknocks"] = int(st["reknocks"]) + 1
				st["gone_ms"] = now
				n.call("apply_prop_knock", Vector3(0, 0.8, 0), (n as Node3D).global_position, want)
				n.set("_ragdoll_left", want)
				_log("%s stood up early: re-knocked for %.1f s (#%d)" % [str(n.name), want, int(st["reknocks"])])
			elif want <= 1.0 or int(st["reknocks"]) >= 4:
				_log("%s got back up" % str(n.name))
				st["cool_until"] = now + 8000
				_clear_down(st)
				return
		if is_instance_valid(st["area"]) and n.get("character") != null:
			(st["area"] as Node3D).global_position = (n.get("character") as Node).call("hips_world_position")
		return
	if not KNOCKDOWN_ENABLED or (n.has_method("is_protected_npc") and n.call("is_protected_npc")):
		return
	if n.has_method("is_family_crew") and n.call("is_family_crew"):
		return   # the player's own crew ignores player-sourced hits (gang_npc.gd): never knock down or offer Execute
	# ---- triggers
	var why := ""
	if dealt >= KNOCKDOWN_HEAVY_DMG:
		if _gun_hit(n):
			var roll := randf()
			var mxg = n.get("max_health")
			var frac := hp / maxf(float(mxg) if mxg != null else 50.0, 1.0)
			var yes := roll < EXEC_KNOCKDOWN_GUN_CHANCE
			_log("%s gun hit knockdown roll: %.3f < %.3f -> %s (damage %.0f, health %.0f = %.2f of max)" % [str(n.name), roll, EXEC_KNOCKDOWN_GUN_CHANCE, "KNOCKED DOWN" if yes else "no knockdown", dealt, hp, frac])
			if yes:
				why = "heavy gun hit %.0f (roll)" % dealt
		else:
			why = "heavy hit %.0f" % dealt
	elif not st["rolled"]:
		var mx = n.get("max_health")
		var mxf := float(mx) if mx != null else 50.0
		if hp <= mxf * KNOCKDOWN_HP_FRAC:
			st["rolled"] = true
			_stats["rolls"] += 1
			var rng := RandomNumberGenerator.new()
			rng.seed = str(n.get_path()).hash() + _stats["rolls"] * 7919
			if rng.randf() < KNOCKDOWN_LOWHP_CHANCE:
				_stats["rolls_hit"] += 1
				why = "low health roll"
			else:
				_log("%s low health roll: fights on" % str(n.name))
	if why == "":
		return
	if ragdoll:
		# already knocked down by something else: adopt it
		if why.begins_with("heavy"):
			_begin_down(n, st, now, why, false)
		return
	_begin_down(n, st, now, why, true)


var EXEC_TEST_GIVE_KNIFE := false       # TEST ONLY (set false / remove before sharing): give the LOCAL player one knife once per game session, about 3 s after the player exists, if they hold none
var _knife_given := false
var _knife_wait := 0.0


func _give_test_knife(dt: float) -> void:
	# local player only (group local_player), once per session; the knife goes into the normal inventory (so a save keeps it)
	var pl = null
	for p in get_tree().get_nodes_in_group(&"local_player"):
		pl = p
		break
	if pl == null or not is_instance_valid(pl):
		_knife_wait = 0.0
		return
	_knife_wait += dt
	if _knife_wait < 3.0:
		return
	var inv = pl.get("inventory")
	if inv == null or not inv.has_method("add") or not inv.has_method("count_of"):
		_knife_given = true
		_log("test knife: inventory API not found, not given")
		return
	_knife_given = true
	if int(inv.call("count_of", &"knife")) > 0:
		_log("test knife: player already has a knife, nothing given")
		return
	inv.call("add", &"knife", 1)
	_log("test knife: gave 1 knife to the local player (EXEC_TEST_GIVE_KNIFE)")


func _gun_hit(n) -> bool:
	# the damage just taken came from the player's own gun: the hit's source is the player and the player's drawn weapon is a gun
	if n.get("_last_source") != &"player":
		return false
	for p in get_tree().get_nodes_in_group(&"local_player"):
		var d = p.call("drawn_weapon") if p.has_method("drawn_weapon") else null
		if d != null and d.has_method("is_gun") and bool(d.call("is_gun")):
			return true
	return false


func _begin_down(n, st: Dictionary, now: int, why: String, do_knock: bool) -> void:
	if do_knock:
		if not n.has_method("apply_prop_knock"):
			return
		var dir := Vector3.ZERO
		var from: Vector3 = (n as Node3D).global_position
		var ls = n.get("_last_shot_dir")
		if ls is Vector3:
			dir = ls
		var secs := DOWNED_TIMEOUT_SEC if DOWNED_TIMEOUT_SEC > 0.0 else 9999.0
		n.call("apply_prop_knock", Vector3(0, 1.5, 0) + dir * 2.0, from, secs)
		if n.get("_ragdolling") != true:
			_log("%s knock refused (vacant/protected/carried): not marked down" % str(n.name))
			return
	# make sure the stock get-up waits for our timeout, not the short default
	n.set("_ragdoll_left", DOWNED_TIMEOUT_SEC if DOWNED_TIMEOUT_SEC > 0.0 else 9999.0)
	st["down"] = true
	st["down_ms"] = now
	st["until_ms"] = now + (int(DOWNED_TIMEOUT_SEC * 1000.0) if DOWNED_TIMEOUT_SEC > 0.0 else 2000000000)
	st["reknocks"] = 0
	st["gone_ms"] = 0
	if n.has_method("_end_brawl"):
		n.call("_end_brawl")   # do not resume brawling the moment it gets up
	_stats["knockdowns"] += 1
	if _squirm != null and SQUIRM_ENABLED:
		_squirm.call("begin", n, [])   # living NPCs are never cut (the game only dismembers corpses), so no lost limbs
	if EXECUTE_ENABLED:
		_build_area(n, st)
	_log("%s knocked down (%s), timeout %.0f s" % [str(n.name), why, DOWNED_TIMEOUT_SEC])


func _clear_down(st: Dictionary) -> void:
	if is_instance_valid(st["npc"]):
		_phys_cache.erase((st["npc"] as Object).get_instance_id())
	if _squirm != null and is_instance_valid(st["npc"]):
		_squirm.call("end", st["npc"])
	st["down"] = false
	if is_instance_valid(st["area"]):
		(st["area"] as Node).queue_free()
	st["area"] = null


# ---------------------------------------------------------------- Execute prompt (mirrors Player._build_revive_area)
func _build_area(n, st: Dictionary) -> void:
	if not ResourceLoader.exists("res://scripts/gameplay/interactable.gd"):
		return
	var script = load("res://scripts/gameplay/interactable.gd")
	var area = script.new()
	area.name = "ExecuteArea"
	var dn = n.get("display_name")
	area.display_name = String(dn) if dn != null else "citizen"
	area.verb = "Execute"
	area.hold_time = EXECUTE_HOLD_SEC
	area.max_distance = EXECUTE_REACH
	area.interact_priority = 4
	area.sound_on_interact = &""
	area.punch_on_interact = false
	area.server_reach_slack = 1.5
	var id: int = n.get_instance_id()
	area.prompt_provider = _prompt.bind(id)
	area.usable_check = _usable.bind(id)
	var shape := CollisionShape3D.new()
	var ball := SphereShape3D.new()
	ball.radius = 0.85
	shape.shape = ball
	area.add_child(shape)
	n.add_child(area)
	area.collision_layer = 8
	area.enabled = true
	area.interacted.connect(_on_interacted.bind(id))
	st["area"] = area
	if n.get("character") != null:
		(area as Node3D).global_position = (n.get("character") as Node).call("hips_world_position")


func _prompt(_player, id: int) -> String:
	var st = _npcs.get(id)
	if st == null or not is_instance_valid(st["npc"]):
		return "Execute"
	var dn = st["npc"].get("display_name")
	return "Execute %s" % (String(dn) if dn != null else "citizen")


func _live_ok(n, player) -> bool:
	if n == null or not is_instance_valid(n) or float(n.get("health")) <= 0.0 or n.get("_ragdolling") != true:
		return false
	if int(n.get("net_carried_by")) != 0:
		return false
	if player != null and is_instance_valid(player):
		for m in ["is_dead", "is_downed", "is_in_vehicle"]:
			if player.has_method(m) and bool(player.call(m)):
				return false
	return true


func _usable(_player, id: int) -> bool:
	var st = _npcs.get(id)
	return st != null and is_instance_valid(st["npc"]) and st["down"] and not st["exec"] and float(st["hp"]) > 0.0 and _live_ok(st["npc"], _player)


# ---------------------------------------------------------------- execution
var _exec_active := false
var _exec_player = null
var _exec_cam: Camera3D = null
var _exec_cinematic := false
var _exec_body_was := false
var _exec_hand_was := true
var _exec_id := 0
var _exec_mod = null
var _exec_base := Vector3.ZERO     # executor world position after the snap
var _exec_f := Vector3.FORWARD     # executor facing (horizontal) after the snap
var _exec_left := Vector3.LEFT
var _exec_root_track = null        # executor track dict whose root[] is applied to the player node
var _exec_t0_ms := 0
var _exec_root_log := 0
var _exec_track_name := "STOMP"
var _exec_deadline_ms := 0
var _exec_sk = null
var _exec_sk_y0 := 0.0
var _prev_cam: Camera3D = null


func _on_interacted(player, id: int) -> void:
	if not _is_host() or _exec_active:
		return
	if player.get("is_local") == false:
		return
	var st = _npcs.get(id)
	if st == null or not is_instance_valid(st["npc"]) or st["exec"] or not st["down"] or not _live_ok(st["npc"], player):
		return
	st["exec"] = true
	_stats["executions"] += 1
	var victim = st["npc"]
	_victim_ref = weakref(victim)
	_log("execution start: %s by %s" % [str(victim.name), str(player.name)])
	var contact := STOMP_CONTACT
	var total := STOMP_LEN
	var mod = null
	var cv = player.get("character")
	var sk = cv.get("skeleton") if cv != null else null
	var ex = null
	var trk: Dictionary = _lib_track
	_exec_lib = _lib
	if _lib != null:
		if EXEC_TRACK_BY_WEAPON:
			var tn := _track_for(player)
			_exec_track_name = tn
			_exec_lib = _lib
			if tn == "RIFLE_PIN":
				_pin_plan_d = _pin_plan(victim)
				if _pin_plan_d.has("why"):
					_log("pin: %s -> procedural pin instead" % String(_pin_plan_d["why"]))
					tn = _first_track(["RIFLE", "RIFLE_SHOT"], "PISTOL_HEAD")
					if EXEC_STRIKE_TABLE and EXEC_RIFLE_VARIANT in ["pin", "auto"] and _strike_track_dict("STRIKE_BUTT") != null:
						tn = "STRIKE_BUTT"   # no room for the foot pin: the butt strike (different start spot) instead of the procedural pin
						_log("pin refused: rifle butt strike instead")
					_exec_track_name = tn
			if tn == "RIFLE_PIN" and _pin_lib != null:
				trk = (_pin_lib as Script).get_script_constant_map()["RIFLE_PIN"]
				_exec_lib = _pin_lib
			elif _is_strike_track(tn) and _strike_track_dict(tn) != null:
				trk = _strike_track_dict(tn)
				_exec_lib = _strike_lib
			elif _lib_map.get(tn) is Dictionary:
				trk = _lib_map[tn]
			_log("execution track: %s (source %s)" % [tn, "pin table" if _exec_lib == _pin_lib else ("strike table" if _exec_lib == _strike_lib and _strike_lib != null else _lib_name)])
		ex = trk.get("executor", trk)
		total = float(trk.get("duration", trk.get("length", STOMP_LEN)))
		contact = float(trk.get("contact_time", trk.get("contact", STOMP_CONTACT)))
	st["until_ms"] = maxi(int(st["until_ms"]), Time.get_ticks_msec() + int((total + 2.0) * 1000.0))
	_exec_active = true
	if PERF:
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)   # for the HITCH lines
	_exec_player = player
	_exec_id += 1
	var xid := _exec_id
	_exec_deadline_ms = Time.get_ticks_msec() + int((total + 2.5) * 1000.0)
	if EXEC_SHOT_CLIP_CLOCK:
		# _exec_phys fires the shot when the clip clock reaches the contact; this timer is only a late fallback (no physics tick)
		get_tree().create_timer(contact + float(EXEC_CONTACT_SHIFT.get(_exec_track_name, 0.0)) + 1.0).timeout.connect(_contact_once.bind(player, id, xid, "fallback timer"))
	else:
		get_tree().create_timer(contact + float(EXEC_CONTACT_SHIFT.get(_exec_track_name, 0.0))).timeout.connect(_contact.bind(player, id, xid))
	get_tree().create_timer(total + 0.1).timeout.connect(_finish.bind(null, id, xid))
	_begin_cinematic(player, victim)
	if EXEC_SNAP and ex is Dictionary and _exec_track_name == "RIFLE_PIN":
		_snap_pin(player, victim, _pin_plan_d)
	elif EXEC_SNAP and ex is Dictionary and _is_strike_track(_exec_track_name):
		_snap_strike(player, victim, trk)
	elif EXEC_SNAP and ex is Dictionary:
		if ex.has("start"):
			_snap_executor(player, victim, ex["start"])
		elif ex.has("start_pos"):
			_snap_executor(player, victim, [ex["start_pos"], float(ex.get("start_yaw", 0.0))])
	if not EXEC_TRACK_BY_WEAPON:
		_exec_track_name = EXEC_TRACK
	_exec_sk = sk
	_exec_sk_y0 = (sk as Node3D).position.y if sk != null else 0.0
	_exec_root_track = null
	_grab_done = false
	end_grab()
	_exec_contact_s = contact + float(EXEC_CONTACT_SHIFT.get(_exec_track_name, 0.0))
	_shot_fired = false
	_shot_te = -1.0
	_exec_vid = id
	_exec_phys_t = 0.0
	_exec_t0_ms = Time.get_ticks_msec()
	_exec_root_log = 0
	if EXEC_ROOT_MOTION and ex is Dictionary and _exec_lib != null and _lib_has(_exec_lib, "root_offset") and not (ex.get("root", []) as Array).is_empty():
		_exec_root_track = ex
	_grip_neutral = Quaternion(0, 0, 0, 0)
	_skull_last = null
	_skull_locked = null
	_pin = _pin_pending if _exec_track_name == "RIFLE_PIN" else null
	_pin_pending = null
	_strike = _strike_pending if _is_strike_track(_exec_track_name) else null
	_strike_pending = null
	_post_xf = {}
	_grip_logged = false
	_swivel_last = null
	if sk != null and (sk as Skeleton3D).find_bone("hand.r") >= 0:
		_grip_neutral = (sk as Skeleton3D).get_bone_pose_rotation((sk as Skeleton3D).find_bone("hand.r"))   # the game's own hold pose for this weapon
	if _is_pin_track(_exec_track_name) and _exec_track_name != "RIFLE_PIN":
		_exec_root_track = null       # procedural pin: the approach to the victim's chest is placed by _pin_tick instead of the clip's hip travel
	if EXEC_ANIM and sk != null:
		mod = ExecMod.new()
		mod.name = "ExecMod"
		mod.table = STOMP
		mod.length = total
		mod.start_ms = Time.get_ticks_msec()
		if ex is Dictionary:
			if _lib_has(_exec_lib, "set_rest_from_skeleton"):
				_exec_lib.call("set_rest_from_skeleton", sk)
			mod.absolute = String(trk.get("mode", _lib_mode)) == "absolute"
			mod.flip_xz = EXEC_FLIP_XZ
			mod.sampler = _make_sampler(_exec_lib, ex)
			mod.pos_sampler = _make_pos_sampler(_exec_lib, ex)
			var kprof = EXEC_DROP.get(_exec_track_name)
			if EXEC_KNEEL and kprof is Array and not _kneel_keys.is_empty():
				var kp: Array = kprof
				mod.kneel_keys = _kneel_keys
				mod.kneel_s_fn = func(tk: float) -> float:
					return _prof_k(kp, tk)
			var lean_deg = EXEC_LEAN.get(_exec_track_name)
			var lprof = EXEC_DROP.get(_exec_track_name)
			if lean_deg is float and lprof is Array:
				var ld: float = lean_deg
				var lp: Array = lprof
				mod.lean_fn = func(tt: float) -> Quaternion:
					return Quaternion(Vector3(1, 0, 0), deg_to_rad(ld * _prof_k(lp, tt)))
		mod.logger = _log
		_ik_log = -1
		var want_ik: bool = EXEC_AIM_IK and _ik != null and (_is_shot_track(_exec_track_name) or _is_strike_track(_exec_track_name))
		if want_ik or (EXEC_KNEE_GUARD and _ik != null):
			mod.post_fn = func(skel, tt: float) -> void:
				if want_ik:
					_ik_post(player, skel, tt)
				else:
					_knee_guard(skel, tt)
		sk.add_child(mod)
		mod.active = true
		_exec_mod = mod


func _lib_has(lib, fname: String) -> bool:
	for m in (lib as Script).get_script_method_list():
		if String(m["name"]) == fname:
			return true
	return false


func _strike_warp(executor_track) -> Array:
	# [strike_from_t, contact_t] of a strike track, or [] when it has none / EXEC_STRIKE_SNAP is off
	if not (executor_track is Dictionary) or EXEC_STRIKE_SNAP >= 0.999 or EXEC_STRIKE_SNAP <= 0.05:
		return []
	var sp = (executor_track as Dictionary).get("strike")
	if not (sp is Dictionary) or not sp.has("strike_from_t") or not sp.has("contact_t"):
		return []
	var f := float(sp["strike_from_t"])
	var c := float(sp["contact_t"])
	return [f, c] if c > f + 0.02 else []


func _warp_t(w: Array, t: float) -> float:
	# real time -> table time. The contact stays at contact_t; [strike_from_t, contact_t] is played in EXEC_STRIKE_SNAP of its length
	var f: float = w[0]
	var c: float = w[1]
	var rf: float = c - EXEC_STRIKE_SNAP * (c - f)
	if t >= c:
		return t
	if t <= rf:
		return t * f / maxf(rf, 0.05)
	var u := (t - rf) / (c - rf)
	return f + (c - f) * u * u


func _make_sampler(lib, executor_track) -> Callable:
	var wp := _strike_warp(executor_track) if lib == _strike_lib else []
	return func(t: float):
		if EXEC_PIN_FREEZE_T >= 0.0 and lib == _pin_lib:
			t = EXEC_PIN_FREEZE_T
		if EXEC_STRIKE_FREEZE_T >= 0.0 and lib == _strike_lib:
			t = EXEC_STRIKE_FREEZE_T
		elif not wp.is_empty():
			t = _warp_t(wp, t)
		var t0 := Time.get_ticks_usec()
		var r = lib.call("sample", executor_track, t)
		_pf("sample", t0)
		return r


func _make_pos_sampler(lib, executor_track) -> Callable:
	var fn := "sample_body_pos" if _lib_has(lib, "sample_body_pos") else "root_offset"
	var wp := _strike_warp(executor_track) if lib == _strike_lib else []
	return func(t: float):
		if EXEC_STRIKE_FREEZE_T >= 0.0 and lib == _strike_lib:
			t = EXEC_STRIKE_FREEZE_T
		elif not wp.is_empty():
			t = _warp_t(wp, t)
		var v = lib.call(fn, executor_track, t)
		if not (v is Vector3):
			return Vector3.ZERO
		if fn == "root_offset" and EXEC_ROOT_MOTION:
			var ny := 0.0
			var nd2 = EXEC_ROOT_NUDGE.get(EXEC_TRACK if not EXEC_TRACK_BY_WEAPON else _exec_track_name, Vector3.ZERO)
			if nd2 is Vector3:
				var kk := clampf(t / maxf(EXEC_NUDGE_RAMP, 0.01), 0.0, 1.0)
				ny = (nd2 as Vector3).y * kk * kk * (3.0 - 2.0 * kk)   # extra hips drop (kneeling) blended in
			return Vector3(0, (v as Vector3).y + ny, 0)   # x/z move the node, the height change goes to the hips
		return v


func _is_grab_track(tn: String) -> bool:
	# victim lifted by the executor's left hand (pistol, and the optional rifle "lift" variant)
	return tn == "PISTOL_HEAD" or tn == "RIFLE_ALT"


func _is_pin_track(tn: String = "") -> bool:
	# rifle "pin": victim stays on the floor under the executor's planted foot
	var t := tn if tn != "" else _exec_track_name
	return t == "RIFLE" or t == "RIFLE_SHOT" or t == "RIFLE_PIN"


func _is_shot_track(tn: String) -> bool:
	return tn == "PISTOL_HEAD" or tn == "RIFLE_ALT" or tn == "RIFLE_SHOT" or tn == "RIFLE" or tn == "RIFLE_PIN"


func _is_gun_fx_track(tn: String) -> bool:
	return _is_shot_track(tn) or tn == "RIFLE"   # RIFLE (floor stomp clip) also fires a FakeShot


func _first_track(names: Array, fallback: String) -> String:
	for n in names:
		if _lib_map.get(n) is Dictionary:
			return n
	return fallback


var _exec_weapon_id := ""


func _track_for(player) -> String:
	var d = player.call("drawn_weapon") if player.has_method("drawn_weapon") else null
	_exec_weapon_id = String(d.get("id")) if (d != null and d.get("id") != null) else ""
	if d == null:
		_log("no drawn weapon (holstered=%s): STOMP" % (str(player.call("is_weapon_holstered")) if player.has_method("is_weapon_holstered") else "?"))
		return "STOMP"
	var id := String(d.get("id")) if d.get("id") != null else ""
	_log("held weapon id=%s holstered=%s" % [id, str(player.call("is_weapon_holstered")) if player.has_method("is_weapon_holstered") else "?"])
	var strike_ok := func(tn: String) -> bool:
		return EXEC_STRIKE_TABLE and _strike_track_dict(tn) != null
	if id.contains("knife"):
		if strike_ok.call("STRIKE_KNIFE"):
			return "STRIKE_KNIFE"
		return "STOMP" if EXEC_KNIFE_USES_STOMP else "KNIFE_STAB"
	if id.contains("rifle"):
		if EXEC_RIFLE_VARIANT == "butt" or (EXEC_RIFLE_VARIANT in ["pin", "auto"] and EXEC_RIFLE_BUTT_CHANCE > 0.0 and randf() < EXEC_RIFLE_BUTT_CHANCE):
			if strike_ok.call("STRIKE_BUTT"):
				return "STRIKE_BUTT"
			_log("rifle butt needs EXEC_STRIKE_TABLE and the strike table: foot pin instead")
		if EXEC_RIFLE_VARIANT == "lift":
			return _first_track(["RIFLE_ALT", "RIFLE_SHOT"], "PISTOL_HEAD")
		if EXEC_PIN_TABLE and _pin_lib != null:
			return "RIFLE_PIN"
		return _first_track(["RIFLE", "RIFLE_SHOT"], "PISTOL_HEAD")
	if id.contains("pistol") or id.contains("shotgun") or id.contains("rifle") or (d.has_method("is_gun") and bool(d.call("is_gun"))):
		return "PISTOL_HEAD"
	var melee: bool = id.contains("bat") or id.contains("baton") or int(d.get("weapon_kind") if d.get("weapon_kind") != null else 0) == 1
	if melee and strike_ok.call("STRIKE_BAT"):
		return "STRIKE_BAT"
	return "STOMP"


func _victim_frame(victim) -> Dictionary:
	# fwd = horizontal direction the victim "faces" for the tables: for a supine body, hips minus head
	var cv = victim.get("character")
	var hips: Vector3 = (victim as Node3D).global_position
	var fwd := Vector3(0, 0, 1)
	if cv != null:
		hips = (cv as Node).call("hips_world_position")
		var sk = cv.get("skeleton")
		var hb: int = sk.find_bone("head") if sk != null else -1
		var gg = _gore()
		if hb >= 0 and gg != null and gg.has_method("_bone_world"):
			var head: Vector3 = (gg.call("_bone_world", cv, sk, hb) as Transform3D).origin
			var d: Vector3 = head - hips
			d.y = 0.0
			if d.length() > 0.15:
				fwd = d.normalized()
	return {"pos": hips, "fwd": fwd}


func _snap_executor(player, victim, start) -> void:
	# start: original table {"pos": Vector3, "yaw_deg": float}  or private table (Vector3 start_pos, float start_yaw radians)
	var vf := _victim_frame(victim)
	var f0: Vector3 = vf["fwd"]
	if EXEC_FLIP_FWD:
		f0 = -f0
	var pos: Vector3
	var yaw_rad: float
	if start is Dictionary:
		pos = start["pos"]
		yaw_rad = deg_to_rad(float(start["yaw_deg"]))
	else:
		pos = start[0]
		yaw_rad = float(start[1])
	var left := Vector3.UP.cross(f0)
	var to: Vector3 = (vf["pos"] as Vector3) + left * pos.x + f0 * pos.z
	to.y = (victim as Node3D).global_position.y + 0.05
	var f: Vector3 = f0.rotated(Vector3.UP, yaw_rad + EXEC_SNAP_YAW_OFFSET)
	_exec_base = to
	_exec_f = f
	_exec_left = Vector3.UP.cross(f)
	if player.has_method("teleport"):
		player.call("teleport", to)
	if player.has_method("set_look_angles"):
		player.call("set_look_angles", atan2(-f.x, -f.z), 0.0)
	if player.has_method("reset_physics_interpolation"):
		player.call("reset_physics_interpolation")
	_log("executor snapped to %s facing %s (victim fwd %s, flip=%s)" % [str(to), str(f), str(f0), str(EXEC_FLIP_FWD)])


var _god_tok = null   # {"p": WeakRef, "prev": bool}


func begin_god(player) -> void:
	if not EXEC_GODMODE or _god_tok != null:
		return
	if player == null or not is_instance_valid(player) or player.get("dev_immortal") == null:
		return
	_god_tok = {"p": weakref(player), "prev": bool(player.get("dev_immortal"))}
	player.set_meta("exec_prev_immortal", bool(_god_tok["prev"]))
	player.set("dev_immortal", true)
	_log("god mode on (previous dev_immortal=%s)" % str(_god_tok["prev"]))


func end_god() -> void:
	if _god_tok == null:
		return
	var tok = _god_tok
	_god_tok = null
	var p = (tok["p"] as WeakRef).get_ref()
	if p == null or not is_instance_valid(p):
		return
	if bool(p.get("dev_immortal")) != true:
		return   # someone else (cheat toggle) changed it: keep their value
	p.set("dev_immortal", bool(tok["prev"]))
	if p.has_meta("exec_prev_immortal"):
		p.remove_meta("exec_prev_immortal")
	_log("god mode off (dev_immortal restored to %s)" % str(tok["prev"]))


func _prof_k(prof: Array, tq: float) -> float:
	var k2 := 0.0
	if tq >= float(prof[1]) and tq < float(prof[2]):
		k2 = (tq - float(prof[1])) / maxf(float(prof[2]) - float(prof[1]), 0.01)
	elif tq >= float(prof[2]) and tq < float(prof[3]):
		k2 = 1.0
	elif tq >= float(prof[3]) and tq < float(prof[4]):
		k2 = 1.0 - (tq - float(prof[3])) / maxf(float(prof[4]) - float(prof[3]), 0.01)
	k2 = clampf(k2, 0.0, 1.0)
	return k2 * k2 * (3.0 - 2.0 * k2)


func _begin_cinematic(player, victim) -> void:
	begin_god(player)
	if EXEC_LOCK_INPUT:
		var ui = get_node_or_null("/root/UIManager")
		if ui != null and ui.has_method("set_cinematic"):
			ui.call("set_cinematic", true)
			_exec_cinematic = true
	if EXEC_CINEMATIC_CAM:
		var wr = load("res://scripts/world/world_runtime.gd")
		var cur = wr.get("current") if wr != null else null
		var host = cur.get("local_fx") if cur != null else null
		if host == null:
			host = get_tree().current_scene
		if host != null:
			_prev_cam = get_viewport().get_camera_3d()
			_exec_cam = Camera3D.new()
			_exec_cam.name = "ExecCam"
			if EXEC_CAM_INTERP:
				_exec_cam.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_ON
			host.add_child(_exec_cam)
			_cam_mode = ""
			_cam_cut = true
			_place_cam(player, victim)
			_exec_cam.make_current()
			var bv = player.get("body_visual")
			if bv != null:
				_exec_body_was = bool(bv.visible)
				bv.visible = true
			var hand = player.get("hand")
			if hand != null:
				_exec_hand_was = bool(hand.visible)
				hand.visible = false


var _cam_mode := ""
var _cam_cut := true
var _cam_choice := 0


func _place_cam(player, victim) -> void:
	if _exec_cam == null or not is_instance_valid(_exec_cam):
		return
	var vf := _victim_frame(victim)
	var side := Vector3.UP.cross(vf["fwd"]).normalized()
	var target: Vector3 = vf["pos"] + Vector3.UP * 0.5
	var want: Vector3 = target + side * 2.6 + (vf["fwd"] as Vector3) * -0.8 + Vector3.UP * 1.5
	var mode := "default"
	var cands: Array = [want]
	if (_pin != null or _hold != null or _strike != null) and player != null and is_instance_valid(player):
		# side views of the executor and the victim; the first candidate with a clear line of sight is kept for this phase
		var f2: Vector3 = (_hold["f"] as Vector3) if _hold != null else -(player as Node3D).global_basis.z
		f2.y = 0.0
		f2 = f2.normalized()
		var r2: Vector3 = -Vector3.UP.cross(f2)          # executor's right (weapon side)
		var hgt := 1.2 if _hold != null else 0.7
		mode = "hold" if _hold != null else ("pin" if _pin != null else "strike")
		target = ((player as Node3D).global_position + vf["pos"]) * 0.5 + Vector3.UP * hgt
		var dist := 2.4
		cands = [target + r2 * dist - f2 * 0.4 + Vector3.UP * 0.4, target - r2 * dist - f2 * 0.4 + Vector3.UP * 0.4,
			target + (r2 - f2).normalized() * dist + Vector3.UP * 0.6, target + (-r2 - f2).normalized() * dist + Vector3.UP * 0.6,
			target + (r2 + f2).normalized() * dist + Vector3.UP * 0.6]
	var w: World3D = (victim as Node3D).get_world_3d()
	var ex_rids: Array = []
	if player is CollisionObject3D:
		ex_rids.append((player as CollisionObject3D).get_rid())
	if victim is CollisionObject3D:
		ex_rids.append((victim as CollisionObject3D).get_rid())
	var vsim = victim.get("character").get("_simulator") if victim.get("character") != null else null
	if vsim != null:
		for c in (vsim as Node).get_children():
			if c is CollisionObject3D:
				ex_rids.append((c as CollisionObject3D).get_rid())
	if mode != _cam_mode:
		_cam_mode = mode
		_cam_choice = 0
		if w != null:
			# score: clear lines from the camera to the executor's head, hips and the victim, plus free distance toward the camera spot
			var best := -1.0
			var looks: Array = [target, (player as Node3D).global_position + Vector3.UP * 1.6, (player as Node3D).global_position + Vector3.UP * 0.9, (vf["pos"] as Vector3) + Vector3.UP * 0.2]
			for i in cands.size():
				var q0 := PhysicsRayQueryParameters3D.create(target, cands[i], 0xFFFFFFFF, ex_rids)
				var h0 := w.direct_space_state.intersect_ray(q0)
				var free: float = target.distance_to(cands[i]) if h0.is_empty() else target.distance_to(h0["position"])
				var cam_at: Vector3 = cands[i] if h0.is_empty() else (h0["position"] as Vector3) + (target - (h0["position"] as Vector3)).normalized() * 0.25
				var seen := 0
				for lk in looks:
					var q1 := PhysicsRayQueryParameters3D.create(cam_at, lk, 0xFFFFFFFF, ex_rids)
					if w.direct_space_state.intersect_ray(q1).is_empty():
						seen += 1
				var score: float = seen * 10.0 + minf(free, 2.4)
				if score > best + 0.05:
					best = score
					_cam_choice = i
		_log("camera: %s view, candidate %d" % [mode, _cam_choice])
		_cam_cut = true
	want = cands[clampi(_cam_choice, 0, cands.size() - 1)]
	# keep the camera inside the room: pull it in along the ray from the target if something is in the way
	if w != null:
		var q := PhysicsRayQueryParameters3D.create(target, want, 0xFFFFFFFF, ex_rids)
		var hit := w.direct_space_state.intersect_ray(q)
		if not hit.is_empty():
			want = (hit["position"] as Vector3) + (target - (hit["position"] as Vector3)).normalized() * 0.25
	_exec_cam.global_position = want
	_exec_cam.look_at(target)
	if EXEC_CAM_INTERP and _cam_cut:
		_cam_cut = false
		_exec_cam.reset_physics_interpolation()   # a cut must not glide


# ---------------------------------------------------------------- held-victim shot: timing, aim IK, grab IK
# Timeline (clip seconds): grab_start-0.35 left arm reaches for the victim's collar -> grab_start hand closes, victim lifted over
# EXEC_GRAB_LIFT_SEC and then driven rigidly from the left hand (collar = hand + offset recorded at the grab) -> right arm aims the real
# barrel at the skull -> (rifle) shove to EXEC_RIFLE_STAND_DIST, left hand to the foregrip -> shot: victim released, hit from the muzzle.
func _grab_start_s() -> float:
	return float(EXEC_GRAB_START_BY_TRACK.get(_exec_track_name, EXEC_GRAB_START))


func _is_rifle_track() -> bool:
	return _exec_track_name.begins_with("RIFLE")


func _shove_s() -> float:
	return _exec_contact_s - EXEC_RIFLE_SHOVE_LEAD if (_exec_track_name == "RIFLE_ALT" and EXEC_RIFLE_SHOVE) else 1e9


func _ramp(t: float, a: float, b: float) -> float:
	var k := clampf((t - a) / maxf(b - a, 0.001), 0.0, 1.0)
	return k * k * (3.0 - 2.0 * k)


func _aim_weight(t: float) -> float:
	var c := _exec_contact_s
	var a0 := maxf(_grab_start_s() + EXEC_GRAB_LIFT_SEC, c - 0.9) if (EXEC_GRAB and _is_grab_track(_exec_track_name)) else c - 0.8
	if _exec_track_name == "RIFLE_ALT" and EXEC_RIFLE_SHOVE:
		a0 = minf(maxf(a0, _shove_s()), c - 0.4)
	var a1 := minf(a0 + 0.35, c - 0.1)
	var cs := _shot_c(t)
	return _ramp(t, a0, a1) * (1.0 - _ramp(t, cs + 0.3, cs + 0.6))


func _grab_hand_weight(t: float) -> float:
	var gs := _grab_start_s()
	var w := _ramp(t, gs - 0.35, gs)
	if not _is_grab_track(_exec_track_name):
		return 0.0
	var e := (_shove_s() + 0.1) if (_exec_track_name == "RIFLE_ALT" and EXEC_RIFLE_SHOVE) else (_shot_c(t) + 0.05)
	return w * (1.0 - _ramp(t, e, e + 0.25))


func _foregrip_weight(t: float) -> float:
	if _is_pin_track():
		return _aim_weight(t)
	if not (_exec_track_name == "RIFLE_ALT" and EXEC_RIFLE_SHOVE):
		return 0.0
	var s := _shove_s() + 0.1
	var cs := _shot_c(t)
	return _ramp(t, s, s + 0.3) * (1.0 - _ramp(t, cs + 0.3, cs + 0.6))


func _exec_frame(player) -> Array:
	# [forward, left] of the executor: frozen at the grab, else the player's current facing (player node faces -Z)
	var f: Vector3 = _hold["f"] if _hold != null else -(player as Node3D).global_basis.z
	f.y = 0.0
	f = f.normalized() if f.length() > 0.01 else _exec_f
	return [f, Vector3.UP.cross(f)]


func _save_rot(sk: Skeleton3D, ids: Array) -> Array:
	var out := []
	for i in ids:
		out.append(sk.get_bone_pose_rotation(i))
	return out


func _blend_rot(sk: Skeleton3D, ids: Array, saved: Array, w: float) -> void:
	if w >= 0.999:
		return
	for k in ids.size():
		var a: Quaternion = saved[k]
		var b: Quaternion = sk.get_bone_pose_rotation(ids[k])
		if a.dot(b) < 0.0:
			b = -b
		sk.set_bone_pose_rotation(ids[k], a.slerp(b, w))


var _ik_due := false   # a log line is due this frame: build the dbg strings only then


func _ik_post(player, sk: Skeleton3D, t: float) -> void:
	var t0 := Time.get_ticks_usec()
	_ik_due = int(t * 5.0) != _ik_log
	_ik_post_impl(player, sk, t)
	if EXEC_KNEE_GUARD:
		_knee_guard(sk, t)
	_pf("ik_post", t0)


var _knee_log_ms := 0


# Last step of the ExecMod post-pass (inside the modifier, so it sees the clip + IK pose): a leg whose knee bends backwards
# (hyperextended hinge, or knee behind the hip-ankle line) is re-solved hinge-only with the ankle kept (hood_exec_ik.gd knee_guard).
func _knee_guard(sk: Skeleton3D, t: float) -> void:
	if _ik == null or sk == null:
		return
	var up_m: Vector3 = (sk.global_transform.basis.inverse() * Vector3.UP).normalized()
	var fired := ""
	for sd in [".l", ".r"]:
		var iu := sk.find_bone("upperleg" + sd)
		var il := sk.find_bone("lowerleg" + sd)
		var ifo := sk.find_bone("foot" + sd)
		if iu < 0 or il < 0 or ifo < 0:
			continue
		var r: Dictionary = _ik.call("knee_guard", sk, iu, il, ifo, 10.0, up_m)
		if bool(r["fired"]):
			fired += "%s %s bend=%.0f knee_dot=%.2f toe_dot=%.2f ankle_shift=%.3f; " % [sd, String(r["why"]), float(r["bend_deg"]), float(r["knee_dot"]), float(r["toe_dot"]), float(r["err"])]
	if fired != "":
		_record_post(sk, sk.global_transform)
		var now := Time.get_ticks_msec()
		if now - _knee_log_ms > 500:
			_knee_log_ms = now
			_log("knee guard t=%.2f %s: %s" % [t, _exec_track_name, fired])


func _ik_post_impl(player, sk: Skeleton3D, t: float) -> void:
	if player == null or not is_instance_valid(player) or _ik == null:
		return
	var ids := {}
	for bn in ["upperarm.l", "lowerarm.l", "hand.l", "upperarm.r", "lowerarm.r", "hand.r"]:
		ids[bn] = sk.find_bone(bn)
		if int(ids[bn]) < 0:
			return
	var gx: Transform3D = sk.global_transform
	var inv: Transform3D = gx.affine_inverse()
	var binv: Basis = gx.basis.inverse()
	var sc: float = gx.basis.get_scale().x
	var fr := _exec_frame(player)
	var l: Vector3 = fr[1]
	if _is_strike_track(_exec_track_name):
		var sd := _strike_ik(player, sk, t, gx, inv, sc)
		_record_post(sk, gx)
		if sd != "" and int(t * 10.0) != _ik_log:
			_ik_log = int(t * 10.0)
			_log("ik t=%.2f %s" % [t, sd])
		return
	var rifle := _is_rifle_track()
	var cv = player.get("character")
	var mh = _muzzle_in_hand(cv)
	var wR := _aim_weight(t) if EXEC_AIM_IK else 0.0
	var wF := _foregrip_weight(t) if EXEC_AIM_IK else 0.0
	var wL := _grab_hand_weight(t) if (EXEC_GRAB and EXEC_AIM_IK) else 0.0
	var rb := [ids["upperarm.r"], ids["lowerarm.r"], ids["hand.r"]]
	var lb := [ids["upperarm.l"], ids["lowerarm.l"], ids["hand.l"]]
	var dbg := ""
	# 1) right arm. Wanted hand rotation: weapon upright, barrel (Muzzle +Z) along d. Wanted wrist position: pistol = the muzzle on the
	#    shoulder->skull line, distance chosen (6..45 cm) so a STRAIGHT wrist puts the elbow exactly upper-arm length from the shoulder;
	#    rifle = butt in the shoulder pocket. Then hinge-only two-bone IK to the wrist (elbow toward where a straight wrist wants it),
	#    hand set to the wanted rotation with its twist moved into the forearm. Residual barrel error is fixed by a small wrist turn.
	var wB := maxf(wR, wF) if (rifle and _exec_track_name != "RIFLE_PIN") else 0.0
	var bi_body := sk.find_bone("body")
	if wB > 0.001 and bi_body >= 0 and absf(EXEC_RIFLE_BLADE_DEG) > 0.1:
		# bladed stance: turn the torso right about the model up axis; the thighs are counter-rotated so the legs stay planted
		var upm: Vector3 = (binv * Vector3.UP).normalized()
		var qb := Quaternion(upm, -deg_to_rad(EXEC_RIFLE_BLADE_DEG) * wB)
		var legs := []
		for ln in ["upperleg.l", "upperleg.r"]:
			var li := sk.find_bone(ln)
			if li >= 0:
				legs.append([li, _ik.call("bone_q", sk, li)])
		_ik.call("rotate_bone_model", sk, bi_body, qb)
		for lg in legs:
			var lp: int = sk.get_bone_parent(int(lg[0]))
			sk.set_bone_pose_rotation(int(lg[0]), (_ik.call("bone_q", sk, lp).inverse() * (lg[1] as Quaternion)).normalized())
	if wR > 0.001 and mh != null:
		var skull = _aim_skull(t)
		if skull != null:
			var saved := _save_rot(sk, rb)
			var mx: Transform3D = mh
			var tm: Vector3 = inv * (skull as Vector3)
			var s: Vector3 = sk.get_bone_global_pose(rb[0]).origin
			var up_m: Vector3 = (binv * Vector3.UP).normalized()
			var neutral: Quaternion = sk.get_bone_rest(rb[2]).basis.orthonormalized().get_rotation_quaternion()   # rest wrist: barrel 14 deg off the forearm (measured)
			var hro: Vector3 = sk.get_bone_rest(rb[2]).origin
			var outw: Vector3 = (binv * (-l)).normalized()
			if not _grip_logged:
				_grip_logged = true
				var hd: Vector3 = hro.normalized()
				var restq: Quaternion = sk.get_bone_rest(rb[2]).basis.orthonormalized().get_rotation_quaternion()
				var ah: Vector3 = mx.basis.z.normalized()
				_log("grip calib: game hold q %s muzzle in hand %s barrel(hand) %s | barrel vs forearm: rest wrist %.0f deg, game hold wrist %.0f deg, game-hold vs rest %.0f deg" % [str(_grip_neutral), str(mx.origin), str(ah), rad_to_deg((restq.inverse() * hd).angle_to(ah)), rad_to_deg((neutral.inverse() * hd).angle_to(ah)), rad_to_deg(restq.angle_to(neutral))])
			var sp = _rifle_stock(cv) if rifle else null
			var o := {"up": up_m, "down_out": ((binv * Vector3.DOWN).normalized() + outw * (0.8 if rifle else 0.5)).normalized(),
				"gap": float(EXEC_AIM_GAP.get("rifle" if rifle else "pistol", 0.2)) / sc, "mode": "rifle" if sp != null else "pistol",
				"twist_max": EXEC_FOREARM_TWIST_MAX,
				"neutral": (sk.get_bone_rest(rb[2]).basis.orthonormalized().get_rotation_quaternion() * Quaternion(Vector3(1, 0, 0), deg_to_rad(float(EXEC_GRIP_NEUTRAL_DEG.get("rifle" if rifle else "pistol", 0.0))))).normalized()}
			if sp != null:
				o["pocket"] = inv * (_exec_bone_world(player, "upperarm.r") + fr[0] * 0.07 + l * 0.07 + Vector3.DOWN * 0.04)
				o["stock"] = sp
			if EXEC_IK_FAST_SWIVEL and _swivel_last != null:
				o["swivel_hint_deg"] = _swivel_last   # used by hood_exec_ik.gd solve_weapon_arm only once its warm-start patch is in
			var r: Dictionary = _ik.call("solve_weapon_arm", sk, rb, mx, tm, o)
			_swivel_last = float(r["swivel_deg"])
			_blend_rot(sk, rb, saved, wR)
			if _ik_due: dbg += "R w=%.2f gap=%.2f elbow_bend=%.0f wrist_dev=%.0f forearm_twist=%.0f swivel=%.0f elbow_below_shoulder=%.2f clamp=%s wrist_err=%.3f barrel_res=%.2fdeg " % [wR, float(r["gap_used"]) * sc, float(r["bend_deg"]), float(r["wrist_deg"]), float(r["twist_deg"]), float(r["swivel_deg"]), float(r["elbow_drop"]) * sc, str(r["clamped"]), float(r["err"]) * sc, float(r["barrel_res_deg"])]
	# 2) left hand: rifle foregrip after the shove, else the grab hold (hinge IK, the clip's own wrist pose is kept)
	if wF > 0.001 and mh != null:
		var saved2 := _save_rot(sk, lb)
		var mx2: Transform3D = mh
		var hx: Transform3D = sk.get_bone_global_pose(ids["hand.r"])
		# foregrip: the point on the barrel (between 0.15 m ahead of the trigger hand and 0.12 m behind the muzzle) nearest the left
		# shoulder, 5 cm below the barrel line
		var m0: Vector3 = hx * mx2.origin
		var bz: Vector3 = (hx.basis * mx2.basis.z).normalized()
		var hpt: Vector3 = m0 + bz * bz.dot(hx.origin - m0)
		var lsh: Vector3 = sk.get_bone_global_pose(ids["upperarm.l"]).origin
		var alen: float = (m0 - hpt).dot(bz)
		var u: float = clampf((lsh - hpt).dot(bz), 0.15 / sc, maxf(alen - 0.12 / sc, 0.15 / sc))
		var r2: Dictionary
		if absf(EXEC_LEFT_PALM_SIGN) > 0.01:
			# palm up under the barrel, fingers across it, thumb along the left side (hood_exec_ik.gd solve_support_grip; up = world up, not the
			# Muzzle +Y, so a mis-calibrated weapon frame cannot turn the palm sideways)
			r2 = _ik.call("solve_support_grip", sk, lb, hpt + bz * u, bz, (binv * Vector3.UP).normalized(), {"palm_sign": EXEC_LEFT_PALM_SIGN,
				"pole": (binv * (Vector3.DOWN + l * 0.5)).normalized(), "up": (binv * Vector3.UP).normalized(), "radius": 0.025 / maxf(sc, 0.01),
				"twist_max": EXEC_FOREARM_TWIST_MAX})
		else:
			var fg: Vector3 = hpt + bz * u + (binv * Vector3.DOWN).normalized() * (0.05 / maxf(sc, 0.01))
			r2 = _ik.call("two_bone_hinge", sk, lb[0], lb[1], lb[2], fg, binv * (Vector3.DOWN + l * 0.5))
		_blend_rot(sk, lb, saved2, wF)
		if _ik_due: dbg += "F w=%.2f bend=%.0f err=%.3f %s" % [wF, float(r2["bend_deg"]), float(r2["err"]) * sc, ("palm_up=%.2f fingers_across=%.2f wrist_dev=%.0f forearm_twist=%.0f clamp=%s " % [float(r2["palm_up"]), float(r2["fingers_across"]), float(r2["wrist_deg"]), float(r2["twist_deg"]), str(r2["clamped"])]) if r2.has("palm_up") else ""]
	elif wL > 0.001:
		var ht = _grab_hand_target(player, t)
		if ht != null:
			var saved3 := _save_rot(sk, lb)
			var r3: Dictionary = _ik.call("two_bone_hinge", sk, lb[0], lb[1], lb[2], inv * (ht as Vector3), binv * (Vector3.DOWN + l * 0.6))
			_blend_rot(sk, lb, saved3, wL)
			if _ik_due: dbg += "L w=%.2f bend=%.0f clamp=%s err=%.3f " % [wL, float(r3["bend_deg"]), str(r3["clamped"]), float(r3["err"]) * sc]
	# 3) pin: one foot planted on the victim's chest (hinge IK, knee forward, sole kept level)
	if _pin != null and _pin.has("table"):
		_pin_leg_correct(sk, t, gx, inv, binv, sc, fr)
	elif _pin != null and _pin.has("foot"):
		var wP := _pin_weight(t)
		var chest = _victim_chest()
		if EXEC_PIN_LEG_CLEAN and EXEC_LEG_SOLVE and chest != null:
			var pd := _pin_proc_legs_clean(sk, t, wP, chest as Vector3, gx, inv, binv, sc, fr, player)
			if _ik_due and pd != "": dbg += pd
		elif wP > 0.001 and chest != null:
			var side: String = _pin["foot"]
			var fb := [sk.find_bone("upperleg" + side), sk.find_bone("lowerleg" + side), sk.find_bone("foot" + side)]
			if int(fb[0]) >= 0 and int(fb[1]) >= 0 and int(fb[2]) >= 0:
				var saved4 := _save_rot(sk, fb)
				var fq4: Quaternion = _ik.call("bone_q", sk, fb[2])   # the clip's foot rotation is kept
				var tw4 := _leg_twist(sk, side) if _ik_due else ""
				var ft: Vector3 = inv * ((chest as Vector3) + Vector3.UP * 0.16)
				var r4: Dictionary
				if EXEC_LEG_SOLVE:
					# knee bent the right way about the thigh hinge and toward the pole; the clip foot rotation with its twist about the shin limited
					r4 = _ik.call("solve_leg", sk, fb[0], fb[1], fb[2], ft, binv * (fr[0] + Vector3.UP * 0.3), {"foot_q": fq4, "min_bend": 4.0, "max_bend": 140.0, "foot_twist_max": EXEC_FOOT_TWIST_MAX, "min_twist": true})
				else:
					r4 = _ik.call("two_bone_hinge", sk, fb[0], fb[1], fb[2], ft, binv * (fr[0] + Vector3.UP * 0.3), 4.0, 140.0)
					var fpar: int = sk.get_bone_parent(fb[2])
					sk.set_bone_pose_rotation(fb[2], (_ik.call("bone_q", sk, fpar).inverse() * fq4).normalized())
				_blend_rot(sk, fb, saved4, wP)
				if _ik_due:
					_log("legtw pin_proc t=%.2f w=%.2f foot%s twist before %s -> after %s" % [t, wP, side, tw4, _leg_twist(sk, side)])
				# the other foot stays planted on the floor where the clip has it (horizontally)
				var os: String = ".r" if side == ".l" else ".l"
				var ob := [sk.find_bone("upperleg" + os), sk.find_bone("lowerleg" + os), sk.find_bone("foot" + os)]
				if int(ob[0]) >= 0 and int(ob[1]) >= 0 and int(ob[2]) >= 0:
					var saved5 := _save_rot(sk, ob)
					var fq5: Quaternion = _ik.call("bone_q", sk, ob[2])
					var fw: Vector3 = gx * sk.get_bone_global_pose(ob[2]).origin
					fw.y = (player as Node3D).global_position.y + sk.get_bone_global_rest(ob[2]).origin.y * sc
					if EXEC_LEG_SOLVE:
						_ik.call("solve_leg", sk, ob[0], ob[1], ob[2], inv * fw, binv * (fr[0] + Vector3.UP * 0.3), {"foot_q": fq5, "min_bend": 4.0, "max_bend": 140.0, "foot_twist_max": EXEC_FOOT_TWIST_MAX, "min_twist": true})
					else:
						_ik.call("two_bone_hinge", sk, ob[0], ob[1], ob[2], inv * fw, binv * (fr[0] + Vector3.UP * 0.3), 4.0, 140.0)
						var opar: int = sk.get_bone_parent(ob[2])
						sk.set_bone_pose_rotation(ob[2], (_ik.call("bone_q", sk, opar).inverse() * fq5).normalized())
					_blend_rot(sk, ob, saved5, wP)
				if _ik_due: dbg += "P foot%s w=%.2f bend=%.0f err=%.3f " % [side, wP, float(r4["bend_deg"]), float(r4["err"]) * sc]
	_record_post(sk, gx)
	if dbg != "" and int(t * 5.0) != _ik_log:
		_ik_log = int(t * 5.0)
		_log("ik t=%.2f %s" % [t, dbg])


# EXEC_PIN_LEG_CLEAN: both procedural-pin legs solved every frame of the pin track at full weight (hood_exec_ik.gd solve_leg, minimum
# canonical thigh twist against the pelvis, foot twist <= EXEC_FOOT_TWIST_MAX). Targets: raised leg = the clip ankle blended to
# chest + 0.16 m by the pin weight; support leg = the clip ankle with its height blended to the floor by the pin weight. Only the
# TARGETS are blended, never the rotations, so the clip leg twist is not shown during the ramps.
func _pin_proc_legs_clean(sk: Skeleton3D, t: float, wP: float, chest: Vector3, gx: Transform3D, inv: Transform3D, binv: Basis, sc: float, fr: Array, player) -> String:
	var side: String = _pin["foot"]
	var os: String = ".r" if side == ".l" else ".l"
	var pole: Vector3 = binv * (fr[0] + Vector3.UP * 0.3)
	var out := ""
	for sd in [side, os]:
		var ib := [sk.find_bone("upperleg" + sd), sk.find_bone("lowerleg" + sd), sk.find_bone("foot" + sd)]
		if int(ib[0]) < 0 or int(ib[1]) < 0 or int(ib[2]) < 0:
			continue
		var tw0 := _leg_twist(sk, sd) if _ik_due else ""
		var qf: Quaternion = _ik.call("bone_q", sk, ib[2])
		var a: Vector3 = sk.get_bone_global_pose(ib[2]).origin
		var tgt: Vector3
		if sd == side:
			tgt = a.lerp(inv * (chest + Vector3.UP * 0.16), wP)
		else:
			var fw: Vector3 = gx * a
			fw.y = lerpf(fw.y, (player as Node3D).global_position.y + sk.get_bone_global_rest(ib[2]).origin.y * sc, wP)
			tgt = inv * fw
		var r: Dictionary = _ik.call("solve_leg", sk, ib[0], ib[1], ib[2], tgt, pole, {"foot_q": qf, "min_bend": 4.0, "max_bend": 140.0, "foot_twist_max": EXEC_FOOT_TWIST_MAX, "min_twist": true})
		if _ik_due:
			_log("legtw pin_proc_clean t=%.2f w=%.2f foot%s twist before %s -> after %s knee_fwd %.2f swivel %.0f solves %d" % [t, wP, sd, tw0, _leg_twist(sk, sd), float(r["knee_fwd"]), float(r["swivel_deg"]), int(r["evals"])])
			out += "P%s foot%s w=%.2f bend=%.0f err=%.3f " % ["clean" if sd == side else "support", sd, wP, float(r["bend_deg"]), float(r["err"]) * sc]
	return out


# Skeleton3D restores the pre-modifier pose after rendering, so code outside the modifier (physics) would read the game's own
# animation pose, not the clip + IK. Record the final transforms here for the carry, the pin and the probes.
func _record_post(sk: Skeleton3D, gx: Transform3D) -> void:
	for bn in ["hand.l", "hand.r", "foot.l", "foot.r"]:
		var bi := sk.find_bone(bn)
		if bi >= 0:
			_post_xf[bn] = gx * sk.get_bone_global_pose(bi)
	for bn in ["body", "lowerleg.l", "lowerleg.r", "foot.r", "foot.l"]:
		var bj := sk.find_bone(bn)
		if bj >= 0:
			_post_m[bn] = sk.get_bone_global_pose(bj).origin   # skeleton (model) space, for the pin probe P1


func _exec_bone_world(player, bone: String) -> Vector3:
	var esk: Skeleton3D = player.get("character").get("skeleton")
	return esk.global_transform * esk.get_bone_global_pose(esk.find_bone(bone)).origin


func _collar_hold_y() -> float:
	# collar height above the executor's feet so the victim's toes clear the floor by EXEC_HOLD_TOE_CLEAR
	if _hold != null:
		return (_hold["collar_m"] as Vector3).y * float(_hold["sc"]) + EXEC_HOLD_TOE_CLEAR
	return 1.45


func _hold_point(player, f: Vector3, _l: Vector3) -> Vector3:
	# where the left wrist holds the victim's collar: EXEC_HOLD_REACH in front of the executor's left shoulder, at collar height - 0.05
	var h: Vector3 = _exec_bone_world(player, "upperarm.l") + f * EXEC_HOLD_REACH
	h.y = (player as Node3D).global_position.y + _collar_hold_y() - 0.05
	return h


func _grab_hand_target(player, t: float):
	var fr := _exec_frame(player)
	var hold := _hold_point(player, fr[0], fr[1])
	if _hold != null:
		var r0: Vector3 = _hold["reach0"]
		return r0.lerp(hold, _ramp(t, float(_hold["t0"]), float(_hold["t0"]) + EXEC_GRAB_LIFT_SEC))
	var c = _victim_collar()
	return (c as Vector3) + Vector3.UP * 0.05 if c != null else null


var _muzzle_cache = null   # [weapon visual (first hand_anchor child), Muzzle node]


func _muzzle_node(cv):
	var ha = cv.get("hand_anchor") if cv != null else null
	if ha == null or not is_instance_valid(ha):
		return null
	var vis = (ha as Node).get_child(0) if (ha as Node).get_child_count() > 0 else null
	if _muzzle_cache != null and vis != null and _muzzle_cache[0] == vis and is_instance_valid(_muzzle_cache[1]) and is_instance_valid(vis):
		return _muzzle_cache[1]
	for c in (ha as Node).get_children():
		var m = (c as Node).find_child("Muzzle", true, false)
		if m != null and m is Node3D:
			_muzzle_cache = [vis, m]
			return m
	return null


func _muzzle_in_hand(cv):
	# Muzzle node transform in the hand.r bone frame (HandSocket is a BoneAttachment3D on hand.r), from local transforms: no frame lag.
	# The weapon scenes put the Muzzle at +Z of the weapon root with an identity basis, so the barrel direction is the Muzzle's +Z.
	var m = _muzzle_node(cv)
	if m == null:
		return null
	var x := Transform3D.IDENTITY
	var n: Node = m
	while n != null and not (n is BoneAttachment3D):
		x = (n as Node3D).transform * x
		n = n.get_parent()
	return x if n != null else null


var _stock_cache = null   # [weapon visual, butt point in the Muzzle frame]


func _rifle_stock(cv):
	# rearmost point of the held weapon's meshes along the barrel, in the Muzzle frame (Muzzle +Z = barrel), cached per weapon visual
	var m = _muzzle_node(cv)
	if m == null:
		return null
	var ha = cv.get("hand_anchor")
	var vis = (ha as Node).get_child(0) if ha != null and (ha as Node).get_child_count() > 0 else null
	if vis == null:
		return null
	if _stock_cache != null and _stock_cache[0] == vis:
		return _stock_cache[1]
	var mi_inv: Transform3D = (m as Node3D).global_transform.affine_inverse()
	var zmin := 0.0
	var found := false
	for mi in (vis as Node).find_children("*", "MeshInstance3D", true, false):
		var bb: AABB = mi_inv * (mi as MeshInstance3D).global_transform * (mi as MeshInstance3D).get_aabb()
		zmin = minf(zmin, bb.position.z) if found else bb.position.z
		found = true
	if not found:
		return null
	var sp := Vector3(0.0, -0.05, zmin)
	_stock_cache = [vis, sp]
	_log("rifle butt in the Muzzle frame: %s (weapon length %.2f m)" % [str(sp), -zmin])
	return sp


func _real_muzzle(cv):
	var m = _muzzle_node(cv)
	return (m as Node3D).global_position if m != null else null


var _victim_ref: WeakRef = null   # executing victim, set at execution start, cleared in _end_cinematic


func _victim():
	if _victim_ref != null:
		var vr = _victim_ref.get_ref()
		if vr != null and is_instance_valid(vr):
			return vr
	for gid in _npcs:
		if _npcs[gid]["exec"] and is_instance_valid(_npcs[gid]["npc"]):
			return _npcs[gid]["npc"]
	return null


var _phys_cache := {}   # victim instance id -> {bone name -> PhysicalBone3D}


func _victim_phys(v, bone: String):
	if v == null or not is_instance_valid(v):
		return null
	var vid: int = v.get_instance_id()
	var d: Dictionary = _phys_cache.get(vid, {})
	var hit = d.get(bone)
	if hit != null and is_instance_valid(hit):
		return hit
	var cv = v.get("character")
	var sim = cv.get("_simulator") if cv != null else null
	if sim != null and is_instance_valid(sim):
		for c in sim.get_children():
			if c is PhysicalBone3D:
				d[String(c.bone_name)] = c
		_phys_cache[vid] = d
		hit = d.get(bone)
		if hit != null and is_instance_valid(hit):
			return hit
	return null


func _victim_head_pos():
	var v = _victim()
	var hb = _victim_phys(v, "head")
	if hb != null:
		return (hb as Node3D).global_position
	if v != null and v.get("character") != null:
		return (v.get("character").call("head_global_transform") as Transform3D).origin
	return null


func _victim_skull():
	# skull centre: head BONE origin (= neck base; PhysicalBone3D transform * body_offset^-1) + EXEC_SKULL_UP along the bone axis
	var v = _victim()
	var hb = _victim_phys(v, "head")
	if hb == null:
		var hp = _victim_head_pos()
		return (hp as Vector3) + Vector3.UP * EXEC_SKULL_UP if hp != null else null
	var bx: Transform3D = (hb as PhysicalBone3D).global_transform * (hb as PhysicalBone3D).body_offset.affine_inverse()
	return bx.origin + bx.basis.y.normalized() * EXEC_SKULL_UP


var _skull_last = null      # last valid skull centre (world); held after the shot so the arms do not drop when the head comes off
var _skull_locked = null


func _aim_skull(t: float):
	if _skull_locked != null and t >= _exec_contact_s:
		return _skull_locked
	var sk2 = _victim_skull()
	if sk2 != null:
		_skull_last = sk2
	return _skull_last


func _victim_collar():
	var v = _victim()
	var a = _victim_phys(v, "upperarm.l")
	var b = _victim_phys(v, "upperarm.r")
	if a == null or b == null:
		return null
	return ((a as Node3D).global_position + (b as Node3D).global_position) * 0.5


func _aim_yaw_tick(dt: float) -> void:
	# before the grab only: turn to face the downed victim's chest (afterwards the victim is placed in front of the executor)
	var p = _exec_player
	if p == null or not is_instance_valid(p) or not p.has_method("set_look_angles"):
		return
	var c = _victim_skull() if _is_pin_track() else _victim_collar()   # pin: face the head; grab: face the chest
	if c == null:
		c = _victim_head_pos()
	if c == null:
		return
	if _look_saved == null:
		_look_saved = [(p as Node3D).rotation.y, float(p.get("_pitch"))]
	var d: Vector3 = (c as Vector3) - (p as Node3D).global_position
	d.y = 0.0
	if d.length() < 0.05:
		return
	var want := atan2(-d.x, -d.z)
	var nw := lerp_angle((p as Node3D).rotation.y, want, clampf(EXEC_AIM_YAW_RATE * dt, 0.0, 1.0))
	p.call("set_look_angles", nw, 0.0)


func _show_weapon(player) -> void:
	if not EXEC_SHOW_WEAPON or player == null or not is_instance_valid(player):
		return
	var cv = player.get("character")
	if cv == null or not cv.has_method("set_held_item") or not player.has_method("_hand_item_id"):
		return
	var id = player.call("_hand_item_id")
	if player.has_method("_visual_held_id"):
		id = player.call("_visual_held_id", id)
	if id != null and cv.get("_held_id") != id:
		cv.call("set_held_item", id)


func _end_cinematic() -> void:
	if _look_saved != null and _exec_player != null and is_instance_valid(_exec_player) and _exec_player.has_method("set_look_angles"):
		_exec_player.call("set_look_angles", float(_look_saved[0]), float(_look_saved[1]))
	_look_saved = null
	if _exec_player != null and is_instance_valid(_exec_player) and _exec_player.has_method("_sync_local_body_item"):
		_exec_player.call("_sync_local_body_item")   # back to the normal view's held-item state
	end_grab()
	_pin_release()
	_strike_unmount()
	_strike = null
	end_god()
	if _exec_sk != null and is_instance_valid(_exec_sk):
		(_exec_sk as Node3D).position.y = _exec_sk_y0
	_exec_sk = null
	if _exec_cinematic:
		var ui = get_node_or_null("/root/UIManager")
		if ui != null and ui.has_method("set_cinematic"):
			ui.call("set_cinematic", false)
		_exec_cinematic = false
	if _exec_cam != null and is_instance_valid(_exec_cam):
		_exec_cam.clear_current(false)
		_exec_cam.queue_free()
		var p = _exec_player
		if p != null and is_instance_valid(p):
			var cam = p.get("camera")
			var bad: bool = (p.has_method("is_dead") and bool(p.call("is_dead"))) or (p.has_method("is_in_vehicle") and bool(p.call("is_in_vehicle")))
			if not bad and _prev_cam != null and is_instance_valid(_prev_cam) and _prev_cam.is_inside_tree():
				_prev_cam.make_current()
			elif not bad and cam != null:
				(cam as Camera3D).make_current()
			var bv = p.get("body_visual")
			if bv != null:
				bv.visible = _exec_body_was
			var hand = p.get("hand")
			if hand != null:
				hand.visible = _exec_hand_was
	_exec_cam = null
	_victim_ref = null
	_prev_cam = null
	_exec_active = false
	_exec_player = null
	_exec_deadline_ms = 0
	_exec_root_track = null


func _input(event: InputEvent) -> void:
	if not _exec_active:
		return
	for a in ["toggle_inventory", "toggle_phone", "toggle_map", "ping"]:
		if InputMap.has_action(a) and event.is_action(a):
			get_viewport().set_input_as_handled()
			return


func _physics_process(_dt: float) -> void:
	if not _exec_active:
		end_grab()
		return
	var t0 := Time.get_ticks_usec()
	_exec_phys(_dt)
	_pf("phys_tick", t0)


func _exec_phys(_dt: float) -> void:
	if not _exec_active:
		end_grab()
		return
	_show_weapon(_exec_player)
	var te := float(Time.get_ticks_msec() - _exec_t0_ms) / 1000.0
	_exec_phys_t += _dt
	var te_prev := _tick_te
	_tick_te = te
	if EXEC_SHOT_CLIP_CLOCK and not _shot_fired and te >= _exec_contact_s and not (EXEC_STRIKE_KILL_ON_POSE and _is_strike_track() and te < _exec_contact_s + 0.25):
		_contact_once(_exec_player, _exec_vid, _exec_id, "clip clock (previous physics tick te=%.3f, gap %.0f ms, longest frame in the last 0.5 s %.0f ms)" % [te_prev, (te - te_prev) * 1000.0, _dt_max_recent])
		if not _exec_active:
			return
	if EXEC_AIM_YAW and _is_shot_track(_exec_track_name) and _hold == null and not _grab_done and _exec_track_name != "RIFLE_PIN":
		_aim_yaw_tick(_dt)
	if _exec_track_name == "RIFLE_PIN":
		_pin_table_tick(_dt, te)
	elif _is_strike_track():
		_strike_tick(_dt, te)
	elif _is_pin_track():
		_pin_tick(_dt, te)
	if EXEC_GRAB and _is_grab_track(_exec_track_name):
		if _hold == null and not _grab_done and te >= _grab_start_s():
			_grab_done = true
			begin_grab(_victim(), te)
		if _hold != null:
			_tick_grab(_dt, te)
			_log_aim(te)
	var p = _exec_player
	var abort := p == null or not is_instance_valid(p)
	if not abort:
		for m in ["is_dead", "is_downed", "is_ragdolling", "is_in_vehicle", "is_sitting"]:
			if p.has_method(m) and bool(p.call(m)):
				abort = true
				_log("abort cause: player.%s() is true" % m)
		if _exec_cam != null and is_instance_valid(_exec_cam):
			var trg = _victim()
			if trg != null:
				var tc := Time.get_ticks_usec()
				_place_cam(p, trg)
				_pf("place_cam", tc)
			if not _exec_cam.current:
				_exec_cam.make_current()
	if not abort and _exec_deadline_ms > 0 and Time.get_ticks_msec() > _exec_deadline_ms:
		abort = true
		_log("watchdog: execution exceeded its deadline, ending it")
	if not abort and _exec_sk != null and is_instance_valid(_exec_sk):
		var prof = EXEC_DROP.get(_exec_track_name)
		if prof is Array:
			var tq := float(Time.get_ticks_msec() - _exec_t0_ms) / 1000.0
			var dd := minf(float(prof[0]), 0.5)
			(_exec_sk as Node3D).position.y = _exec_sk_y0 - dd * _prof_k(prof, tq)
	if not abort and _exec_root_track != null:
		var tt := float(Time.get_ticks_msec() - _exec_t0_ms) / 1000.0
		var off: Vector3 = _exec_lib.call("root_offset", _exec_root_track, tt)
		var cur: Vector3 = (p as Node3D).global_position
		var want_pos: Vector3 = _exec_base + _exec_left * off.x + _exec_f * off.z
		var nd = EXEC_ROOT_NUDGE.get(EXEC_TRACK if not EXEC_TRACK_BY_WEAPON else _exec_track_name, Vector3.ZERO)
		if nd is Vector3 and nd != Vector3.ZERO:
			var k := clampf(tt / maxf(EXEC_NUDGE_RAMP, 0.01), 0.0, 1.0)
			k = k * k * (3.0 - 2.0 * k)
			want_pos += (_exec_left * nd.x + _exec_f * nd.z) * k
		want_pos.y = cur.y
		if EXEC_ROOT_SMOOTH and tt > 0.05:
			(p as Node3D).global_position = want_pos     # the player's view smoothing blends the 60 Hz steps; the first tick still teleports
			if p.get("net_position") != null:
				p.set("net_position", want_pos)
			p.set("velocity", Vector3.ZERO)
		elif p.has_method("teleport"):
			p.call("teleport", want_pos)
		else:
			(p as Node3D).global_position = want_pos
		if _exec_root_log < 3 and tt >= float(_exec_root_log) * 0.54:
			_exec_root_log += 1
			_log("root motion t=%.2f off=%s want=%s now=%s" % [tt, str(off), str(want_pos), str((p as Node3D).global_position)])
	if abort:
		_log("execution aborted (player state changed), control restored")
		_exec_id += 1
		if is_instance_valid(_exec_mod):
			(_exec_mod as Node).queue_free()
		_exec_mod = null
		_end_cinematic()
		for id in _npcs:
			_npcs[id]["exec"] = false


func _exit_tree() -> void:
	end_grab()
	_end_cinematic()
	for id in _npcs:
		var a = _npcs[id].get("area")
		if a != null and is_instance_valid(a):
			(a as Node).queue_free()
	if is_instance_valid(_exec_mod):
		(_exec_mod as Node).queue_free()


var _grab_tilt := 0.0
var _exec_contact_s := 1.0
var _shot_fired := false     # EXEC_SHOT_CLIP_CLOCK: the shot of this execution has been dispatched
var _shot_te := -1.0         # clip time (te) at which it was dispatched
var _exec_vid := -1          # victim id of the running execution (for the clip-clock dispatch)
var _tick_te := 0.0          # te of the previous physics tick (dispatch log: gap before the shot tick)
var _dt_max_recent := 0.0    # longest process frame in the last 0.5 s (ms), decayed in _process
var _exec_phys_t := 0.0      # physics (game) time since the start, logged at the shot against the clip clock


# clip time from which the post-shot fades (aim, grab hand, foregrip, pin foot) are measured: the contact, or with EXEC_SHOT_CLIP_CLOCK
# the time the shot really fired (held at "now" until it has fired, so nothing fades or lets go before the shot)
func _shot_c(t: float) -> float:
	if not EXEC_SHOT_CLIP_CLOCK:
		return _exec_contact_s
	return _shot_te if _shot_fired else maxf(_exec_contact_s, t)


func _contact_once(player, id: int, xid: int, why: String) -> void:
	if xid != _exec_id or _shot_fired:
		return
	_shot_fired = true
	_shot_te = float(Time.get_ticks_msec() - _exec_t0_ms) / 1000.0
	_log("shot dispatch: %s at te=%.3f (contact %.3f)" % [why, _shot_te, _exec_contact_s])
	_contact(player, id, xid)
var _look_saved = null
var _grab_done := false
var _hold = null          # carry state (see begin_grab)
var _hold_log_k := -1
var _shot_dir := Vector3.ZERO


# ---------------------------------------------------------------- STRIKE tracks (rifle butt, knife stab, bat smash; hood_exec_anims_strike.gd)
# The victim stays a ragdoll on the floor, held down by velocity. The table plays the body and arms; in the contact window the arm IK
# moves the weapon tip (rifle butt / knife point / bat head, measured on the held weapon's own meshes) onto the LIVE target (skull or
# chest), keeping the table's hand orientation; for two-handed weapons the left hand keeps its grip relative to the right hand.
# Contact frame: lethal hit from the weapon tip (hit_from = tip point), head sever (rifle butt, bat) on the same frame.
const ANIMS_STRIKE := "user://mods/hood_exec_anims_strike.gd"
const STRIKE_TRACKS := {"STRIKE_BUTT": "RIFLE_BUTT", "STRIKE_KNIFE": "KNIFE_STAB", "STRIKE_BAT": "BAT_SMASH"}
var _strike_lib = null
var _strike = null            # {"trk", "ex", "spec", "tip_w", "target_w", "logged"}
var _strike_pending = null
var _tip_cache = null         # [weapon visual, tip point in the hand frame]


func _is_strike_track(tn: String = "") -> bool:
	return STRIKE_TRACKS.has(tn if tn != "" else _exec_track_name)


func _strike_track_dict(tn: String):
	if _strike_lib == null or not STRIKE_TRACKS.has(tn):
		return null
	var d = (_strike_lib as Script).get_script_constant_map().get(STRIKE_TRACKS[tn])
	return d if d is Dictionary else null


func _strike_spec(trk: Dictionary) -> Dictionary:
	# per-track contract (defaults when the table does not say): target "head"/"chest", hands "both"/"right", IK window before contact
	var ex: Dictionary = trk.get("executor", trk)
	var sp: Dictionary = ex.get("strike", trk.get("strike", {}))
	return sp


func _strike_target_world(spec: Dictionary):
	return _victim_chest() if String(spec.get("target", "head")) == "chest" else _victim_skull()


func _held_tip_in_hand(cv, rifle_butt: bool):
	# weapon tip in the hand bone frame: rifle = butt (rearmost mesh point behind the Muzzle), knife/bat = centre of the mesh face farthest
	# from the hand. Cached per weapon visual.
	if rifle_butt:
		var mh = _muzzle_in_hand(cv)
		var sp = _rifle_stock(cv)
		return (mh as Transform3D) * (sp as Vector3) if (mh != null and sp != null) else null
	var ha = cv.get("hand_anchor") if cv != null else null
	if ha == null or (ha as Node).get_child_count() == 0:
		return null
	var vis: Node = (ha as Node).get_child(0)
	if _tip_cache != null and _tip_cache[0] == vis:
		return _tip_cache[1]
	var pts: Array = []
	for mi in vis.find_children("*", "MeshInstance3D", true, false):
		var x := Transform3D.IDENTITY
		var n: Node = mi
		while n != null and not (n is BoneAttachment3D):
			x = (n as Node3D).transform * x
			n = n.get_parent()
		if n == null:
			continue
		var bb: AABB = (mi as MeshInstance3D).get_aabb()
		for k in 8:
			pts.append(x * bb.get_endpoint(k))
	if pts.is_empty():
		return null
	var far := 0.0
	for p in pts:
		far = maxf(far, (p as Vector3).length())
	var acc := Vector3.ZERO
	var cnt := 0
	for p in pts:
		if (p as Vector3).length() >= far * 0.9:
			acc += p
			cnt += 1
	var tip: Vector3 = acc / float(maxi(cnt, 1))
	_tip_cache = [vis, tip]
	_log("weapon tip in the hand frame %s (%.2f m from the hand)" % [str(tip), tip.length()])
	return tip


func _snap_strike(player, victim, trk: Dictionary) -> void:
	# placement from the LIVE skull centre and the victim's hips -> head direction (table: start_from_head)
	var ex: Dictionary = trk.get("executor", trk)
	var spec: Dictionary = ex.get("strike", {})
	var skull = _victim_skull()
	var vf := _victim_frame(victim)
	var fwd: Vector3 = vf["fwd"]
	var c := _pin_chest(victim)
	if c.has("fwd"):
		fwd = c["fwd"]
	if skull == null or not _lib_has(_strike_lib, "start_from_head"):
		if ex.has("start"):
			_snap_executor(player, victim, ex["start"])
		_strike_pending = {"trk": trk, "spec": spec, "logged": {}, "tip_w": null, "target_w": null}
		_log("strike: no skull or no start_from_head, placed from the table start offset")
		return
	var floor_y: float = (skull as Vector3).y - float(spec.get("head_height", 0.12))
	var w: World3D = (victim as Node3D).get_world_3d()
	var r0: Dictionary = _strike_lib.call("start_from_head", trk, skull, fwd, floor_y)
	if w != null:
		var q := PhysicsRayQueryParameters3D.create((r0["pos"] as Vector3) + Vector3.UP * 1.0, (r0["pos"] as Vector3) + Vector3.DOWN * 2.0, 1)
		var g := w.direct_space_state.intersect_ray(q)
		if not g.is_empty():
			floor_y = (g["position"] as Vector3).y
	var r: Dictionary = _strike_lib.call("start_from_head", trk, skull, fwd, floor_y)
	var pos: Vector3 = r["pos"]
	var f: Vector3 = r["fwd"]
	pos.y += 0.05
	_exec_base = pos
	_exec_f = f
	_exec_left = Vector3.UP.cross(f)
	if player.has_method("teleport"):
		player.call("teleport", pos)
	if player.has_method("set_look_angles"):
		player.call("set_look_angles", atan2(-f.x, -f.z), 0.0)
	if player.has_method("reset_physics_interpolation"):
		player.call("reset_physics_interpolation")
	_strike_remount(player, trk, true)
	_strike_pending = {"trk": trk, "spec": spec, "logged": {}, "tip_w": null, "target_w": null,
		"strike_pos": r["strike_pos"], "fwd": f, "floor_y": floor_y}
	_log("strike(table): skull %s, start %s facing %s, floor %.2f" % [str(skull), str(pos), str(f), floor_y])


var _mount = null   # [held visual node, original transform] while visual_in_grip is applied


func _strike_remount(player, trk: Dictionary, log_it: bool) -> void:
	# set the held visual to the table's visual_in_grip (remount weapons only); re-applied each call in case the game's held-item code rewrites it
	if not EXEC_STRIKE_REMOUNT:
		return
	var geom: Dictionary = (trk.get("executor", trk) as Dictionary).get("weapon_geom", {})
	if not bool(geom.get("remount", false)) or not (geom.get("visual_in_grip") is Transform3D):
		return
	var cv = player.get("character") if player != null else null
	var ha = cv.get("hand_anchor") if cv != null else null
	if ha == null or not is_instance_valid(ha) or (ha as Node).get_child_count() == 0:
		return
	var vis = (ha as Node).get_child(0)
	if not (vis is Node3D):
		return
	var want: Transform3D = geom["visual_in_grip"]
	if _mount == null or _mount[0] != vis:
		_strike_unmount()
		_mount = [vis, (vis as Node3D).transform]
		_tip_cache = null
		_log("strike remount: visual %s transform %s -> visual_in_grip %s" % [str(vis.name), str(_mount[1]), str(want)])
	if not (vis as Node3D).transform.is_equal_approx(want):
		(vis as Node3D).transform = want


func _strike_unmount() -> void:
	if _mount != null:
		if is_instance_valid(_mount[0]):
			(_mount[0] as Node3D).transform = _mount[1]
			_log("strike remount: held visual restored")
		_mount = null
		_tip_cache = null


func _strike_ik(player, sk: Skeleton3D, t: float, gx: Transform3D, inv: Transform3D, sc: float) -> String:
	# the arms are not in the table's bone keys: they follow its weapon keys (weapon_world: wrist, hand rotation, support hand),
	# with the contact path shifted onto the LIVE skull near contact. The wrist is recomputed from the weapon tip measured on the
	# held weapon so the real tip lands on the contact point.
	if _strike == null or not _strike.has("strike_pos") or _strike_lib == null:
		return ""
	var trk: Dictionary = _strike["trk"]
	var skull = _aim_skull(t)
	var wpw := _strike_warp(trk.get("executor", trk))
	var tw: float = _warp_t(wpw, t) if not wpw.is_empty() else t
	if EXEC_STRIKE_FREEZE_T >= 0.0:
		tw = EXEC_STRIKE_FREEZE_T
	_strike_remount(player, trk, false)
	var ww: Dictionary = _strike_lib.call("weapon_world", trk, tw, _strike["strike_pos"], _strike["fwd"], float(_strike["floor_y"]), skull)
	var rb := [sk.find_bone("upperarm.r"), sk.find_bone("lowerarm.r"), sk.find_bone("hand.r")]
	var lb := [sk.find_bone("upperarm.l"), sk.find_bone("lowerarm.l"), sk.find_bone("hand.l")]
	var w: float = clampf(float(ww["w"]), 0.0, 1.0) if EXEC_STRIKE_IK else 0.0
	var ws: float = clampf(float(ww["ws"]), 0.0, 1.0) if EXEC_STRIKE_IK else 0.0
	var gq: Quaternion = gx.basis.orthonormalized().get_rotation_quaternion()
	var qh_m: Quaternion = (gq.inverse() * (ww["hand_q_world"] as Quaternion)).normalized()
	var ex: Dictionary = trk.get("executor", trk)
	var geom: Dictionary = ex.get("weapon_geom", {})
	var tip_tab: Vector3 = geom.get("contact_in_hand", Vector3.ZERO)
	var cv = player.get("character")
	var tip_live = _held_tip_in_hand(cv, _exec_track_name == "STRIKE_BUTT")
	var tip_h: Vector3 = tip_tab
	if tip_live is Vector3 and (tip_live as Vector3).distance_to(tip_tab) < EXEC_STRIKE_TIP_TOL:
		tip_h = tip_live
	if not _strike.has("tip_logged") or (tip_live is Vector3 and not _strike.has("tip_live_logged")):
		_strike["tip_logged"] = true
		if tip_live is Vector3:
			_strike["tip_live_logged"] = true
		_log("strike tip: live %s table %s -> using %s (t=%.2f)" % [str(tip_live), str(tip_tab), "live" if tip_h == tip_live else "table", t])
	var hsc: Vector3 = sk.get_bone_global_pose(rb[2]).basis.get_scale()
	var contact_m: Vector3 = inv * (ww["contact"] as Vector3)
	var wrist_m: Vector3 = contact_m - Basis(qh_m) * (tip_h * hsc)
	var dbg := ""
	if w > 0.001:
		var saved := _save_rot(sk, rb)
		var pole: Vector3 = sk.get_bone_global_pose(rb[1]).origin - sk.get_bone_global_pose(rb[0]).origin + (inv.basis * Vector3.DOWN).normalized() * 0.05
		if EXEC_STRIKE_BODY_POLE and sk.find_bone("body") >= 0:
			pole = sk.get_bone_global_pose(sk.find_bone("body")).basis.orthonormalized() * Vector3(-0.5, -1.0, -0.15)
		var r: Dictionary = _ik.call("two_bone_hinge", sk, rb[0], rb[1], rb[2], wrist_m, pole, 4.0, 150.0)
		var hres: Dictionary = _ik.call("hand_to", sk, rb[1], rb[2], qh_m, EXEC_FOREARM_TWIST_MAX)
		_blend_rot(sk, rb, saved, w)
		dbg += "S w=%.2f wrist_err=%.3f clamp=%s wrist_dev=%.0f " % [w, float(r["err"]) * sc, str(r["clamped"]), float(hres["wrist_deg"])]
	if ws > 0.001:
		var saved2 := _save_rot(sk, lb)
		var sup_m: Vector3 = inv * (ww["support"] as Vector3)
		var poll: Vector3 = sk.get_bone_global_pose(lb[1]).origin - sk.get_bone_global_pose(lb[0]).origin + (inv.basis * Vector3.DOWN).normalized() * 0.05
		if EXEC_STRIKE_BODY_POLE and sk.find_bone("body") >= 0:
			poll = sk.get_bone_global_pose(sk.find_bone("body")).basis.orthonormalized() * Vector3(0.5, -1.0, -0.15)
		var r2: Dictionary = _ik.call("two_bone_hinge", sk, lb[0], lb[1], lb[2], sup_m, poll, 4.0, 150.0)
		_blend_rot(sk, lb, saved2, ws)
		dbg += "L ws=%.2f err=%.3f clamp=%s " % [ws, float(r2["err"]) * sc, str(r2["clamped"])]
	var tip_w: Vector3 = gx * (sk.get_bone_global_pose(rb[2]) * tip_h)
	# tip speed over the frames the player actually sees (inside the modifier), around the contact
	if _strike.has("tip_prev") and t > float(_strike["t_prev"]) + 0.0005:
		var v_tip: float = tip_w.distance_to(_strike["tip_prev"]) / (t - float(_strike["t_prev"]))
		if t >= _exec_contact_s - 0.15 and t <= _exec_contact_s + 0.02:
			_strike["v_max"] = maxf(float(_strike.get("v_max", 0.0)), v_tip)
			_strike["v_n"] = int(_strike.get("v_n", 0)) + 1
	_strike["tip_prev"] = tip_w
	_strike["t_prev"] = t
	# kill on the posed contact frame (deferred out of the modifier), so the hit, the kill and the sever are what the player sees
	if EXEC_STRIKE_KILL_ON_POSE and not _shot_fired and t >= _exec_contact_s and not _strike.has("kill_sent"):
		_strike["kill_sent"] = true
		call_deferred("_contact_once", player, _exec_vid, _exec_id, "strike pose t=%.3f" % t)
	_strike["tip_w"] = tip_w
	_strike["target_w"] = skull
	_strike["contact_w"] = ww["contact"]
	return dbg


func _strike_tick(dt: float, te: float) -> void:
	if _strike == null:
		return
	var spec: Dictionary = _strike["spec"]
	var v = _victim()
	var from_t := float(spec.get("hold_down_from_t", 0.2))
	var to_t := float(spec.get("hold_down_to_t", spec.get("release_t", _exec_contact_s + 0.4)))
	if te < from_t or te > to_t or v == null or v.get("_ragdolling") != true:
		_pin_release()
		return
	var press := false
	if _exec_track_name == "STRIKE_KNIFE":   # knife: the left-hand press on the chest while the support arm is on it
		var stt = spec.get("support_t", [1.60, 1.70, 1.98, 2.10])
		press = te >= (float(stt[0]) + float(stt[1])) * 0.5 and te <= (float(stt[2]) + float(stt[3])) * 0.5
	var vmax := _hold_victim_down(v, dt, te >= from_t + 0.2, te >= _exec_contact_s, true, press)
	var lg: Dictionary = _strike["logged"]
	var k := int(te * 5.0)
	if not lg.has(k) and _strike["tip_w"] != null and _strike["target_w"] != null and te >= _exec_contact_s - 0.4:
		lg[k] = true
		_log("strike t=%.2f tip->skull %.3f m, tip->table contact %.3f m, max held bone speed %.2f m/s" % [te, (_strike["tip_w"] as Vector3).distance_to(_strike["target_w"]), (_strike["tip_w"] as Vector3).distance_to(_strike.get("contact_w", _strike["tip_w"])), vmax])


func _hold_victim_down(v, dt: float, planted: bool, shot: bool, free_head_after_shot: bool = true, press: bool = true) -> float:
	# light hold-down by velocity: no upward velocity, damped; the head is let go after the kill (sever, impulse)
	v.set("_ragdoll_left", maxf(float(v.get("_ragdoll_left")), 5.0))
	var vmax := 0.0
	for bn in PIN_HOLD:
		if bn == "head" and shot and free_head_after_shot:
			continue
		var b = _victim_phys(v, bn)
		if b == null:
			continue
		if not _pin_held:
			_pin_sleep[b] = (b as PhysicalBone3D).can_sleep
			(b as PhysicalBone3D).can_sleep = false
		var k: float = float(PIN_HOLD[bn]) if planted else 0.7
		var lv: Vector3 = (b as PhysicalBone3D).linear_velocity * k
		lv.y = minf(lv.y, 0.0)
		if planted and press and bn == "body":
			lv.y -= EXEC_PIN_PRESS * dt
		(b as PhysicalBone3D).linear_velocity = lv
		(b as PhysicalBone3D).angular_velocity *= k
		vmax = maxf(vmax, lv.length())
	_pin_held = true
	return vmax


# ---------------------------------------------------------------- RIFLE_PIN (authored foot-on-chest table, NOTES_FOOT_PIN.md)
const PIN_HOLD := {"body": 0.10, "upperarm.l": 0.5, "upperarm.r": 0.5, "upperleg.l": 0.5, "upperleg.r": 0.5, "head": 0.5}
const PIN_SOLE_REST := Vector3(-0.121, -0.0096, 0.017)   # right sole centre, rest skeleton space (mesh data, per the notes)
var _pin_pending = null
var _pin_plan_d := {}
var _pin_held := false
var _pin_sleep := {}


func _pin_chest(v) -> Dictionary:
	# live chest contact point of a supine (front) or prone (back) ragdoll; {} when it lies on its side or has no body bone
	var pb = _victim_phys(v, "body")
	if pb == null:
		return {}
	var bx: Transform3D = (pb as PhysicalBone3D).global_transform * (pb as PhysicalBone3D).body_offset.affine_inverse()
	var B: Basis = bx.basis.orthonormalized()
	var vsk = v.get("character").get("skeleton") if v.get("character") != null else null
	var sc: float = (vsk as Node3D).global_basis.get_scale().x if vsk != null else 1.0
	var fwd := Vector3(B.y.x, 0.0, B.y.z)
	if fwd.length() < 0.05:
		return {}
	fwd = fwd.normalized()
	var up: float = B.z.dot(Vector3.UP)
	var local := Vector3.ZERO
	if up > EXEC_PIN_SIDE_UP:
		local = Vector3(0.0, 0.30, 0.125)
	elif up < -EXEC_PIN_SIDE_UP:
		local = Vector3(0.0, 0.30, -0.15)
	else:
		return {"side": true, "n_up": up}
	var chest: Vector3 = bx.origin + B * (local * sc)
	var w: World3D = (v as Node3D).get_world_3d()
	var surf := false
	if w != null:
		var q := PhysicsRayQueryParameters3D.create(chest + Vector3.UP * 0.6, chest - Vector3.UP * 0.3, 0xFFFFFFFF)
		if _exec_player != null and is_instance_valid(_exec_player):
			q.exclude = [(_exec_player as CollisionObject3D).get_rid()]
		var hit := w.direct_space_state.intersect_ray(q)
		var sim = v.get("character").get("_simulator")
		if not hit.is_empty() and hit["collider"] is PhysicalBone3D and sim != null and (hit["collider"] as Node).get_parent() == sim:
			chest = hit["position"]
			surf = true
	if absf(up) <= 0.5 and not surf:
		return {"side": true, "n_up": up}       # rolled toward its side and the ray did not find the body: no foot target
	return {"chest": chest, "fwd": fwd, "n_up": up, "surface_hit": surf}


func _pin_plan(v) -> Dictionary:
	if _pin_lib == null:
		return {"why": "no table"}
	var c := _pin_chest(v)
	if c.is_empty() or c.has("side"):
		return {"why": "victim on its side (n.up %.2f)" % float(c.get("n_up", 0.0))}
	var trk: Dictionary = (_pin_lib as Script).get_script_constant_map()["RIFLE_PIN"]
	var w: World3D = (v as Node3D).get_world_3d()
	var ss := w.direct_space_state
	# ignored by the floor rays and the clearance test: the executor's own body and the victim's ragdoll bones
	var exl: Array[RID] = []
	if _exec_player != null and is_instance_valid(_exec_player) and _exec_player is CollisionObject3D:
		exl.append((_exec_player as CollisionObject3D).get_rid())
	var sim = v.get("character").get("_simulator") if v.get("character") != null else null
	if sim != null:
		for bb in (sim as Node).get_children():
			if bb is CollisionObject3D:
				exl.append((bb as CollisionObject3D).get_rid())
	# the floor under the victim (ray down through the chest point): the table's sole height is measured from it
	var q0 := PhysicsRayQueryParameters3D.create((c["chest"] as Vector3) + Vector3.UP * 0.2, (c["chest"] as Vector3) + Vector3.DOWN * 1.5, 1)
	q0.exclude = exl
	var g0 := ss.intersect_ray(q0)
	var vfloor: float = (g0["position"] as Vector3).y if not g0.is_empty() else (v as Node3D).global_position.y
	var cap := CapsuleShape3D.new()
	cap.radius = 0.22
	cap.height = 1.4
	var sp := PhysicsShapeQueryParameters3D.new()
	sp.shape = cap
	sp.collision_mask = 1
	sp.exclude = exl
	var why := "no candidate"
	for dy in EXEC_PIN_YAWS:
		var vf: Vector3 = (c["fwd"] as Vector3).rotated(Vector3.UP, deg_to_rad(float(dy)))
		var r: Dictionary = _pin_lib.call("pin_start_from_chest", trk, c["chest"], vf, vfloor)
		var ok := true
		for at in [r["pos"], r["end_pos"]]:
			var qf := PhysicsRayQueryParameters3D.create((at as Vector3) + Vector3.UP * 1.0, (at as Vector3) + Vector3.DOWN * 1.0, 1)
			qf.exclude = exl
			var gf := ss.intersect_ray(qf)
			if gf.is_empty():
				why = "no floor at %s (turn %.0f)" % [str(at), float(dy)]
				ok = false
				break
			var fy: float = (gf["position"] as Vector3).y
			if absf(fy - vfloor) > EXEC_PIN_FLOOR_TOL:
				why = "floor step %.2f m at %s (turn %.0f)" % [fy - vfloor, str(at), float(dy)]
				ok = false
				break
			# capsule from 0.35 to 1.75 m above the floor: low debris and kerbs do not block, walls, cars and furniture do
			sp.transform = Transform3D(Basis.IDENTITY, Vector3((at as Vector3).x, fy + 1.05, (at as Vector3).z))
			var blk := ss.intersect_shape(sp, 1)
			if not blk.is_empty():
				var bc = blk[0].get("collider")
				var bn := "?"
				if bc != null and is_instance_valid(bc):
					bn = "%s (%s)" % [str((bc as Node).name), (bc as Object).get_class()]
				why = "blocked at %s by %s (turn %.0f)" % [str(at), bn, float(dy)]
				ok = false
				break
		if ok:
			r["chest"] = c["chest"]
			r["surface_hit"] = c["surface_hit"]
			r["trk"] = trk
			r["turn_deg"] = float(dy)
			if absf(float(dy)) > 0.1:
				_log("pin: first spot refused, placed with a %.0f deg turn about the chest" % float(dy))
			return r
	return {"why": why}


func _snap_pin(player, victim, plan: Dictionary) -> void:
	var pos: Vector3 = plan["pos"]
	var f: Vector3 = plan["fwd"]
	pos.y += 0.05
	_exec_base = pos
	_exec_f = f
	_exec_left = Vector3.UP.cross(f)
	if player.has_method("teleport"):
		player.call("teleport", pos)
	if player.has_method("set_look_angles"):
		player.call("set_look_angles", atan2(-f.x, -f.z), 0.0)
	if player.has_method("reset_physics_interpolation"):
		player.call("reset_physics_interpolation")
	var ex: Dictionary = (plan["trk"] as Dictionary)["executor"]
	_pin_pending = {"table": true, "pin": ex["pin"], "foot": ".r", "chest0": plan["chest"],
		"sole_tab": _pin_lib.call("pin_sole_world", plan["trk"], plan["pos"], f), "logged": {}}
	_log("pin(table): chest %s (surface hit %s), start %.2f m from the chest, facing %s" % [str(plan["chest"]), str(plan["surface_hit"]), Vector2(pos.x - (plan["chest"] as Vector3).x, pos.z - (plan["chest"] as Vector3).z).length(), str(f)])


func _pin_release() -> void:
	if not _pin_held:
		return
	_pin_held = false
	for b in _pin_sleep.keys():
		if is_instance_valid(b):
			(b as PhysicalBone3D).can_sleep = bool(_pin_sleep[b])
	_pin_sleep = {}
	_log("pin: hold-down released")


func _pin_table_tick(dt: float, te: float) -> void:
	if _pin == null:
		return
	var pin: Dictionary = _pin["pin"]
	var v = _victim()
	var lg: Dictionary = _pin["logged"]
	# re-measure the chest just before the hold-down; the leg correction moves the planted sole by delta
	if te >= 0.85 and not _pin.has("delta") and v != null:
		var c := _pin_chest(v)
		if c.has("chest"):
			var dl: Vector3 = (c["chest"] as Vector3) - (_pin["sole_tab"] as Vector3)
			_pin["chest"] = c["chest"]
			var dlen := dl.length()
			var okd := dlen >= 0.03 and dlen <= 0.10
			_pin["delta"] = dl if okd else Vector3.ZERO
			_log("pin: chest moved %.3f m since the start, sole correction %s%s" % [((c["chest"] as Vector3) - (_pin["chest0"] as Vector3)).length(), str(dl), "" if okd else (" (under 3 cm: none needed)" if dlen < 0.03 else " (over 10 cm: no correction, victim moved)")])
		else:
			_pin["delta"] = Vector3.ZERO
	if te < float(pin["hold_down_from_t"]) or te > float(pin["release_t"]) or v == null or v.get("_ragdolling") != true:
		_pin_release()
		return
	var planted := te >= float(pin["plant_t"])
	var vmax := _hold_victim_down(v, dt, planted, te >= _exec_contact_s)
	# probes P3/P4: sole-to-chest, body rise and drift, bone speed
	var pb = _victim_phys(v, "body")
	if planted and pb != null and not _pin.has("body0"):
		_pin["body0"] = (pb as Node3D).global_position
	var k4 := int(te * 4.0)
	if not lg.has(k4) and _pin.has("sole_w"):
		lg[k4] = true
		var c2 := _pin_chest(v)
		var chest: Vector3 = c2.get("chest", _pin.get("chest", _pin["chest0"]))
		var sole: Vector3 = _pin["sole_w"]
		var rise := 0.0
		var drift := 0.0
		if _pin.has("body0") and pb != null:
			var d0: Vector3 = (pb as Node3D).global_position - (_pin["body0"] as Vector3)
			rise = d0.y
			drift = Vector2(d0.x, d0.z).length()
		var py: float = (_exec_player as Node3D).global_position.y
		_log("pin t=%.2f sole->chest %.3f m (sole %.3f m above the chest point, %.2f m above the floor), victim body rise %.3f m drift %.3f m, max held bone speed %.2f m/s, support foot %.3f m above the floor" % [te, sole.distance_to(chest), sole.y - chest.y, sole.y - py, rise, drift, vmax, float(_pin.get("support_y", -1.0)) - py])


func _twist_deg(q: Quaternion, axis: Vector3) -> float:
	# swing-twist: twist angle of q about the unit axis (same formula as twist_deg in tools/strike_rig.py)
	if q.w < 0.0:
		q = Quaternion(-q.x, -q.y, -q.z, -q.w)
	return rad_to_deg(2.0 * atan2(Vector3(q.x, q.y, q.z).dot(axis), q.w))


func _leg_twist(sk: Skeleton3D, side: String) -> String:
	# thigh twist about its own rest axis and foot twist about the shin rest axis, local pose rotations (what the table's audit measures)
	var iu := sk.find_bone("upperleg" + side)
	var il := sk.find_bone("lowerleg" + side)
	var ifo := sk.find_bone("foot" + side)
	if iu < 0 or il < 0 or ifo < 0:
		return "?"
	var au: Vector3 = (sk.get_bone_global_rest(iu).basis.orthonormalized() * Vector3.UP).normalized()
	var al: Vector3 = (sk.get_bone_global_rest(il).basis.orthonormalized() * Vector3.UP).normalized()
	var s := "thigh%.0f foot%.0f" % [_twist_deg(sk.get_bone_pose_rotation(iu), au), _twist_deg(sk.get_bone_pose_rotation(ifo), al)]
	if _ik != null:
		var cn: Dictionary = _ik.call("leg_twist", sk, iu, il, ifo)
		s += " canon thigh%.0f foot%.0f" % [float(cn["thigh"]), float(cn["foot"])]
	return s


func _pin_leg_correct(sk: Skeleton3D, t: float, gx: Transform3D, inv: Transform3D, binv: Basis, sc: float, fr: Array) -> void:
	var ids := [sk.find_bone("upperleg.r"), sk.find_bone("lowerleg.r"), sk.find_bone("foot.r")]
	if int(ids[0]) < 0 or int(ids[1]) < 0 or int(ids[2]) < 0:
		return
	var dl = _pin.get("delta")
	var w := _ramp(t, 0.85, 1.05) * (1.0 - _ramp(t, 2.30, 2.50))
	if dl is Vector3 and (dl as Vector3).length() > 0.005 and w > 0.001:
		var saved := _save_rot(sk, ids)
		var tw0 := _leg_twist(sk, ".r") if _ik_due else ""
		var qf: Quaternion = _ik.call("bone_q", sk, ids[2])
		var a: Vector3 = sk.get_bone_global_pose(ids[2]).origin
		var pole: Vector3 = sk.get_bone_global_pose(ids[1]).origin - sk.get_bone_global_pose(ids[0]).origin
		if EXEC_LEG_SOLVE:
			_ik.call("solve_leg", sk, ids[0], ids[1], ids[2], a + binv * (dl as Vector3), pole, {"foot_q": qf, "min_bend": 2.0, "max_bend": 150.0, "foot_twist_max": EXEC_FOOT_TWIST_MAX})
		else:
			_ik.call("two_bone_hinge", sk, ids[0], ids[1], ids[2], a + binv * (dl as Vector3), pole, 2.0, 150.0)
			sk.set_bone_pose_rotation(ids[2], (_ik.call("bone_q", sk, sk.get_bone_parent(ids[2])).inverse() * qf).normalized())
		_blend_rot(sk, ids, saved, w)
		if _ik_due:
			_log("legtw pin_table t=%.2f w=%.2f delta=%.3f foot.r twist before %s -> after %s (limits thigh 25 foot 20)" % [t, w, (dl as Vector3).length(), tw0, _leg_twist(sk, ".r")])
	var fx: Transform3D = sk.get_bone_global_pose(ids[2]) * sk.get_bone_global_rest(ids[2]).affine_inverse()
	_pin["sole_w"] = gx * (fx * PIN_SOLE_REST)
	var fl := sk.find_bone("foot.l")
	if fl >= 0:
		_pin["support_y"] = (gx * sk.get_bone_global_pose(fl).origin).y


var _grip_logged := false
var _post_m := {}
var _post_xf := {}         # final (post clip + IK) executor bone world transforms, written by _ik_post
var _pin = null            # rifle pin state: {"p0", "stand", "foot"}
var _grip_neutral := Quaternion(0, 0, 0, 0)
var _pin_log_k := -1


func _pin_weight(t: float) -> float:
	var c := _exec_contact_s
	var cs := _shot_c(t)
	return _ramp(t, c - EXEC_PIN_FOOT_LEAD, c - EXEC_PIN_FOOT_LEAD + 0.4) * (1.0 - _ramp(t, cs + 0.5, cs + 0.8))


func _victim_chest():
	var v = _victim()
	var b = _victim_phys(v, "body")
	var c = _victim_collar()
	if b == null:
		return c
	return (b as Node3D).global_position.lerp(c as Vector3, 0.55) if c != null else (b as Node3D).global_position


# Rifle pin: the executor walks to EXEC_PIN_STAND behind the victim's chest, plants a foot on it and shoots down. The victim stays on the
# floor: while the foot is on, its bones may not move up and their velocities are damped (light hold-down, nothing floats).
func _pin_tick(dt: float, te: float) -> void:
	var p = _exec_player
	var v = _victim()
	var chest = _victim_chest()
	if p == null or v == null or chest == null:
		return
	if _pin == null:
		# stand beside the victim's chest, a little toward its hips, on the side the executor came from, facing up the body to the head
		var hb = _victim_phys(v, "head")
		var bb = _victim_phys(v, "body")
		var axis: Vector3 = ((hb as Node3D).global_position - (bb as Node3D).global_position) if (hb != null and bb != null) else -_exec_f
		axis.y = 0.0
		axis = axis.normalized() if axis.length() > 0.05 else Vector3.FORWARD
		var side: Vector3 = Vector3.UP.cross(axis)
		if side.dot((p as Node3D).global_position - (chest as Vector3)) < 0.0:
			side = -side
		var stand: Vector3 = (chest as Vector3) + (side * 0.75 - axis * 0.65).normalized() * EXEC_PIN_STAND
		stand.y = (p as Node3D).global_position.y
		var esk: Skeleton3D = p.get("character").get("skeleton")
		var dl: float = (esk.global_transform * esk.get_bone_global_pose(esk.find_bone("foot.l")).origin).distance_to(chest)
		var dr: float = (esk.global_transform * esk.get_bone_global_pose(esk.find_bone("foot.r")).origin).distance_to(chest)
		_pin = {"p0": (p as Node3D).global_position, "stand": stand, "foot": ".l" if dl < dr else ".r"}
		_log("pin: stand %.2f m from the chest, foot%s on the chest" % [EXEC_PIN_STAND, _pin["foot"]])
	var walk_end := maxf(0.3, minf(0.9, _exec_contact_s - EXEC_PIN_FOOT_LEAD))
	var k := _ramp(te, 0.0, walk_end)
	var want: Vector3 = (_pin["p0"] as Vector3).lerp(_pin["stand"], k)
	want.y = (p as Node3D).global_position.y
	if k < 1.0 or (p as Node3D).global_position.distance_to(want) > 0.02:
		if p.has_method("teleport"):
			p.call("teleport", want)
		else:
			(p as Node3D).global_position = want
	var wP := _pin_weight(te)
	if wP > 0.3 and te < _exec_contact_s and v.get("character") != null:
		var sim = v.get("character").get("_simulator")
		var vmax := 0.0
		if sim != null:
			for c in sim.get_children():
				if c is PhysicalBone3D:
					var b := c as PhysicalBone3D
					var lv: Vector3 = b.linear_velocity * 0.6
					lv.y = minf(lv.y, 0.0)
					b.linear_velocity = lv
					b.angular_velocity *= 0.6
					vmax = maxf(vmax, lv.length())
		v.set("_ragdoll_left", maxf(float(v.get("_ragdoll_left")), 5.0))
		var kk := int(te * 4.0)
		if kk != _pin_log_k:
			_pin_log_k = kk
			var esk2: Skeleton3D = p.get("character").get("skeleton")
			var fn: String = "foot" + String(_pin["foot"])
			var on: String = "foot" + (".r" if _pin["foot"] == ".l" else ".l")
			var fp: Vector3 = (_post_xf[fn] as Transform3D).origin if _post_xf.has(fn) else esk2.global_transform * esk2.get_bone_global_pose(esk2.find_bone(fn)).origin
			var other: Vector3 = (_post_xf[on] as Transform3D).origin if _post_xf.has(on) else esk2.global_transform * esk2.get_bone_global_pose(esk2.find_bone(on)).origin
			_log("pin t=%.2f w=%.2f foot->chest %.2f m (foot %.2f m above the chest centre), chest %.2f m above the floor, other foot %.2f m above the floor, victim max bone speed %.2f m/s" % [te, wP, fp.distance_to(chest as Vector3), fp.y - (chest as Vector3).y, (chest as Vector3).y - (p as Node3D).global_position.y, other.y - (p as Node3D).global_position.y, vmax])


# The executor's LEFT hand grabs the victim's collar; from then on ONLY the victim ragdoll is driven: its body (torso) PhysicalBone3D
# follows target = upright victim placed so its collar sits at (hand + offset recorded at the grab), facing the executor; head, arms and
# legs hang on their own joints. The executor's animation and IK never read the ragdoll (one-way).
func begin_grab(victim, te: float) -> void:
	end_grab()
	if victim == null or not is_instance_valid(victim) or victim.get("_ragdolling") != true or _exec_player == null:
		return
	var cv = victim.get("character")
	var vsk = cv.get("skeleton") if cv != null else null
	var pb = _victim_phys(victim, "body")
	if vsk == null or pb == null:
		_log("grab: no skeleton/body bone, not grabbing")
		return
	var bi: int = (vsk as Skeleton3D).find_bone("body")
	var ul: int = (vsk as Skeleton3D).find_bone("upperarm.l")
	var ur: int = (vsk as Skeleton3D).find_bone("upperarm.r")
	if bi < 0 or ul < 0 or ur < 0:
		return
	var p = _exec_player
	var f: Vector3 = -(p as Node3D).global_basis.z
	f.y = 0.0
	f = f.normalized()
	# model forward of the rig, measured on the executor's own skeleton (same rig): +1 if skeleton +Z faces where the player faces
	var esk = p.get("character").get("skeleton") if p.get("character") != null else null
	var zsign := 1.0
	if esk != null:
		zsign = 1.0 if ((esk as Node3D).global_basis.z.normalized().dot(f) >= 0.0) else -1.0
	var bones := []
	var sleep := []
	for c in (pb as Node).get_parent().get_children():
		if c is PhysicalBone3D:
			bones.append(c)
			sleep.append((c as PhysicalBone3D).can_sleep)
			(c as PhysicalBone3D).can_sleep = false
	var c0 = _victim_collar()
	_hold = {"npc": victim, "pb": pb, "bones": bones, "sleep": sleep, "f": f, "zsign": zsign, "t0": te,
		"x0": (pb as Node3D).global_transform, "rest_body": (vsk as Skeleton3D).get_bone_global_rest(bi),
		"collar_m": ((vsk as Skeleton3D).get_bone_global_rest(ul).origin + (vsk as Skeleton3D).get_bone_global_rest(ur).origin) * 0.5,
		"sc": (vsk as Node3D).global_basis.get_scale().x, "reach0": (c0 as Vector3) + Vector3.UP * 0.05 if c0 != null else _hold_point(p, f, Vector3.UP.cross(f)),
		"off": Vector3(0.0, 0.05, 0.12), "I": Vector3.ZERO, "shove_from": null, "stand": Vector3.ZERO}
	# lift path: first stand the torso up (shortest arc of the spine axis), then turn about the vertical to face the executor
	# (a single slerp from lying to upright can pass ~180 deg and flip the body over)
	# measured, not from the rig tables: current spine = body bone -> shoulder midpoint, current left = right shoulder -> left shoulder
	var ul_b = _victim_phys(victim, "upperarm.l")
	var ur_b = _victim_phys(victim, "upperarm.r")
	var q0: Quaternion = (pb as Node3D).global_transform.basis.orthonormalized().get_rotation_quaternion()
	if c0 != null and ul_b != null and ur_b != null:
		var s0: Vector3 = ((c0 as Vector3) - (pb as Node3D).global_position).normalized()
		var qs: Quaternion = _ik.call("arc", s0, Vector3.UP)
		var lft: Vector3 = qs * ((ul_b as Node3D).global_position - (ur_b as Node3D).global_position)
		lft.y = 0.0
		var want_l: Vector3 = Vector3.UP.cross(-f)            # victim faces the executor: its left = UP x (-f)
		var phi: float = lft.signed_angle_to(want_l, Vector3.UP) if lft.length() > 0.01 else 0.0
		_hold["lift"] = [q0, qs, Vector3.UP, phi]
		_hold["qend"] = _hold_target(p, te, true).basis.get_rotation_quaternion()   # hold orientation: the rig's standing pose facing the executor
	_log("grab begin t=%.2f (frame %d) rig zsign=%.0f collar rest y=%.3f scale=%.3f" % [te, Engine.get_physics_frames(), zsign, (_hold["collar_m"] as Vector3).y, float(_hold["sc"])])


func end_grab() -> void:
	if _hold == null:
		return
	var h: Dictionary = _hold
	_hold = null
	var bones: Array = h["bones"]
	for k in bones.size():
		if is_instance_valid(bones[k]):
			(bones[k] as PhysicalBone3D).can_sleep = bool(h["sleep"][k])
	_log("grab end (frame %d)" % Engine.get_physics_frames())


func _hold_target(p, te: float, orient_only := false) -> Transform3D:
	var f: Vector3 = _hold["f"]
	var l: Vector3 = Vector3.UP.cross(f)
	var esk: Skeleton3D = p.get("character").get("skeleton")
	var hi := esk.find_bone("hand.l")
	var hand: Vector3 = (_post_xf["hand.l"] as Transform3D).origin if _post_xf.has("hand.l") else (esk.global_transform * esk.get_bone_global_pose(hi)).origin
	var off: Vector3 = _hold["off"]
	var collar: Vector3 = hand + l * off.x + Vector3.UP * off.y + f * off.z      # offset recorded at the grab, executor frame
	var sc: float = _hold["sc"]
	var cm: Vector3 = _hold["collar_m"]
	if te >= _shove_s() and not orient_only:
		if _hold["shove_from"] == null:
			_hold["shove_from"] = collar
			_log("shove: victim pushed to %.2f m in front of the right shoulder" % EXEC_RIFLE_STAND_DIST)
			var st: Vector3 = _exec_bone_world(p, "upperarm.r") + f * EXEC_RIFLE_STAND_DIST     # straight in front of the rifle shoulder
			st.y = (p as Node3D).global_position.y + cm.y * sc + 0.02                             # toes on the floor
			_hold["stand"] = st
		collar = (_hold["shove_from"] as Vector3).lerp(_hold["stand"], _ramp(te, _shove_s(), _shove_s() + 0.3))
	var vf: Vector3 = -f                                    # victim faces the executor
	var zc: Vector3 = vf * float(_hold["zsign"])
	var xc: Vector3 = Vector3.UP.cross(zc)
	var wb := Basis(xc * sc, Vector3.UP * sc, zc * sc)
	var w := Transform3D(wb, collar - wb * cm)
	var tgt: Transform3D = w * (_hold["rest_body"] as Transform3D) * (_hold["pb"] as PhysicalBone3D).body_offset
	tgt.basis = tgt.basis.orthonormalized()
	var t0: float = _hold["t0"]
	var k := _ramp(te, t0, t0 + EXEC_GRAB_LIFT_SEC)
	if k < 1.0 and _hold.has("lift") and not orient_only:
		var lf: Array = _hold["lift"]
		var k1 := _ramp(te, t0, t0 + EXEC_GRAB_LIFT_SEC * 0.7)
		var k2 := _ramp(te, t0 + EXEC_GRAB_LIFT_SEC * 0.3, t0 + EXEC_GRAB_LIFT_SEC)
		var qst: Quaternion = Quaternion.IDENTITY.slerp(lf[1], k1)
		var q: Quaternion = (Quaternion(lf[2] as Vector3, float(lf[3]) * k2) * qst * (lf[0] as Quaternion)).normalized()
		var qe: Quaternion = tgt.basis.get_rotation_quaternion()
		if q.dot(qe) < 0.0:
			qe = -qe
		tgt = Transform3D(Basis(q.slerp(qe, k2 * k2)), (_hold["x0"] as Transform3D).origin.lerp(tgt.origin, k))
	return tgt


func _tick_grab(dt: float, te: float) -> void:
	var v = _hold["npc"]
	var p = _exec_player
	var pb = _hold["pb"]
	if v == null or not is_instance_valid(v) or p == null or not is_instance_valid(p) or not is_instance_valid(pb) or float(v.get("health")) <= 0.0 or v.get("_ragdolling") != true:
		end_grab()
		return
	var b := pb as PhysicalBone3D
	var tgt := _hold_target(p, te)
	var e: Vector3 = tgt.origin - b.global_position
	var I: Vector3 = ((_hold["I"] as Vector3) + e * dt).limit_length(0.3)
	_hold["I"] = I
	var d: Dictionary = _ik.call("drive_to", b.global_transform, tgt, 14.0, 12.0, 8.0, 14.0)
	var vb: Vector3 = (d["v"] as Vector3) + I * 30.0
	var wb: Vector3 = d["w"]
	b.linear_velocity = vb
	b.angular_velocity = wb
	for o in _hold["bones"]:
		if o != b and is_instance_valid(o):
			# limbs hang loose on their joints; their motion relative to the carried torso is damped (no flailing, no spin)
			var ob := o as PhysicalBone3D
			var rigid: Vector3 = vb + wb.cross(ob.global_position - b.global_position)
			ob.linear_velocity = ob.linear_velocity.lerp(rigid, 0.2)
			ob.angular_velocity = ob.angular_velocity.lerp(wb, 0.1) * 0.95
	v.set("_ragdoll_left", maxf(float(v.get("_ragdoll_left")), 5.0))
	# measurements: torso tilt (body -> shoulder midpoint vs up), facing error, collar and toe height above the executor's feet
	var c = _victim_collar()
	if c != null:
		var torso: Vector3 = (c as Vector3) - b.global_position
		_grab_tilt = rad_to_deg(torso.angle_to(Vector3.UP)) if torso.length() > 0.05 else 0.0
		var k := int(te * 4.0)
		if k != _hold_log_k:
			_hold_log_k = k
			var fy := 1e9
			for fb in ["foot.l", "foot.r"]:
				var fpb = _victim_phys(v, fb)
				if fpb != null:
					fy = minf(fy, (fpb as Node3D).global_position.y)
			var ul = _victim_phys(v, "upperarm.l")
			var ur = _victim_phys(v, "upperarm.r")
			var face := -1.0
			if ul != null and ur != null:
				var vl: Vector3 = (ul as Node3D).global_position - (ur as Node3D).global_position   # victim left
				var vfwd: Vector3 = vl.cross(Vector3.UP)
				vfwd.y = 0.0
				if vfwd.length() > 0.01:
					face = rad_to_deg(vfwd.normalized().angle_to(-(_hold["f"] as Vector3)))
			var py: float = (p as Node3D).global_position.y
			_log("hold t=%.2f tilt %.1f deg, facing err %.0f deg, orient err %.0f deg, angvel %.2f, pos err %.3f m, collar %.2f m, lowest foot bone %.2f m above the executor's feet" % [te, _grab_tilt, face, float(d["ang"]), b.angular_velocity.length(), float(d["err"]), (c as Vector3).y - py, fy - py])


var _aim_log_k := -1


func _log_aim(te: float) -> void:
	# oracle: the REAL Muzzle node (+Z = barrel) against the skull centre, read from the scene tree
	if not DEBUG or _exec_player == null or _aim_weight(te) < 0.99:
		return
	var k := int(te * 5.0)
	if k == _aim_log_k:
		return
	_aim_log_k = k
	var m = _muzzle_node(_exec_player.get("character"))
	var skull = _victim_skull()
	if m == null or skull == null:
		return
	var mx: Transform3D = (m as Node3D).global_transform
	var to: Vector3 = (skull as Vector3) - mx.origin
	_log("aim t=%.2f barrel-to-skull %.1f deg, muzzle->skull %.2f m" % [te, rad_to_deg(mx.basis.z.normalized().angle_to(to)), to.length()])


func _muzzle_fx(player, at: Vector3, rifle: bool, shotgun := false) -> void:
	# stock shot look and sound, placed at the real muzzle (CombatController._fx puts its flash on the first-person camera)
	var host = null
	var wr = load("res://scripts/world/world_runtime.gd")
	var cur = wr.get("current") if wr != null else null
	if cur != null:
		host = cur.get("local_fx")
	if host == null:
		host = get_tree().current_scene
	if host == null:
		return
	var n := Node3D.new()
	n.name = "ExecMuzzleFx"
	(host as Node).add_child(n)
	n.global_position = at
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.82, 0.45)
	light.omni_range = 3.2
	light.shadow_enabled = false
	light.light_energy = 1.6 if (rifle or shotgun) else 0.9
	n.add_child(light)
	var sfx = get_node_or_null("/root/Sfx")
	if sfx != null and sfx.has_method("play_at"):
		if shotgun:
			sfx.call("play_at", &"shotgun", n, -8.0, randf_range(0.9, 1.02))
		elif rifle:
			var cm := {}
			var cmb = player.get("combat")
			if cmb != null and cmb.get_script() != null:
				cm = (cmb.get_script() as Script).get_script_constant_map()
			var pr = cm.get("RIFLE_PITCH", Vector2(0.95, 1.05))
			sfx.call("play_at", &"rifle", n, float(cm.get("RIFLE_DB", -6.0)), randf_range(pr.x, pr.y), 25.0, 4.0, float(cm.get("RIFLE_MAX_DB", 3.0)))
		else:
			sfx.call("play_at", &"gunshot", n, -12.0, randf_range(0.9, 1.1))
	var cv = player.get("character")
	if cv != null:
		if cv.has_method("play_weapon_fire"):
			cv.call("play_weapon_fire")
		if cv.has_method("puff_held_muzzle"):
			cv.call("puff_held_muzzle")
	get_tree().create_timer(0.06).timeout.connect(func() -> void:
		if is_instance_valid(light):
			light.queue_free())
	get_tree().create_timer(4.0).timeout.connect(func() -> void:
		if is_instance_valid(n):
			n.queue_free())


func _contact(player, id: int, xid: int = -1) -> void:
	if xid == _exec_id and _exec_active:
		_log("shot clock: clip te=%.3f contact %.3f (late %.3f s), physics time %.3f (clip - physics %.3f s), clip-clock dispatch %s" % [float(Time.get_ticks_msec() - _exec_t0_ms) / 1000.0, _exec_contact_s, float(Time.get_ticks_msec() - _exec_t0_ms) / 1000.0 - _exec_contact_s, _exec_phys_t, float(Time.get_ticks_msec() - _exec_t0_ms) / 1000.0 - _exec_phys_t, str(EXEC_SHOT_CLIP_CLOCK)])
	if not EXEC_SHOT_CLIP_CLOCK or xid != _exec_id or not _exec_active:
		end_grab()   # clip-clock mode: the grab is released after the shot below (the victim stays held on the shot frame)
	if xid != _exec_id or not _exec_active:
		return
	var st = _npcs.get(id)
	if st == null or not is_instance_valid(st["npc"]) or not is_instance_valid(player):
		return
	var victim = st["npc"]
	if float(victim.get("health")) <= 0.0:
		return
	var hips: Vector3 = (victim as Node3D).global_position + Vector3.UP * 0.3
	if victim.get("character") != null:
		hips = (victim.get("character") as Node).call("hips_world_position")
	var dir: Vector3 = hips - (player as Node3D).global_position
	dir.y = -0.6
	dir = dir.normalized()
	var peer = player.get("peer_id")
	var peer_id: int = int(peer) if peer != null else 1
	if victim.has_method("_scream"):
		victim.call("_scream")
	var f0 := Engine.get_physics_frames()
	var t0 := Time.get_ticks_msec()
	var hit_pos: Vector3 = hips + Vector3.UP * 0.4
	_kill_ms = Time.get_ticks_msec()
	_kill_stages = {}
	var shot := _is_shot_track(_exec_track_name)
	var mzn = _muzzle_node(player.get("character")) if shot else null
	if EXEC_SHOT_FROM_MUZZLE and shot:
		var skull = _victim_skull()
		if skull != null and mzn != null:
			var mxf: Transform3D = (mzn as Node3D).global_transform
			# the Muzzle node is read outside the skeleton modifier and can lag the clip + IK pose; the pose written by the
			# modifier this frame (hand.r recorded in _record_post x Muzzle-in-hand) is the one drawn, so use it
			var mih = _muzzle_in_hand(player.get("character"))
			if _post_xf.has("hand.r") and mih != null:
				var mpost: Transform3D = (_post_xf["hand.r"] as Transform3D) * (mih as Transform3D)
				_log("SHOT muzzle: node vs modifier pose %.3f m apart, %.1f deg" % [mpost.origin.distance_to(mxf.origin), rad_to_deg(mpost.basis.z.normalized().angle_to(mxf.basis.z.normalized()))])
				mxf = mpost
			hit_pos = mxf.origin                     # apply_player_hit's hit_from = the shooter position (npc.gd _attacker_for_hit)
			dir = ((skull as Vector3) - mxf.origin).normalized()
			var fwd: Vector3 = -(player as Node3D).global_basis.z
			var dh: Vector3 = (skull as Vector3) - (player as Node3D).global_position
			dh.y = 0.0
			_log("SHOT %s: barrel-to-skull %.1f deg, muzzle->skull %.2f m, executor yaw error %.1f deg, victim tilt %.1f deg" % [_exec_track_name, rad_to_deg(mxf.basis.z.normalized().angle_to(dir)), mxf.origin.distance_to(skull as Vector3), rad_to_deg(fwd.angle_to(dh.normalized())) if dh.length() > 0.01 else -1.0, _grab_tilt])
		elif skull != null:
			hit_pos = skull
			_log("SHOT: no Muzzle node on the held weapon, hit from the skull")
	if _is_strike_track() and _strike != null and _strike["tip_w"] != null and _strike["target_w"] != null:
		var tip: Vector3 = _strike["tip_w"]
		var tg: Vector3 = _strike["target_w"]
		hit_pos = tip                              # hit_from = the weapon contact point
		dir = (tg - tip).normalized() if tip.distance_to(tg) > 0.01 else Vector3.DOWN
		_log("STRIKE %s: tip->%s %.3f m at the kill frame %d, tip speed max %.1f m/s over %d posed frames near the contact" % [_exec_track_name, String((_strike["spec"] as Dictionary).get("target", "head")), tip.distance_to(tg), Engine.get_physics_frames(), float(_strike.get("v_max", -1.0)), int(_strike.get("v_n", 0))])
		var sfx = get_node_or_null("/root/Sfx")
		if sfx != null and sfx.has_method("play_at"):
			sfx.call("play_at", &"melee_hit", victim, -6.0, randf_range(0.85, 1.0))
	_shot_dir = dir
	_skull_locked = _skull_last if _skull_last != null else _victim_skull()
	end_grab()
	if EXEC_PISTOL_FX and _is_gun_fx_track(_exec_track_name):
		if mzn != null:
			_muzzle_fx(player, hit_pos if (EXEC_SHOT_FROM_MUZZLE and hit_pos.distance_to((mzn as Node3D).global_position) < 1.0) else (mzn as Node3D).global_position, _exec_track_name.begins_with("RIFLE") and not _exec_weapon_id.contains("shotgun"), _exec_weapon_id.contains("shotgun"))
		else:
			var cmb = player.get("combat")
			var dw = player.call("drawn_weapon") if player.has_method("drawn_weapon") else null
			if cmb != null and dw != null and cmb.has_method("_fx"):
				cmb.call("_fx", &"shotgun" if _exec_weapon_id.contains("shotgun") else (&"rifle" if _exec_track_name.begins_with("RIFLE") else &"pistol"), true, String(dw.get("id")))
		_log("shot fx played frame %d t=%d ms" % [Engine.get_physics_frames(), Time.get_ticks_msec()])
	var tfx := Time.get_ticks_usec()
	victim.call("apply_player_hit", peer_id, 9999.0, hit_pos, 0.8, dir)
	_kill_stages["hit_ms"] = snappedf(float(Time.get_ticks_usec() - tfx) / 1000.0, 0.01)
	_pf("hit", tfx)
	_clear_down(st)
	_log("execution contact: %s dead=%s (frame %d, +%d ms after fx)" % [str(victim.name), str(float(victim.get("health")) <= 0.0), f0, Time.get_ticks_msec() - t0])
	if EXEC_HIT_IMPULSE:
		var trc := Time.get_ticks_usec()
		_react(victim, player, id, 0)
		_kill_stages["react_ms"] = snappedf(float(Time.get_ticks_usec() - trc) / 1000.0, 0.01)
		get_tree().create_timer(0.05).timeout.connect(_react.bind(victim, player, id, 1))
	if bool(EXEC_SEVER_BY_TRACK.get(_exec_track_name, EXEC_CRUSH_HEAD)) and EXEC_CRUSH_HEAD:
		var delay := float(EXEC_HEAD_DELAY.get(_exec_track_name, 0.3))
		if delay <= 0.0:
			if not _crush(id):
				_log("head crush not possible on the contact frame, retrying next frames")
				get_tree().create_timer(0.02).timeout.connect(_crush.bind(id, 3))
		else:
			get_tree().create_timer(delay).timeout.connect(_crush.bind(id))


func _crush(id: int, retries: int = 0) -> bool:
	var st = _npcs.get(id)
	if st == null or not is_instance_valid(st["npc"]):
		return false
	# HOOD 0.14.33+: the game's own dismemberment (CharacterVisual.dismember). The game returns 0 without cutting when its
	# "Dismemberment" setting (GameConfig.dismemberment) is off, so the setting is respected with no flag of ours.
	var npc = st["npc"]
	var cv = npc.get("character")
	if cv == null or not is_instance_valid(cv) or not (cv as Object).has_method("dismember"):
		_log("head cut: no native CharacterVisual.dismember (game older than 0.14.33?), skipped")
		return true
	var gc = get_node_or_null("/root/GameConfig")
	if gc != null and gc.get("dismemberment") == false:
		_log("head cut: game setting Dismemberment is off, skipped")
		return true
	if cv.has_method("limb_mask") and (int(cv.call("limb_mask")) & DISMEMBER_HEAD) != 0:
		return true   # the game already took the head (its own kill roll)
	var tsv := Time.get_ticks_usec()
	var dir: Vector3 = _shot_dir if _shot_dir.length_squared() > 0.0001 else Vector3.DOWN
	var impulse: Vector3 = dir.normalized() * 10.0 + Vector3.UP * 3.0   # gib speed = clamp(|impulse| * 0.35, 2.4, 7.5) in _throw_limb
	if npc.get("health") != null and float(npc.get("health")) <= 0.0 and npc.get("limb_mask") != null:
		# same bookkeeping as npc._rpc_ragdoll_begin: keeps the head off when NetInterest / WorldRuntime call npc.sync_limbs()
		npc.set("limb_mask", int(npc.get("limb_mask")) | DISMEMBER_HEAD)
	var fresh := int(cv.call("dismember", DISMEMBER_HEAD, true, impulse))
	var ok: bool = fresh != 0 or (cv.has_method("limb_mask") and (int(cv.call("limb_mask")) & DISMEMBER_HEAD) != 0)
	_kill_stages["sever_ms"] = snappedf(float(Time.get_ticks_usec() - tsv) / 1000.0, 0.01)
	_pf("sever", tsv)
	_log("head cut (native) ok=%s fresh=%d (frame %d, t=%d ms)" % [str(ok), fresh, Engine.get_physics_frames(), Time.get_ticks_msec()])
	if not ok and retries > 0:
		get_tree().create_timer(0.03).timeout.connect(_crush.bind(id, retries - 1))
	return ok


func _react(victim, player, id: int, pass_no: int) -> void:
	# short impulse on the freshly ragdolled victim (the bones may not exist on the contact frame: this runs again 0.05 s later)
	if victim == null or not is_instance_valid(victim) or player == null or not is_instance_valid(player):
		return
	var cv = victim.get("character")
	var sim = cv.get("_simulator") if cv != null else null
	if sim == null or not is_instance_valid(sim):
		return
	var head = null
	var body = null
	for c in sim.get_children():
		if c is PhysicalBone3D:
			var bn := String(c.bone_name)
			if bn == "head":
				head = c
			elif bn == "body":
				body = c
	if head == null or body == null:
		return
	var away: Vector3 = (body as Node3D).global_position - (player as Node3D).global_position
	away.y = 0.0
	away = away.normalized() if away.length() > 0.05 else Vector3.FORWARD
	var dv_head := Vector3.ZERO
	var dv_body := Vector3.ZERO
	if _is_strike_track():
		var sdir: Vector3 = _shot_dir if _shot_dir.length() > 0.5 else Vector3.DOWN
		if _exec_track_name == "STRIKE_KNIFE":
			dv_head = Vector3.DOWN * 0.5
			dv_body = Vector3.DOWN * 1.0
		else:
			dv_head = sdir * 2.5 + Vector3.DOWN * 1.0
			dv_body = Vector3.DOWN * 0.5
	elif _exec_track_name == "RIFLE_PIN":
		dv_head = (_shot_dir if _shot_dir.length() > 0.5 else Vector3.DOWN) * 3.0
		dv_body = Vector3.DOWN * 0.6
	elif _is_shot_track(_exec_track_name):
		var aim: Vector3 = _shot_dir if _shot_dir.length() > 0.5 else ((head as Node3D).global_position - ((player as Node3D).global_position + Vector3.UP * 1.2)).normalized()
		dv_head = aim * 3.0 + away * 1.8
		dv_body = aim * 1.2 + away * 1.4
	else:
		var side := Vector3.UP.cross(away)
		dv_head = Vector3.DOWN * 2.0 + side * 1.4
		dv_body = Vector3.DOWN * 0.7 + side * 0.9
	if pass_no > 0:
		dv_head *= 0.5
		dv_body *= 0.5
	(head as PhysicalBone3D).apply_central_impulse(dv_head * (head as PhysicalBone3D).mass)
	(body as PhysicalBone3D).apply_central_impulse(dv_body * (body as PhysicalBone3D).mass)
	_log("hit impulse pass %d: head dv %s body dv %s (frame %d)" % [pass_no, str(dv_head), str(dv_body), Engine.get_physics_frames()])


func _finish(mod, id: int, xid: int = -1) -> void:
	if xid != _exec_id:
		if is_instance_valid(mod):
			(mod as Node).queue_free()
		return
	if is_instance_valid(mod):
		(mod as Node).queue_free()
	if is_instance_valid(_exec_mod):
		(_exec_mod as Node).queue_free()
	_exec_mod = null
	var st = _npcs.get(id)
	if st != null:
		st["exec"] = false
	_end_cinematic()


func dbg_stats() -> Dictionary:
	return _stats
