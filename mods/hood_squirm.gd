extends RefCounted
## Physics "survival response" for knocked-down (downed, alive) HOOD NPCs. NOT yet seen in game.
##
## INTEGRATION (hood_exec.gd; this file is loaded like hood_exec_anims.gd, e.g.
##   const Squirm = preload("user://mods/hood_squirm.gd")  -- or load() + a var if preload of user:// fails)
##   1. in _begin_down(), after st["down"] = true:
##        if SQUIRM_ON: Squirm.begin(n, [])        # lost limbs are read from the game's CharacterVisual.limb_mask() (0.14.33+)
##   2. in _step(), in the `if st["down"]:` branch, BEFORE the return (runs every 0.1 s tick):
##        Squirm.update(n, 0.1)        # or call from _process(dt) with the real dt for smoother timing:
##                                     # update() is cheap; impulses fire on its own timers
##   3. in _clear_down(st):       Squirm.end(st["npc"])   (also call when hp <= 0: the existing _clear_down path)
##   4. set Squirm.SQUIRM_ENABLED = false to disable at runtime. Optional: Squirm.set_duration(DOWNED_TIMEOUT_SEC).
## Peers: no @rpc. The stock ragdoll is simulated locally on every peer; each peer with the mod runs the same
## begin/update/end from its own knowledge of the downed state (hood_exec is host-only today, so a client peer
## needs its own trigger, e.g. n.get("_ragdolling") == true and health > 0). Randomness is per-peer, so the
## exact pulses differ between peers; that is acceptable for visuals.
##
## Everything here is guesses until tuned live: impulses are expressed as velocity changes (m/s) and
## multiplied by bone mass, so tune SQUIRM_STRENGTH first.

# ---------------------------------------------------------------- flags
static var SQUIRM_ENABLED := true
static var SQUIRM_STRENGTH := 3.0           # global multiplier on every impulse
static var SQUIRM_CRAWL := true             # pull an intact arm toward a heading and drag the body
static var SQUIRM_FLAIL := true             # rhythmic arm and leg flailing
static var SQUIRM_TWITCH := true            # short bursts of small random kicks
static var SQUIRM_HEADLIFT := true
static var SQUIRM_SOUND := true
static var SQUIRM_SOUND_INTERVAL_MIN := 2.2 # s between groans/gasps at vitality 1 (stretches as vitality falls)
static var SQUIRM_SOUND_INTERVAL_MAX := 6.0
static var SQUIRM_SCREAM_CHANCE := 0.12     # chance a sound is a (quiet-ish) scream instead of a groan/gasp
static var SQUIRM_BLOOD := true
static var SQUIRM_BLOOD_MAX_DECALS := 8    # per downed NPC (stock cap is 48 shared)
static var SQUIRM_DURATION := 30.0          # s for vitality to run from 1 to ~0 (match DOWNED_TIMEOUT_SEC)
static var SQUIRM_VITALITY_FLOOR := 0.06    # never fully still: faint twitches remain
static var SQUIRM_MAX_ACTIVE := 6           # NPCs animated at once; later ones skip until a slot frees
static var SQUIRM_MAX_SPEED := 2.5          # skip impulses while the body moves faster (thrown, carried, hit)

const SCREAMS: Array = [&"npc_scream_1", &"npc_scream_2"]   # npc.gd:152, sfx.gd:211-212
const ARM_L := ["upperarm.l", "lowerarm.l", "hand.l"]
const ARM_R := ["upperarm.r", "lowerarm.r", "hand.r"]
const LEG_L := ["upperleg.l", "lowerleg.l", "foot.l"]
const LEG_R := ["upperleg.r", "lowerleg.r", "foot.r"]
# sev groups index hood_gore GROUPS: 0 torso 1 head 2 armL 3 armR 4 legL 5 legR

static var _st: Dictionary = {}     # npc instance id -> state
static var _prune_t := 0.0
static var _order: Array = []       # ids in begin order; first SQUIRM_MAX_ACTIVE are active


static func active_count() -> int:
	return mini(_order.size(), SQUIRM_MAX_ACTIVE)


static func set_strength(v: float) -> void:
	SQUIRM_STRENGTH = v


static func set_enabled(v: bool) -> void:
	SQUIRM_ENABLED = v


static func set_duration(sec: float) -> void:
	if sec > 0.0:
		SQUIRM_DURATION = sec


static func begin(npc, sev_groups: Array = []) -> void:
	if not SQUIRM_ENABLED or npc == null or not is_instance_valid(npc):
		return
	_prune()
	var id: int = npc.get_instance_id()
	if _st.has(id):
		_st[id]["sev"] = sev_groups.duplicate()
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = id * 2654435761 + 17
	var ang := rng.randf() * TAU
	var heading := Vector3(cos(ang), 0.0, sin(ang))
	var ls = npc.get("_last_shot_dir")      # crawl away from the shooter
	if ls is Vector3 and (ls as Vector3).length_squared() > 0.01:
		var fl := Vector3((ls as Vector3).x, 0.0, (ls as Vector3).z)
		if fl.length_squared() > 0.01:
			heading = fl.normalized().rotated(Vector3.UP, rng.randf_range(-0.7, 0.7))
	_st[id] = {
		"npc": npc, "rng": rng, "t": 0.0, "sev": sev_groups.duplicate(), "bones": {}, "bones_ok": false,
		"heading": heading, "flail_t": rng.randf_range(0.2, 0.6), "arm_i": 0, "pull_t": rng.randf_range(0.5, 1.2),
		"twitch_t": rng.randf_range(1.5, 4.0), "twitch_n": 0, "head_t": rng.randf_range(2.0, 5.0),
		"snd_t": rng.randf_range(0.6, 2.0), "blood_t": rng.randf_range(1.0, 2.5), "smear_t": 0.0,
		"decals": 0, "sev_t": 0.0, "turn_t": rng.randf_range(4.0, 9.0),
	}
	_order.append(id)


static func end(npc) -> void:
	if npc == null or not is_instance_valid(npc):
		_prune()
		return
	var id: int = npc.get_instance_id()
	_st.erase(id)
	_order.erase(id)


static func _prune() -> void:
	for id in _st.keys():
		if not is_instance_valid(_st[id]["npc"]):
			_st.erase(id)
			_order.erase(id)


static func vitality_of(npc) -> float:
	if npc == null or not is_instance_valid(npc) or not _st.has(npc.get_instance_id()):
		return 0.0
	return _vitality(_st[npc.get_instance_id()])


static func _vitality(s: Dictionary) -> float:
	var x: float = clampf(float(s["t"]) / maxf(SQUIRM_DURATION, 1.0), 0.0, 1.0)
	return maxf(SQUIRM_VITALITY_FLOOR, pow(1.0 - x, 1.4))


static func update(npc, delta: float) -> void:
	if not SQUIRM_ENABLED or npc == null or not is_instance_valid(npc) or not npc is Node3D:
		return
	if not (npc as Node).is_inside_tree() or (npc as Node).is_queued_for_deletion():
		return
	var id: int = npc.get_instance_id()
	if not _st.has(id):
		return
	_prune_t -= delta
	if _prune_t <= 0.0:
		_prune_t = 2.0
		_prune()
	# slot cap: only the first N begun NPCs animate; the rest keep their stock ragdoll
	var slot: int = _order.find(id)
	if slot < 0 or slot >= SQUIRM_MAX_ACTIVE:
		return
	var h = npc.get("health")
	if h != null and float(h) <= 0.0:
		end(npc)
		return
	if npc.get("_ragdolling") != true:
		return                              # not (yet) a ragdoll: wait, do not advance vitality
	if int(npc.get("net_carried_by") if npc.get("net_carried_by") != null else 0) != 0:
		return                              # being carried / dragged by a player
	var s: Dictionary = _st[id]
	s["t"] = float(s["t"]) + delta
	if not _resolve_bones(npc, s):
		return
	var body = s["bones"].get("body")
	if body == null or not is_instance_valid(body):
		s["bones_ok"] = false
		return
	if (body as PhysicalBone3D).linear_velocity.length() > SQUIRM_MAX_SPEED:
		return
	s["sev_t"] = float(s["sev_t"]) - delta
	if s["sev_t"] <= 0.0:
		s["sev_t"] = 1.0
		_refresh_sev(npc, s)
	var vit: float = _vitality(s)
	var k: float = SQUIRM_STRENGTH * vit
	if SQUIRM_FLAIL:
		_tick_flail(s, delta, k)
	if SQUIRM_CRAWL:
		_tick_crawl(npc, s, delta, k)
	if SQUIRM_TWITCH:
		_tick_twitch(s, delta, k, vit)
	if SQUIRM_HEADLIFT:
		_tick_head(s, delta, k, vit)
	if SQUIRM_SOUND:
		_tick_sound(npc, s, delta, vit)
	if SQUIRM_BLOOD:
		_tick_blood(npc, s, delta, vit)


# ---------------------------------------------------------------- bones
static func _resolve_bones(npc, s: Dictionary) -> bool:
	if s["bones_ok"]:
		return true
	var cv = npc.get("character")                   # npc.gd:566 CharacterVisual
	if cv == null or not is_instance_valid(cv):
		return false
	var sim = cv.get("_simulator")                  # character_visual.gd:441
	if sim == null or not is_instance_valid(sim):
		return false
	var d := {}
	# node names are "Phys_<bone>" with '.' sanitised by Godot, so key on pb.bone_name (character_visual.gd:3638)
	for c in (sim as Node).get_children():
		var pb := c as PhysicalBone3D
		if pb != null:
			d[String(pb.bone_name)] = pb
	if not d.has("body"):
		return false
	s["bones"] = d
	s["bones_ok"] = true
	return true


## Lost limbs from the game's native dismemberment (HOOD 0.14.33+, CharacterVisual.limb_mask(), Dismember bits), as the old
## group numbers (1 head, 2 arm.l, 3 arm.r, 4 leg.l, 5 leg.r; a forearm / shin cut counts as the whole limb).
## The game only cuts corpses, so for a living downed NPC this stays empty; kept so a cut body part is never kicked.
const _MASK_GROUP := {1: 1, 2: 2, 32: 2, 4: 3, 64: 3, 8: 4, 128: 4, 16: 5, 256: 5}

static func _refresh_sev(npc, s: Dictionary) -> void:
	var cv = npc.get("character")
	if cv == null or not is_instance_valid(cv) or not (cv as Object).has_method("limb_mask"):
		return
	var mask := int(cv.call("limb_mask"))
	var out: Array = []
	for bit in _MASK_GROUP:
		if (mask & int(bit)) != 0 and not (int(_MASK_GROUP[bit]) in out):
			out.append(int(_MASK_GROUP[bit]))
	s["sev"] = out


static func _bone(s: Dictionary, name: String):
	var b = s["bones"].get(name)
	if b != null and is_instance_valid(b):
		return b
	return null


static func _group_gone(s: Dictionary, g: int) -> bool:
	return g in (s["sev"] as Array)


## velocity change dv (m/s) applied as an impulse scaled by the bone's mass; offset is a world-space
## lever arm from the body origin so the impulse also spins the bone (Godot 4 apply_impulse position).
static func _kick(b, dv: Vector3, lever := Vector3.ZERO) -> void:
	if b == null:
		return
	var pb := b as PhysicalBone3D
	if lever == Vector3.ZERO:
		pb.apply_central_impulse(dv * pb.mass)
	else:
		pb.apply_impulse(dv * pb.mass, lever)


static func _spin(b, w: Vector3) -> void:
	if b != null and "angular_velocity" in b:
		(b as PhysicalBone3D).angular_velocity += w       # PhysicalBone3D has no torque call; add angular velocity


static func _rv(rng: RandomNumberGenerator, a: float) -> Vector3:
	return Vector3(rng.randf_range(-a, a), rng.randf_range(-a * 0.6, a), rng.randf_range(-a, a))


# ---------------------------------------------------------------- behaviours
## rhythmic arm and leg flailing: one limb per beat, alternating, beat rate slows with vitality
static func _tick_flail(s: Dictionary, delta: float, k: float) -> void:
	s["flail_t"] = float(s["flail_t"]) - delta
	if s["flail_t"] > 0.0:
		return
	var rng: RandomNumberGenerator = s["rng"]
	s["flail_t"] = rng.randf_range(0.35, 0.8) / maxf(0.3, k + 0.3)
	s["arm_i"] = int(s["arm_i"]) + 1
	var limbs: Array = []
	if not _group_gone(s, 2): limbs.append(ARM_L)
	if not _group_gone(s, 3): limbs.append(ARM_R)
	if not _group_gone(s, 4): limbs.append(LEG_L)
	if not _group_gone(s, 5): limbs.append(LEG_R)
	if limbs.is_empty():
		_spin(_bone(s, "body"), _rv(rng, 1.2 * k))        # torso-only: writhe
		return
	var limb: Array = limbs[int(s["arm_i"]) % limbs.size()]
	var is_leg: bool = (limb == LEG_L or limb == LEG_R)
	var tip = _bone(s, limb[2])
	var mid = _bone(s, limb[1])
	var sgn: float = 1.0 if int(s["arm_i"]) % 2 == 0 else -1.0
	var dv := Vector3(rng.randf_range(-1, 1), rng.randf_range(0.5, 1.4) * sgn, rng.randf_range(-1, 1)) * (1.1 if is_leg else 1.5) * k
	_kick(tip, dv)
	_kick(mid, dv * 0.5)
	if k > 0.25:
		_spin(_bone(s, "body"), _rv(rng, 0.5 * k))


## crawl: an intact arm reaches ahead then pulls, the body is dragged along the heading.
## One arm gone: the other pulls harder and the body yaws (pulls on one side); both arms gone: legs push,
## no arms: body wriggles/rolls. Legs gone: crawl is arm-only (this is the normal case: lost leg -> knockdown).
static func _tick_crawl(npc, s: Dictionary, delta: float, k: float) -> void:
	s["pull_t"] = float(s["pull_t"]) - delta
	s["turn_t"] = float(s["turn_t"]) - delta
	var rng: RandomNumberGenerator = s["rng"]
	if s["turn_t"] <= 0.0:                               # drift heading now and then
		s["turn_t"] = rng.randf_range(4.0, 9.0)
		s["heading"] = (s["heading"] as Vector3).rotated(Vector3.UP, rng.randf_range(-0.8, 0.8))
	if s["pull_t"] > 0.0:
		return
	s["pull_t"] = rng.randf_range(0.9, 1.7) / maxf(0.35, k + 0.2)    # slower pulls as vitality drops
	if k < 0.12:
		return                                           # too weak to crawl, only twitches remain
	var heading: Vector3 = s["heading"]
	var body = _bone(s, "body")
	var arms: Array = []
	if not _group_gone(s, 2): arms.append(ARM_L)
	if not _group_gone(s, 3): arms.append(ARM_R)
	var legs_ok: bool = not _group_gone(s, 4) or not _group_gone(s, 5)
	var strength: float = k
	if arms.size() == 1:
		strength *= 1.15
	if arms.is_empty():
		if legs_ok:                                      # push with the legs, body bucks forward
			_kick(_bone(s, "foot.l"), heading * -1.2 * k + Vector3.UP * 0.5 * k)
			_kick(_bone(s, "foot.r"), heading * -1.2 * k + Vector3.UP * 0.5 * k)
			_kick(body, heading * 0.9 * k)
		else:
			_spin(body, Vector3(0, 1, 0) * rng.randf_range(-1.2, 1.2) * k)   # stump wriggle
			_kick(body, heading * 0.5 * k)
		return
	var arm: Array = arms[rng.randi() % arms.size()]
	var hand = _bone(s, arm[2])
	var fore = _bone(s, arm[1])
	# reach: hand ahead and slightly up; the reaction and drag are the pull on the body
	_kick(hand, heading * 1.6 * strength + Vector3.UP * 0.9 * strength)
	_kick(fore, heading * 0.9 * strength + Vector3.UP * 0.4 * strength)
	# pull phase 0.25 s later is approximated by a drag impulse on the body now (single-shot; keeps the cost flat)
	_kick(body, heading * 1.1 * strength + Vector3.UP * 0.3 * strength)
	# yaw a little toward the pulling side
	_spin(body, Vector3(0, 0.5 if arm == ARM_L else -0.5, 0) * k)
	if legs_ok and rng.randf() < 0.5:                   # weak leg scrabble
		var f = _bone(s, "foot.l") if not _group_gone(s, 4) else _bone(s, "foot.r")
		_kick(f, heading * -0.7 * k + Vector3.UP * 0.3 * k)
	s["smear_t"] = 0.5                                  # blood smear is allowed shortly after a pull


## twitch: a few quick small random kicks on one bone
static func _tick_twitch(s: Dictionary, delta: float, k: float, vit: float) -> void:
	var rng: RandomNumberGenerator = s["rng"]
	s["twitch_t"] = float(s["twitch_t"]) - delta
	if s["twitch_t"] > 0.0:
		return
	if int(s["twitch_n"]) <= 0:
		s["twitch_n"] = rng.randi_range(3, 5)
	s["twitch_n"] = int(s["twitch_n"]) - 1
	s["twitch_t"] = 0.06 if int(s["twitch_n"]) > 0 else rng.randf_range(2.5, 6.0) / maxf(0.4, vit + 0.2)
	var names: Array = s["bones"].keys()
	if names.is_empty():
		return
	var pick: String = names[rng.randi() % names.size()]
	var b = _bone(s, pick)
	if b != null and not _is_severed_name(s, pick):
		_spin(b, _rv(rng, 2.2 * maxf(k, 0.15)))
		_kick(b, _rv(rng, 0.8 * maxf(k, 0.15)))


static func _is_severed_name(s: Dictionary, bone: String) -> bool:
	for g in (s["sev"] as Array):
		var arr: Array = ARM_L if g == 2 else ARM_R if g == 3 else LEG_L if g == 4 else LEG_R if g == 5 else []
		if bone in arr or (g == 1 and bone == "head"):
			return true
	return false


## head lift: a short upward kick on the head, torso nudged down; the head then drops under gravity
static func _tick_head(s: Dictionary, delta: float, k: float, vit: float) -> void:
	s["head_t"] = float(s["head_t"]) - delta
	if s["head_t"] > 0.0 or _group_gone(s, 1):
		return
	var rng: RandomNumberGenerator = s["rng"]
	s["head_t"] = rng.randf_range(2.5, 6.0) / maxf(0.4, vit + 0.2)
	var head = _bone(s, "head")
	if head != null and k > 0.1:
		_kick(head, Vector3(rng.randf_range(-0.3, 0.3), 1.6 * k, rng.randf_range(-0.3, 0.3)))
		_kick(_bone(s, "body"), Vector3.DOWN * 0.3 * k)


# ---------------------------------------------------------------- sound (stock sfx only, no new assets)
static func _tick_sound(npc, s: Dictionary, delta: float, vit: float) -> void:
	var snd_host = _bone(s, "body")
	if snd_host == null:
		snd_host = npc
	s["snd_t"] = float(s["snd_t"]) - delta
	if s["snd_t"] > 0.0 or vit < 0.1:
		return
	var rng: RandomNumberGenerator = s["rng"]
	# irregular spacing, longer as the NPC weakens
	var gap: float = rng.randf_range(SQUIRM_SOUND_INTERVAL_MIN, SQUIRM_SOUND_INTERVAL_MAX) / maxf(0.3, vit + 0.15)
	s["snd_t"] = gap
	var sfx = npc.get_node_or_null("/root/Sfx")         # autoload sfx.gd:110 play_at(id, parent, volume_db, pitch, max_distance)
	if sfx == null:
		return
	var which: StringName = SCREAMS[rng.randi() % SCREAMS.size()]
	var r: float = rng.randf()
	if r < SQUIRM_SCREAM_CHANCE * vit:
		sfx.play_at(which, snd_host, rng.randf_range(-6.0, -4.0), rng.randf_range(1.05, 1.18), 30.0)    # rare real scream
	elif r < 0.55:
		sfx.play_at(which, snd_host, rng.randf_range(-16.0, -12.0), rng.randf_range(1.4, 1.7), 18.0)   # high thin gasp/whimper
	else:
		sfx.play_at(which, snd_host, rng.randf_range(-15.0, -10.0), rng.randf_range(0.6, 0.78), 18.0)  # low groan
	if rng.randf() < 0.3:                                # body thump on the ground
		sfx.play_at(&"melee_hit", snd_host, rng.randf_range(-24.0, -20.0), rng.randf_range(0.5, 0.7), 10.0)


# ---------------------------------------------------------------- blood (BloodDecals / BloodBurst static calls, as world_runtime.gd:1296,1333)
static func _tick_blood(npc, s: Dictionary, delta: float, vit: float) -> void:
	var rng: RandomNumberGenerator = s["rng"]
	s["blood_t"] = float(s["blood_t"]) - delta
	s["smear_t"] = float(s["smear_t"]) - delta
	var body = _bone(s, "body")
	if body == null:
		return
	var smear: bool = s["smear_t"] > 0.0 and (body as PhysicalBone3D).linear_velocity.length() > 0.15
	if s["blood_t"] > 0.0 and not smear:
		return
	if smear:
		s["smear_t"] = -1.0
		s["blood_t"] = maxf(float(s["blood_t"]), 0.4)
	else:
		s["blood_t"] = rng.randf_range(1.5, 3.5) / maxf(0.4, vit + 0.3)    # slow trickle
	if int(s["decals"]) >= SQUIRM_BLOOD_MAX_DECALS:
		return
	var hip: Vector3 = (body as PhysicalBone3D).global_position
	var at: Vector3 = hip
	if smear:
		at -= (s["heading"] as Vector3) * rng.randf_range(0.2, 0.5)         # behind the crawling body
	var space = (npc as Node3D).get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(at + Vector3.UP * 0.6, at + Vector3.DOWN * 1.6, 1 | 16)  # BLOOD_MASK world_runtime.gd:1301
	var hit: Dictionary = space.intersect_ray(q)
	if hit.is_empty():
		return
	var host: Node = (npc as Node).get_tree().current_scene
	if host == null:
		return
	var size: float = rng.randf_range(0.35, 0.55) if smear else rng.randf_range(0.18, 0.32)
	BloodDecals.splat(host, hit["position"] as Vector3, hit["normal"] as Vector3, size, rng.randi())
	s["decals"] = int(s["decals"]) + 1
	if not smear and rng.randf() < 0.12 and not _group_gone(s, 1):          # blood cough from the head
		var head = _bone(s, "head")
		if head != null:
			BloodBurst.burst(host, (head as PhysicalBone3D).global_position, Vector3.UP * 0.6 + (s["heading"] as Vector3) * 0.4)
