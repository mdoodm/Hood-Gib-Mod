extends Node
## HOOD gore mod: extra blood + dismemberment. Client-side, visual only.
##
## No @rpc, no gameplay state written. Each peer that runs the mod watches the
## replicated state (health, hit-react, ragdoll) and spawns local effects. Peers
## without the mod see normal behaviour.
##
## F12        toggle on/off
## Shift+F12  cycle gore level (0 off, 1 blood only, 2 +dismember, 3 +gibs)
##
## Uninstall: remove the Gore= line from override.cfg.

const TAG := "[Gore] "

# ------------------------------------------------------------------ flags
var ENABLED := true
var GORE_LEVEL := 3            # 0 off, 1 blood only, 2 dismemberment, 3 + gibs on explosions
var BLOOD_PLUS := true         # hit spray, stump gushers, bigger decal pool, floor pools
var DISMEMBER := true          # needs GORE_LEVEL >= 2
var MODE := "partition"        # "partition" (clean mesh cut) or "scale" (scale-to-zero fallback)
var FAST_PIECE_SHAPE := true    # flying piece collision from its points (no convex decomposition, no extra mesh); head = sphere, limbs = raw-points hull.
                                # The decomposition cost ~50 ms on the kill frame. false = the old create_convex_shape(true, true)
var FAST_STATE_LOOKUP := true   # owner -> state index for dbg_state_for (10 Hz scan); a stale or wrong entry is rejected by the owner check, then the old scan runs
var _sev_stages := {}
var _by_owner := {}             # owner instance id -> tracked cv instance id (FAST_STATE_LOOKUP)
var GIB_ON_EXPLOSION := true   # needs GORE_LEVEL >= 3
# ---- when dismemberment happens (weapon rules)
var PISTOL_HEADSHOTS_NEEDED := 2   # consecutive pistol headshots on one victim that take the head off (requested default 3; a 50 hp NPC dies on the 2nd pistol hit, so 3 can only trigger on tougher victims)
var PISTOL_STREAK_RESET_MS := 3000 # streak resets if no further headshot lands within this time
var SHOTGUN_MAX_DIST := 6.0        # one shotgun blast within this shooter->victim distance dismembers
var LEGACY_RANDOM_RULES := false   # old random chances for any weapon (rifle, melee, light kills)
var SEVER_ALIVE := true        # a heavy limb hit can take the limb off a living NPC
var ALIVE_CHANCE := 0.30       # chance per qualifying heavy limb hit
var ALIVE_MIN_DMG := 25.0      # damage within the window needed for a living sever
var REACT_ENFORCE_MS := 20000  # after a living sever, keep ending brawls / forcing panic for this long (later pellets re-trigger react_to_attack)
var LEG_DOWN_SEC := 12.0       # a lost leg keeps the NPC on the ground this long per knock
var REACT_HOST := true         # host only: severed NPC drops guard weapon, panics, legs make it fall (uses the game's own methods, no RPC of ours)
var SCREAM := true             # local scream (game's npc_scream sfx) on sever
var DEBUG := false   # writes user://mods/gore_log.txt (flushed). Set false for release.

var CHANCE_LIGHT := 0.35       # light kill: chance to sever the limb nearest the hit
var CHANCE_HEAD_HEAVY := 0.35  # heavy kill: chance of decapitation
var CHANCE_MELEE_ANY := 0.30
var HEAVY_DMG := 40.0          # damage inside the window that counts as a heavy kill (NPCs have ~50 hp, damage is clamped at remaining hp)
var HEAVY_WINDOW_MS := 120
var HIT_TO_DEATH_MS := 500     # a death with no hit this recent is not shot (drowning, vehicle)
var EXPLOSION_RADIUS := 3.5
var MAX_LIMBS := 24
var MAX_DECALS := 96
var DECAL_LIFE := 240.0
var LIMB_LIFE := 45.0
var CULL_DIST := 40.0
var POOL_SCALE := 2.5          # multiplier for the corpse blood pool (user: pools were too small)
var SPRAY_POOL := 8

# ------------------------------------------------------------------ constants
const GROUPS := ["torso", "head", "armL", "armR", "legL", "legR"]
const BONE_GROUP := {
	"body": 0, "head": 1,
	"upperarm.l": 2, "lowerarm.l": 2, "hand.l": 2,
	"upperarm.r": 3, "lowerarm.r": 3, "hand.r": 3,
	"upperleg.l": 4, "lowerleg.l": 4, "foot.l": 4,
	"upperleg.r": 5, "lowerleg.r": 5, "foot.r": 5,
}
const GROUP_ROOT := {1: "head", 2: "upperarm.l", 3: "upperarm.r", 4: "upperleg.l", 5: "upperleg.r"}
const GROUP_RADIUS := {1: 0.07, 2: 0.05, 3: 0.05, 4: 0.08, 5: 0.08}
const INSTANCE_UNIFORMS := ["look_skin", "look_hair", "look_shirt", "look_jeans", "look_boots",
	"look_eyes", "look_face", "look_eye_open", "look_eye_lid", "look_tuck", "look_anim"]
const SURFACE_KEEP_FLAGS := Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS | (7 << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (7 << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT) | (7 << Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT) | (7 << Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT)
const LAYER_LIMB := 256
const MASK_LIMB := 1 | 16

# ------------------------------------------------------------------ state
var _tracked: Dictionary = {}          # cv instance id -> state Dictionary
var _explosions: Array = []            # [{pos, t}]
var _cache: Dictionary = {}            # mesh instance id -> classification
var _limbs: Array = []                 # live RigidBody3D limbs
var _decals: Array = []                # live Decal (FIFO)
var _spray_pool: Array = []
var _spray_live := 0
var _textures: Array = []
var _decal_mask := 1
var _tick_t := 0.0
var _queue: Array = []
var _shots: Array = []
var MAX_STUMPS := 12
var _stump_count := 0
var _headless := false
var _stats := {"sprays": 0, "decals": 0, "severs": 0, "limbs": 0, "partition_ms": 0.0, "resets": 0, "errors": 0}
var _cap_mat: StandardMaterial3D
var _spray_mesh: BoxMesh
var _spray_mat: StandardMaterial3D
var _spray_ramp: Gradient
var _gush_mesh: BoxMesh


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = 1000
	_headless = DisplayServer.get_name() == "headless"
	var bi = load("res://scripts/world/interior/building_interior.gd") if ResourceLoader.exists("res://scripts/world/interior/building_interior.gd") else null
	if bi != null:
		var cm: Dictionary = bi.get_script_constant_map()
		_decal_mask = 1 | int(cm.get("INTERIOR_MASK", 0))
	_make_assets()
	get_tree().node_added.connect(_on_node_added)
	_scan(get_tree().root)
	_log("loaded. F12 toggle, Shift+F12 level. level=%d mode=%s" % [GORE_LEVEL, MODE])


var _logf: FileAccess

func _log(a) -> void:
	if DEBUG:
		print(TAG, a)
		if _logf == null:
			_logf = FileAccess.open("user://mods/gore_log.txt", FileAccess.WRITE)
		if _logf != null:
			_logf.store_line(str(a))
			_logf.flush()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F12:
		if event.shift_pressed:
			GORE_LEVEL = (GORE_LEVEL + 1) % 4
			_log("gore level %d" % GORE_LEVEL)
		else:
			ENABLED = not ENABLED
			_log("enabled %s" % ENABLED)


# ------------------------------------------------------------------ discovery
func _scan(n: Node) -> void:
	for c in n.find_children("*", "Node3D", true, false):
		_consider(c)


func _on_node_added(n: Node) -> void:
	_consider(n)


func _consider(n: Node) -> void:
	var s = n.get_script()
	if s == null:
		return
	var p: String = s.resource_path
	if p.ends_with("character_visual.gd"):
		_track(n)
	elif p.ends_with("projectile.gd"):
		_note_projectile(n)
	elif p.ends_with("explosion.gd"):
		var e := n as Node3D
		if e != null:
			# global_position is only valid once inside the tree; node_added fires after add
			_explosions.append({"node": e, "t": Time.get_ticks_msec(), "pos": e.global_position if e.is_inside_tree() else Vector3.ZERO})
			call_deferred("_fix_explosion", e)


func _note_projectile(n: Node) -> void:
	# exists on every peer: lets clients (no _last_knock / _last_hit_from) tell pistol from shotgun and find the impact point
	var style = n.get("style")
	if style == null:
		return
	var rec := {"style": String(style), "t": Time.get_ticks_msec(), "end": -1, "impact": Vector3.ZERO}
	_shots.append(rec)
	while _shots.size() > 64:
		_shots.pop_front()
	n.tree_exiting.connect(func():
		rec["end"] = Time.get_ticks_msec()
		if n is Node3D and (n as Node3D).is_inside_tree():
			rec["impact"] = (n as Node3D).global_position
	)


func _recent_shot(victim_pos: Vector3, now: int) -> Dictionary:
	var best := {}
	var bd := 2.5
	for r in _shots:
		if int(r["end"]) < 0 or now - int(r["end"]) > 400:
			continue
		var d := (r["impact"] as Vector3).distance_to(victim_pos + Vector3.UP * 0.9)
		if d < bd:
			bd = d
			best = r
	return best


func _fix_explosion(e: Node3D) -> void:
	for x in _explosions:
		if x["node"] == e and is_instance_valid(e) and e.is_inside_tree():
			x["pos"] = e.global_position


func _track(cv: Node) -> void:
	var id := cv.get_instance_id()
	if _tracked.has(id):
		return
	var owner_node = null
	var p1 = cv.get_parent()
	if p1 != null:
		owner_node = p1.get_parent()
	_tracked[id] = {
		"cv": cv, "owner": owner_node, "hp": NAN, "hit_msec": -1, "dead": false, "done": false,
		"pending": false, "death_t": 0, "hits": [], "last_hit_t": -100000, "last_bone": -1,
		"last_push": Vector3.ZERO, "orig": {}, "mesh_ref": null, "extras": [], "limbs": [],
		"ragdoll_saved": [], "hidden": [], "tweens": [], "sev": [], "assigned": {}, "rag": false, "react_until": 0, "react_t": 0, "knock_t": 0, "react_group": 0, "streak": 0, "streak_max": 0, "streak_t": -100000,
	}


func _forget(id: int) -> void:
	_tracked.erase(id)


# ------------------------------------------------------------------ main loop
func _process(dt: float) -> void:
	if not ENABLED or GORE_LEVEL <= 0 or _headless:
		return
	_tick_t += dt
	var now := Time.get_ticks_msec()
	if not _queue.is_empty():
		var job: Array = _queue.pop_front()
		if is_instance_valid(job[1]) and (job[1] as Node).is_inside_tree():
			sever(job[0], job[1], job[2])
	for id in _tracked.keys():
		var st: Dictionary = _tracked[id]
		var cv = st["cv"]
		if not is_instance_valid(cv):
			_free_state(st)
			_forget(id)
			continue
		if not cv.is_inside_tree():
			continue
		_update(st, cv, now)
	# explosions: expire
	for i in range(_explosions.size() - 1, -1, -1):
		if now - int(_explosions[i]["t"]) > 4000:
			_explosions.remove_at(i)


func _owner_hp(st: Dictionary) -> float:
	var o = st["owner"]
	if o == null or not is_instance_valid(o):
		return NAN
	var h = o.get("health")
	return float(h) if h != null else NAN


func _owner_dead(st: Dictionary, hp: float) -> bool:
	var o = st["owner"]
	if o != null and is_instance_valid(o) and o.has_method("is_dead"):
		return bool(o.call("is_dead"))
	return not is_nan(hp) and hp <= 0.0


func _update(st: Dictionary, cv: Node, now: int) -> void:
	var hp := _owner_hp(st)
	if is_nan(hp):
		return
	# rig swap (set_model_path): our stored meshes are gone
	var cur_mesh = cv.get("mesh")
	if st["mesh_ref"] == null:
		st["mesh_ref"] = cur_mesh
	elif st["mesh_ref"] != cur_mesh and not st["orig"].is_empty():
		_free_state(st)
		st["mesh_ref"] = cur_mesh
	if is_nan(st["hp"]):
		st["hp"] = hp
		st["hit_msec"] = int(cv.get("_hit_start_msec")) if cv.get("_hit_start_msec") != null else -1
		if _owner_dead(st, hp):
			st["dead"] = true
			st["done"] = true
		return
	var rag_now: bool = cv.has_method("is_ragdolling") and bool(cv.call("is_ragdolling"))
	if rag_now and not st["rag"] and not st["sev"].is_empty():
		var sk2: Skeleton3D = cv.get("skeleton")
		if sk2 != null:
			for g2 in st["sev"]:
				_detach_ragdoll_bones(st, sk2, g2)   # limb lost while alive, now knocked down
	st["rag"] = rag_now
	var dead_now := _owner_dead(st, hp)
	# reset: was dead (and gored or not), now alive again
	if st["dead"] and not dead_now:
		_reset(st, cv)
		st["hp"] = hp
		return
	var hit_ms = cv.get("_hit_start_msec")
	var hit_changed: bool = hit_ms != null and int(hit_ms) != st["hit_msec"]
	var dealt: float = st["hp"] - hp
	if dealt > 0.001 or hit_changed:
		if hit_changed:
			st["hit_msec"] = int(hit_ms)
		_on_hit(st, cv, maxf(dealt, 0.0), now)
	st["hp"] = hp
	if REACT_HOST and not dead_now and now < int(st["react_until"]):
		_enforce_react(st, cv, now)
	if dead_now and not st["dead"]:
		st["dead"] = true
		st["done"] = false
		st["pending"] = true
		st["death_t"] = now
	if st["pending"]:
		var rag = cv.has_method("is_ragdolling") and cv.call("is_ragdolling")
		if rag or now - int(st["death_t"]) > 700:
			st["pending"] = false
			_on_death(st, cv, now)


# ------------------------------------------------------------------ events
func _hit_bone_world(st: Dictionary, cv: Node) -> Vector3:
	var sk: Skeleton3D = cv.get("skeleton")
	var b := int(cv.get("_hit_bone")) if cv.get("_hit_bone") != null else -1
	if sk != null and b >= 0 and b < sk.get_bone_count():
		st["last_bone"] = b
		return _bone_world(cv, sk, b).origin
	var o = st["owner"]
	if o is Node3D:
		return (o as Node3D).global_position + Vector3.UP * 1.15
	return (cv as Node3D).global_position + Vector3.UP * 1.1


func _push_dir(st: Dictionary, cv: Node) -> Vector3:
	# recover the horizontal shot direction from the hit-react axis (axis = UP x push)
	var sk: Skeleton3D = cv.get("skeleton")
	var b := int(cv.get("_hit_bone")) if cv.get("_hit_bone") != null else -1
	var ax = cv.get("_hit_axis")
	if sk != null and b >= 0 and b < sk.get_bone_count() and ax is Vector3:
		var bb := _bone_world(cv, sk, b).basis.orthonormalized()
		var world_axis: Vector3 = bb * (ax as Vector3)
		var push := world_axis.cross(Vector3.UP)
		if push.length_squared() > 0.001:
			push = push.normalized()
			st["last_push"] = push
			return push
	if (st["last_push"] as Vector3).length_squared() > 0.1:
		return st["last_push"]
	return -(cv as Node3D).global_basis.z


func _on_hit(st: Dictionary, cv: Node, dealt: float, now: int) -> void:
	st["last_hit_t"] = now
	var hits: Array = st["hits"]
	hits.append([now, dealt])
	while hits.size() > 0 and now - int(hits[0][0]) > 1500:
		hits.pop_front()
	var at := _hit_bone_world(st, cv)
	var dir := _push_dir(st, cv)
	var fresh = cv.get("_hit_bone")
	var head_hit := _is_head_hit(st, cv, fresh)
	var w := _weapon(st, dealt)
	st["last_weapon"] = w
	st["last_dist"] = _shooter_dist(st, cv)
	if w == "pistol":
		if head_hit:
			if now - int(st["streak_t"]) > PISTOL_STREAK_RESET_MS:
				st["streak"] = 0
				st["streak_max"] = 0
			st["streak"] = int(st["streak"]) + 1
			st["streak_max"] = maxi(int(st["streak_max"]), int(st["streak"]))
			st["streak_t"] = now
		else:
			st["streak"] = 0   # streak_max survives so a body shot that finishes the victim still counts
	if DEBUG:
		var sk1: Skeleton3D = cv.get("skeleton")
		var bn := "-"
		if sk1 != null and fresh != null and int(fresh) >= 0 and int(fresh) < sk1.get_bone_count():
			bn = sk1.get_bone_name(int(fresh))
		var kbv = st["owner"].get("_last_knock") if st["owner"] != null else null
		_log("hit %s dealt=%.0f kb=%s weapon=%s bone=%s head=%s streak=%d/%d dist=%.1f impact_y=%.2f head_y=%.2f head_horiz=%.2f hp=%.0f" % [str(st["owner"].name), dealt, str(kbv), w, bn, head_hit, int(st["streak"]), int(st["streak_max"]), float(st["last_dist"]), float(st.get("dbg_impact_y", -1)), float(st.get("dbg_head_y", -1)), float(st.get("dbg_horiz", -1)), _owner_hp(st)])
	_maybe_sever_alive(st, cv, at, now)
	if BLOOD_PLUS and _near_camera(cv, at):
		var heavy := _window_dmg(st, now) >= HEAVY_DMG * 0.6
		_spray(cv, at, dir, 2 if heavy else 1)


var HEAD_BELOW := 0.15     # impact counts as a headshot if at most this far below the head bone origin (m, unscaled), or above it
var HEAD_RADIUS := 0.45    # ... and within this horizontal distance of the head

func _is_head_hit(st: Dictionary, cv: Node, fresh) -> bool:
	var o = st["owner"]
	var sk: Skeleton3D = cv.get("skeleton")
	var impact = o.get("_last_hit_from") if o != null else null   # host only: bullet impact point
	if not (impact is Vector3) and o is Node3D:
		var rs := _recent_shot((o as Node3D).global_position, Time.get_ticks_msec())   # clients: end point of the Projectile
		if not rs.is_empty():
			impact = rs["impact"]
	var hb := sk.find_bone("head") if sk != null else -1
	if impact is Vector3 and hb >= 0 and st.get("last_weapon_kind", "") != "melee":
		var head: Vector3 = _bone_world(cv, sk, hb).origin
		var sc: float = (cv as Node3D).global_basis.get_scale().x
		var horiz := Vector2((impact as Vector3).x - head.x, (impact as Vector3).z - head.z).length()
		st["dbg_impact_y"] = (impact as Vector3).y - (cv as Node3D).global_position.y
		st["dbg_head_y"] = head.y - (cv as Node3D).global_position.y
		st["dbg_horiz"] = horiz
		return (impact as Vector3).y >= head.y - HEAD_BELOW * sc and horiz <= HEAD_RADIUS * sc
	return fresh != null and int(fresh) == 1


func _weapon(st: Dictionary, dealt: float) -> String:
	var o = st["owner"]
	var kb = o.get("_last_knock") if o != null else null
	if kb != null and (typeof(kb) == TYPE_FLOAT or typeof(kb) == TYPE_INT):
		var k := float(kb)
		if absf(k - 7.5) < 0.2: return "shotgun"
		if absf(k - 3.0) < 0.2: return "pistol"
		if absf(k - 2.5) < 0.2: return "rifle"
		if k >= 15.0: return "explosive"
		return "melee"
	var vp := Vector3.ZERO
	if o is Node3D:
		vp = (o as Node3D).global_position
	var rs := _recent_shot(vp, Time.get_ticks_msec())
	if not rs.is_empty():
		var sty: String = rs["style"]
		if sty == "shotgun" or sty == "pistol" or sty == "rifle":
			return sty                         # clients: style of the Projectile that just ended next to the victim
	if dealt >= 48.0: return "shotgun"      # last resort: damage heuristic (25 per pellet, several in one frame)
	if dealt >= 38.0 and dealt <= 46.0: return "pistol"
	return "other"


func _shooter_dist(st: Dictionary, cv: Node) -> float:
	var best := INF
	var o = st["owner"]
	var v: Vector3 = (cv as Node3D).global_position
	for p in get_tree().get_nodes_in_group(&"player"):
		if p != o and p is Node3D:
			best = minf(best, (p as Node3D).global_position.distance_to(v))
	return best


func _maybe_sever_alive(st: Dictionary, cv: Node, at: Vector3, now: int) -> void:
	if not (SEVER_ALIVE and DISMEMBER and GORE_LEVEL >= 2) or st["dead"]:
		return
	if DEBUG and st.get("last_weapon", "") == "shotgun":
		_log("alive-sever check %s dist=%.1f hp=%.0f protected=%s" % [str(st["owner"].name), float(st.get("last_dist", INF)), _owner_hp(st), str(st["owner"].has_method("is_protected_npc") and st["owner"].call("is_protected_npc"))])
	var o = st["owner"]
	if o == null or not is_instance_valid(o) or not o.has_method("_start_panic"):
		return   # NPCs only
	if _owner_hp(st) <= 0.0 or (o.has_method("is_protected_npc") and o.call("is_protected_npc")):
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = str(o.name).hash() + int(st["hits"].size()) * 7919 + st["sev"].size()
	var g := _bone_group(cv, int(st["last_bone"]))
	var shotgun_close: bool = st.get("last_weapon", "") == "shotgun" and float(st.get("last_dist", INF)) <= SHOTGUN_MAX_DIST
	if shotgun_close:
		if g < 2:
			g = 2 + rng.randi() % 4   # body/head hit: take a limb
	else:
		if not LEGACY_RANDOM_RULES:
			return
		if g < 2 or _window_dmg(st, now) < ALIVE_MIN_DMG or rng.randf() >= ALIVE_CHANCE:
			return
	if g in st["sev"]:
		return
	if sever(st, cv, [g]):
		_react(st, cv, g, at)


func _react(st: Dictionary, cv: Node, g: int, at: Vector3) -> void:
	var o = st["owner"]
	if not REACT_HOST or o == null or not is_instance_valid(o):
		return
	if multiplayer.multiplayer_peer != null and not multiplayer.is_server():
		_log("react skipped: not host")
		return
	st["react_until"] = Time.get_ticks_msec() + REACT_ENFORCE_MS
	st["react_group"] = g
	st["react_pos"] = at
	if o.has_method("_end_brawl"):
		o.call("_end_brawl")
	if o.has_method("guard_arm"):
		o.call("guard_arm", false)
	var may_panic: bool = not o.has_method("can_panic") or bool(o.call("can_panic"))
	if may_panic and o.has_method("_start_panic"):
		o.call("_start_panic", at, &"gun")
	elif not may_panic:
		_log("react: can_panic() false for %s, no forced panic" % str(o.name))
	if g >= 4 and o.has_method("apply_prop_knock"):
		st["knock_t"] = Time.get_ticks_msec()
		o.call("apply_prop_knock", Vector3(0, 1.5, 0) + _push_dir(st, cv) * 2.0, at, LEG_DOWN_SEC)
	_log("react host: group=%d state=%s brawl=%s" % [g, str(o.get("_state")), str(o.get("_brawl_peer"))])


func _enforce_react(st: Dictionary, cv: Node, now: int) -> void:
	# later pellets / shots call react_to_attack again and put the NPC back into a brawl: undo that
	var o = st["owner"]
	if o == null or not is_instance_valid(o) or now - int(st["react_t"]) < 120:
		return
	if multiplayer.multiplayer_peer != null and not multiplayer.is_server():
		return
	st["react_t"] = now
	if o.get("_ragdolling") == true:
		return
	var brawl = o.get("_brawl_peer")
	if brawl != null and int(brawl) != 0 and o.has_method("_end_brawl"):
		o.call("_end_brawl")
		_log("enforce: brawl ended on %s" % str(o.name))
	if int(st["react_group"]) >= 4 and now - int(st["knock_t"]) > 1500 and o.has_method("apply_prop_knock"):
		st["knock_t"] = now
		o.call("apply_prop_knock", Vector3(0, 1.0, 0), st.get("react_pos", (o as Node3D).global_position), LEG_DOWN_SEC)
		_log("enforce: leg-less %s knocked down again" % str(o.name))
		return
	var state = o.get("_state")
	if state != null and int(state) != 3 and o.has_method("_start_panic") and int(st["react_group"]) < 4 and (not o.has_method("can_panic") or bool(o.call("can_panic"))):
		o.call("_start_panic", st.get("react_pos", (o as Node3D).global_position), &"gun")
		_log("enforce: panic restored on %s (state was %d)" % [str(o.name), int(state)])


func _scream(o) -> void:
	if not SCREAM or o == null or not is_instance_valid(o) or not (o is Node3D):
		return
	var sfx = get_node_or_null("/root/Sfx")
	if sfx != null and sfx.has_method("play_at"):
		sfx.call("play_at", [&"npc_scream_1", &"npc_scream_2"][randi() % 2], o, -3.0, randf_range(0.9, 1.1), 40.0)


func _window_dmg(st: Dictionary, now: int) -> float:
	var s := 0.0
	for h in st["hits"]:
		if now - int(h[0]) <= HEAVY_WINDOW_MS + 200:
			s += float(h[1])
	return s


func _near_camera(cv: Node, at: Vector3) -> bool:
	var cam: Camera3D = cv.get_viewport().get_camera_3d() if cv.get_viewport() != null else null
	if cam == null:
		return true
	return cam.global_position.distance_to(at) <= CULL_DIST


func _on_death(st: Dictionary, cv: Node, now: int) -> void:
	if st["done"]:
		return
	st["done"] = true
	var sk0: Skeleton3D = cv.get("skeleton")
	if sk0 != null:
		for g0 in st["sev"]:
			_detach_ragdoll_bones(st, sk0, g0)   # limbs lost while alive: their physical bones must not collide
	var groups: Array = _decide(st, cv, now) if (DISMEMBER and GORE_LEVEL >= 2) else []
	if DEBUG:
		_log("death %s groups=%s weapon=%s streak=%d/%d dist=%.1f window_dmg=%.0f hits=%d since_hit=%d ms sev=%s" % [
			str(st["owner"].name) if st["owner"] != null else "?", str(groups), str(st.get("last_weapon", "")),
			int(st["streak"]), int(st["streak_max"]), float(st.get("last_dist", INF)),
			_window_dmg(st, now), st["hits"].size(), now - int(st["last_hit_t"]), str(st["sev"])])
	if not groups.is_empty():
		if _near_camera(cv, (cv as Node3D).global_position):
			_queue.append([st, cv, groups])   # one partition per frame so mass deaths do not hitch
		elif DEBUG:
			_log("sever skipped (beyond cull distance)")
	if BLOOD_PLUS and GORE_LEVEL >= 1:
		_floor_pool(st, cv, 1.5 if not groups.is_empty() else 0.9)


func _bone_group(cv: Node, bone: int) -> int:
	var sk: Skeleton3D = cv.get("skeleton")
	if sk == null or bone < 0 or bone >= sk.get_bone_count():
		return -1
	return int(BONE_GROUP.get(sk.get_bone_name(bone), -1))


func _decide(st: Dictionary, cv: Node, now: int) -> Array:
	var o = st["owner"]
	var seed_v: int = str(o.name).hash() if o != null else 1
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	var sk: Skeleton3D = cv.get("skeleton")
	var hips := (cv as Node3D).global_position
	if sk != null:
		var bi := sk.find_bone("body")
		if bi >= 0:
			hips = _bone_world(cv, sk, bi).origin
	if GIB_ON_EXPLOSION and GORE_LEVEL >= 3:
		for e in _explosions:
			var epos: Vector3 = e["pos"]
			if is_instance_valid(e["node"]) and (e["node"] as Node).is_inside_tree():
				epos = (e["node"] as Node3D).global_position
			if now - int(e["t"]) < 1500 and epos.distance_to(hips) <= EXPLOSION_RADIUS:
				return [1, 2, 3, 4, 5]
	var since := now - int(st["last_hit_t"])
	if since > HIT_TO_DEATH_MS:
		return []
	if not LEGACY_RANDOM_RULES:
		var w: String = st.get("last_weapon", "")
		var hg := _bone_group(cv, int(st["last_bone"]))
		if w == "shotgun" and float(st.get("last_dist", INF)) <= SHOTGUN_MAX_DIST:
			if rng.randf() < CHANCE_HEAD_HEAVY:
				return [1]
			var a0: int = hg if hg > 0 else 2 + rng.randi() % 4
			var out0 := [a0]
			var b0: int = 2 + rng.randi() % 4
			if b0 != a0 and rng.randf() < 0.6:
				out0.append(b0)
			return out0
		if w == "pistol" and (int(st["streak"]) >= PISTOL_HEADSHOTS_NEEDED or (int(st["streak_max"]) >= PISTOL_HEADSHOTS_NEEDED and now - int(st["streak_t"]) <= PISTOL_STREAK_RESET_MS)):
			return [1]
		return []
	var window := _window_dmg(st, now)
	var nhits: int = st["hits"].size()
	var hit_group := _bone_group(cv, int(st["last_bone"]))
	var limbs := [1, 2, 3, 4, 5]
	if window >= HEAVY_DMG or nhits >= 3:
		if rng.randf() < CHANCE_HEAD_HEAVY:
			return [1]
		var a: int = hit_group if hit_group > 0 else limbs[rng.randi() % 5]
		var out := [a]
		var b: int = limbs[rng.randi() % 5]
		if b != a and rng.randf() < 0.6:
			out.append(b)
		return out
	# light kill (pistol / rifle / melee)
	if hit_group > 0:
		if rng.randf() < CHANCE_LIGHT:
			return [hit_group]
		return []
	if rng.randf() < CHANCE_MELEE_ANY:
		return [limbs[rng.randi() % 5]]
	return []


# ------------------------------------------------------------------ blood: assets
func _make_assets() -> void:
	_spray_mesh = BoxMesh.new()
	_spray_mesh.size = Vector3(0.04, 0.04, 0.04)
	_gush_mesh = BoxMesh.new()
	_gush_mesh.size = Vector3(0.035, 0.035, 0.035)
	_spray_mat = StandardMaterial3D.new()
	_spray_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_spray_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_spray_mat.vertex_color_use_as_albedo = true
	_spray_mat.disable_fog = true
	_spray_mat.albedo_color = Color(0.7, 0.05, 0.06)
	_spray_ramp = Gradient.new()
	_spray_ramp.offsets = PackedFloat32Array([0.0, 0.55, 1.0])
	_spray_ramp.colors = PackedColorArray([Color(0.82, 0.06, 0.08, 1), Color(0.42, 0.03, 0.04, 1), Color(0.18, 0.02, 0.02, 1)])
	_cap_mat = StandardMaterial3D.new()
	_cap_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_cap_mat.albedo_color = Color(0.45, 0.03, 0.04)
	_cap_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_cap_mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	# decal textures (same look as the game's: 24 px procedural splats, upscaled nearest)
	for v in 8:
		var rng := RandomNumberGenerator.new()
		rng.seed = 4217 * (v + 1)
		var px := 32
		var img := Image.create_empty(px, px, false, Image.FORMAT_RGBA8)
		img.fill(Color(0, 0, 0, 0))
		var mid := Vector2(px, px) * 0.5
		_blob(img, rng, mid, rng.randf_range(6.0, 9.0), px)
		for i in rng.randi_range(4, 8):
			_blob(img, rng, mid + Vector2.from_angle(rng.randf() * TAU) * rng.randf_range(4.0, 10.0), rng.randf_range(1.8, 4.0), px)
		for i in rng.randi_range(6, 12):
			var at := mid + Vector2.from_angle(rng.randf() * TAU) * rng.randf_range(9.0, 14.0)
			var pi := Vector2i(at.round())
			if pi.x >= 0 and pi.y >= 0 and pi.x < px and pi.y < px:
				img.set_pixelv(pi, Color(0.3, 0.02, 0.03, 0.95))
		img.resize(px * 4, px * 4, Image.INTERPOLATE_NEAREST)
		_textures.append(ImageTexture.create_from_image(img))


func _blob(img: Image, rng: RandomNumberGenerator, c: Vector2, r: float, px: int) -> void:
	var ri := int(ceil(r)) + 1
	for y in range(-ri, ri + 1):
		for x in range(-ri, ri + 1):
			var p := Vector2i(int(c.x) + x, int(c.y) + y)
			if p.x < 0 or p.y < 0 or p.x >= px or p.y >= px:
				continue
			var d := Vector2(x, y).length() + rng.randf_range(-0.7, 0.7)
			if d <= r:
				var dark := lerpf(0.0, 0.35, clampf(d / r, 0.0, 1.0)) + rng.randf_range(0.0, 0.1)
				img.set_pixelv(p, Color(0.5 - dark * 0.6, 0.02, 0.03, 0.96).lerp(Color(0.22, 0.01, 0.02, 0.96), dark))


func _fx_host(cv: Node) -> Node:
	var wr = load("res://scripts/world/world_runtime.gd") if ResourceLoader.exists("res://scripts/world/world_runtime.gd") else null
	var cur = wr.get("current") if wr != null else null
	if cur != null and is_instance_valid(cur) and cur.get("local_fx") != null:
		return cur.get("local_fx")
	return cv.get_tree().current_scene


# ------------------------------------------------------------------ blood: spray / decals
func _make_particles(amount: int, life: float, mesh: Mesh) -> CPUParticles3D:
	var fx := CPUParticles3D.new()
	fx.name = "GoreSpray"
	fx.amount = amount
	fx.lifetime = life
	fx.one_shot = true
	fx.explosiveness = 0.9
	fx.randomness = 0.6
	fx.local_coords = false
	fx.emitting = false
	fx.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	fx.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	fx.mesh = mesh
	fx.material_override = _spray_mat
	fx.direction = Vector3(0, 0, -1)
	fx.spread = 32.0
	fx.initial_velocity_min = 1.5
	fx.initial_velocity_max = 5.0
	fx.gravity = Vector3(0, -9.8, 0)
	fx.scale_amount_min = 0.5
	fx.scale_amount_max = 1.4
	fx.color_ramp = _spray_ramp
	return fx


func _spray(cv: Node, at: Vector3, dir: Vector3, heavy: int) -> void:
	if _spray_live >= SPRAY_POOL:
		return
	var host := _fx_host(cv)
	if host == null or not host.is_inside_tree():
		return
	var fx: CPUParticles3D = null
	while not _spray_pool.is_empty() and fx == null:
		var c = _spray_pool.pop_back()
		if is_instance_valid(c):
			fx = c
	if fx == null:
		fx = _make_particles(26, 0.6, _spray_mesh)
	if fx.get_parent() != host:
		if fx.get_parent() != null:
			fx.get_parent().remove_child(fx)
		host.add_child(fx)
	fx.amount = 26 if heavy < 2 else 48
	var d := dir.normalized() if dir.length_squared() > 0.001 else Vector3.FORWARD
	var up := Vector3.UP if absf(d.dot(Vector3.UP)) < 0.9 else Vector3.FORWARD
	fx.global_position = at
	fx.look_at(at + d, up)
	_spray_live += 1
	_stats["sprays"] += 1
	fx.restart()
	fx.emitting = true
	get_tree().create_timer(fx.lifetime + 0.1).timeout.connect(_spray_done.bind(fx), CONNECT_ONE_SHOT)


func _spray_done(fx) -> void:
	_spray_live = maxi(0, _spray_live - 1)
	if is_instance_valid(fx):
		fx.emitting = false
		_spray_pool.append(fx)


func _decal(host: Node, at: Vector3, normal: Vector3, size: float, tex_idx: int, grow: float = 0.0) -> Decal:
	if not is_instance_valid(host) or not host.is_inside_tree() or _textures.is_empty():
		return null
	var d: Decal
	_decals = _decals.filter(func(x): return is_instance_valid(x))
	if _decals.size() >= MAX_DECALS:
		d = _decals.pop_front()
		var t = d.get_meta(&"gtw") if d.has_meta(&"gtw") else null
		if t is Tween and (t as Tween).is_valid():
			(t as Tween).kill()
	else:
		d = Decal.new()
		d.name = "GoreDecal"
		d.cull_mask = _decal_mask
		d.upper_fade = 0.25
		d.lower_fade = 0.25
		d.normal_fade = 0.35
		d.distance_fade_enabled = true
		d.distance_fade_begin = 32.0
		d.distance_fade_length = 8.0
	if d.get_parent() != host:
		if d.get_parent() != null:
			d.get_parent().remove_child(d)
		host.add_child(d)
	d.texture_albedo = _textures[tex_idx % _textures.size()]
	d.modulate = Color(1, 1, 1, 0.92)
	var y := normal.normalized() if normal.length_squared() > 0.001 else Vector3.UP
	var ref := Vector3.FORWARD if absf(y.dot(Vector3.FORWARD)) < 0.9 else Vector3.RIGHT
	var x := ref.cross(y).normalized()
	var z := x.cross(y)
	d.global_transform = Transform3D(Basis(x, y, z).rotated(y, float(tex_idx) * 1.7), at)
	d.visible = true
	_decals.append(d)
	_stats["decals"] += 1
	var tw := d.create_tween()
	d.set_meta(&"gtw", tw)
	if grow > 0.0:
		d.size = Vector3(size * 0.25, 0.5, size * 0.25)
		tw.tween_property(d, "size", Vector3(size, 0.5, size), grow).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	else:
		d.size = Vector3(size, 0.5, size)
	tw.tween_interval(DECAL_LIFE)
	tw.tween_property(d, "modulate:a", 0.0, 15.0)
	tw.tween_callback(d.hide)
	return d


func _ray_down(cv: Node, from: Vector3, depth: float = 3.0) -> Dictionary:
	var w: World3D = (cv as Node3D).get_world_3d()
	if w == null:
		return {}
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * depth, MASK_LIMB)
	return w.direct_space_state.intersect_ray(q)


func _hips(cv: Node) -> Vector3:
	var sk: Skeleton3D = cv.get("skeleton")
	if sk != null:
		var bi := sk.find_bone("body")
		if bi >= 0:
			return _bone_world(cv, sk, bi).origin
	return (cv as Node3D).global_position + Vector3.UP * 0.6


func _floor_pool(st: Dictionary, cv: Node, size: float) -> void:
	# pool grows under the corpse once it has settled a little
	var host := _fx_host(cv)
	var seed_v: int = absi(str(st["owner"].name).hash()) if st["owner"] != null else 3
	get_tree().create_timer(0.9).timeout.connect(_floor_pool_do.bind(cv, size, seed_v))


func _floor_pool_do(cv, size: float, seed_v: int) -> void:
	if not is_instance_valid(cv) or not cv.is_inside_tree():
		return
	var host := _fx_host(cv)
	var h := _hips(cv)
	var hit := _ray_down(cv, h + Vector3.UP * 0.4, 3.0)
	if hit.is_empty():
		return
	var base: Vector3 = hit["position"] + (hit["normal"] as Vector3) * 0.02
	_decal(host, base, hit["normal"], size * POOL_SCALE, seed_v, 5.0)
	_decal(host, base + (hit["normal"] as Vector3) * 0.005, hit["normal"], size * POOL_SCALE * 0.7, seed_v + 3, 7.0)
	_decal(host, base + (hit["normal"] as Vector3) * 0.01, hit["normal"], size * POOL_SCALE * 0.45, seed_v + 5, 9.0)
	for i in 3:
		var off := Vector3(randf_range(-0.7, 0.7), 0, randf_range(-0.7, 0.7))
		var h2 := _ray_down(cv, h + off + Vector3.UP * 0.4, 3.0)
		if not h2.is_empty():
			_decal(host, h2["position"], h2["normal"], randf_range(0.3, 0.7), seed_v + i + 1, 1.5)


# ------------------------------------------------------------------ dismemberment
func _skel_meshes(cv: Node) -> Array:
	var out := []
	var sk: Skeleton3D = cv.get("skeleton")
	if sk == null:
		return out
	for c in sk.find_children("*", "MeshInstance3D", true, false):
		var mi := c as MeshInstance3D
		if mi == null or String(mi.name) == "FocusOutline" or not (mi.mesh is ArrayMesh):
			continue
		if mi.skin == null and mi.get_skin() == null:
			continue
		out.append(mi)
	return out


func _classify(mi: MeshInstance3D) -> Dictionary:
	var am: ArrayMesh = mi.mesh
	var key := am.get_instance_id()
	if _cache.has(key):
		return _cache[key]
	var skin: Skin = mi.skin if mi.skin != null else mi.get_skin()
	var bind_group := PackedInt32Array()
	for k in skin.get_bind_count():
		bind_group.append(int(BONE_GROUP.get(String(skin.get_bind_name(k)), 0)))
	var surfs := []
	for i in am.get_surface_count():
		var arrays := am.surface_get_arrays(i)
		var fmt := am.surface_get_format(i)
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		var bones = arrays[Mesh.ARRAY_BONES]
		var weights = arrays[Mesh.ARRAY_WEIGHTS]
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if bones == null or weights == null or idx == null or verts == null:
			return {"surfs": [], "skin": skin, "bad": true}
		var per := 8 if (fmt & Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS) != 0 else 4
		var vg := PackedInt32Array()
		vg.resize(verts.size())
		for v in verts.size():
			var best := 0.0
			var bk := 0
			for j in per:
				var w: float = weights[v * per + j]
				if w > best:
					best = w
					bk = bones[v * per + j]
			vg[v] = bind_group[bk] if bk < bind_group.size() else 0
		var tg := PackedInt32Array()
		var ntri := idx.size() / 3
		tg.resize(ntri)
		for t in ntri:
			var g0 := vg[idx[t * 3]]
			var g1 := vg[idx[t * 3 + 1]]
			var g2 := vg[idx[t * 3 + 2]]
			tg[t] = g0 if (g0 == g1 or g0 == g2) else (g1 if g1 == g2 else g0)
		surfs.append({"arrays": arrays, "fmt": fmt, "prim": am.surface_get_primitive_type(i), "tri_group": tg, "per": per,
			"mat": am.surface_get_material(i)})
	var res := {"surfs": surfs, "skin": skin}
	_cache[key] = res
	return res


# index split of one classified surface for a set of groups: [keep indices, {group: indices}], cached on the surface
# (the per-triangle loop is the slow part of a sever: dbg_warm() runs it ahead of time, one mesh per frame)
func _split(s: Dictionary, todo: Array) -> Array:
	var key := str(todo)
	var cache: Dictionary = s.get("split", {})
	if cache.has(key):
		return cache[key]
	var idx: PackedInt32Array = s["arrays"][Mesh.ARRAY_INDEX]
	var tg: PackedInt32Array = s["tri_group"]
	var nt := tg.size()
	var keep := PackedInt32Array()
	keep.resize(nt * 3)
	var nk := 0
	var take := {}
	var nts := {}
	for g in todo:
		var a := PackedInt32Array()
		a.resize(nt * 3)
		take[g] = a
		nts[g] = 0
	for t in nt:
		var g := tg[t]
		if nts.has(g):
			var n: int = nts[g]
			var arr: PackedInt32Array = take[g]
			arr[n] = idx[t * 3]
			arr[n + 1] = idx[t * 3 + 1]
			arr[n + 2] = idx[t * 3 + 2]
			take[g] = arr
			nts[g] = n + 3
		else:
			keep[nk] = idx[t * 3]
			keep[nk + 1] = idx[t * 3 + 1]
			keep[nk + 2] = idx[t * 3 + 2]
			nk += 3
	keep.resize(nk)
	for g in todo:
		var a2: PackedInt32Array = take[g]
		a2.resize(int(nts[g]))
		take[g] = a2
	var res := [keep, take]
	cache[key] = res
	s["split"] = cache
	return res


## Pre-compute the classification and the index split for these groups on a character's meshes, one mesh per frame,
## so a later sever of the same groups does no per-triangle work (exec calls this when a victim is knocked down).
func dbg_warm(owner_node: Node, groups: Array) -> void:
	var cv = owner_node.get("character") if owner_node != null else null
	if cv == null or MODE == "scale":
		return
	for mi in _skel_meshes(cv):
		if not is_instance_valid(mi):
			return
		var t0 := Time.get_ticks_usec()
		var cl := _classify(mi)
		if not cl.get("bad", false):
			for s in cl["surfs"]:
				_split(s, groups)
		_log("warm %s: %.1f ms" % [str(mi.name), (Time.get_ticks_usec() - t0) / 1000.0])
		await get_tree().process_frame


func _skin_mats(cv: Node, mi: MeshInstance3D, sk: Skeleton3D, skin: Skin) -> Array:
	var m := []
	for k in skin.get_bind_count():
		var bi := sk.find_bone(String(skin.get_bind_name(k)))
		if bi < 0:
			m.append(Transform3D.IDENTITY)
		else:
			m.append(_bone_world(cv, sk, bi) * skin.get_bind_pose(k))
	return m


## Cut the given groups (indices into GROUPS) off the character. Returns true on success.
func sever(st: Dictionary, cv: Node, groups: Array) -> bool:
	var sk: Skeleton3D = cv.get("skeleton")
	if sk == null:
		return false
	var t0 := Time.get_ticks_usec()
	var todo := []
	for g in groups:
		if not (g in st["sev"]):
			todo.append(g)
	if todo.is_empty():
		return false
	if MODE == "scale":
		_sever_scale(st, cv, sk, todo)
		st["sev"].append_array(todo)
		_stats["severs"] += todo.size()
		return true
	var host := _fx_host(cv)
	var pieces := {}   # group -> Array of {mesh arrays..., mat, mi}
	var builds := []   # [mi, original mesh, rebuilt mesh]; nothing is assigned until every mesh built cleanly
	var failed := false
	for mi in _skel_meshes(cv):
		var cl := _classify(mi)
		if cl.get("bad", false):
			continue
		var am: ArrayMesh = mi.mesh
		if am.get_blend_shape_count() > 0:
			failed = true
			_log("sever fallback: mesh %s has blend shapes" % str(am.resource_name))
			break
		var skin: Skin = cl["skin"]
		var mats := _skin_mats(cv, mi, sk, skin)
		var new_mesh := ArrayMesh.new()
		for i in cl["surfs"].size():
			var s: Dictionary = cl["surfs"][i]
			var arrays: Array = (s["arrays"] as Array).duplicate()
			var sp: Array = _split(s, todo)
			var keep: PackedInt32Array = sp[0]
			var take: Dictionary = sp[1]
			if keep.is_empty():
				keep = PackedInt32Array([0, 0, 0])
			arrays[Mesh.ARRAY_INDEX] = keep
			# keep the 8-weight flag and the custom-array formats (face data on head/hair surfaces is
			# returned as float arrays and must be declared again or the rebuild is rejected)
			var flags: int = int(s["fmt"]) & SURFACE_KEEP_FLAGS
			var before := new_mesh.get_surface_count()
			new_mesh.add_surface_from_arrays(int(s["prim"]), arrays, [], {}, flags)
			if new_mesh.get_surface_count() != before + 1:
				failed = true
				_stats["errors"] += 1
				_log("sever FAILED: mesh=%s surface=%d/%d fmt=%d flags=%d" % [str(am.resource_name), i, cl["surfs"].size(), int(s["fmt"]), flags])
				break
			if s["mat"] != null:
				new_mesh.surface_set_material(before, s["mat"])
			for g in todo:
				var tri: PackedInt32Array = take[g]
				if tri.is_empty():
					continue
				if not pieces.has(g):
					pieces[g] = []
				pieces[g].append({"mi": mi, "surf": s, "tris": tri, "mats": mats, "src_i": i})
		if failed:
			break
		new_mesh.custom_aabb = am.get_aabb()
		builds.append([mi, am, new_mesh])
	if failed or builds.is_empty():
		# never leave the victim half-built: original meshes untouched, collapse the bones instead
		pieces.clear()
		_sever_scale(st, cv, sk, todo)
		st["sev"].append_array(todo)
		_stats["severs"] += todo.size()
		_scream(st["owner"])
		_log("severed %s with scale fallback" % str(todo))
		return true
	_sev_stages = {"mesh_ms": (Time.get_ticks_usec() - t0) / 1000.0}
	var t1 := Time.get_ticks_usec()
	for b in builds:
		var bmi: MeshInstance3D = b[0]
		if not st["orig"].has(bmi):
			st["orig"][bmi] = b[1]
		st["assigned"][bmi] = b[2]
		bmi.mesh = b[2]
	st["mesh_ref"] = cv.get("mesh")
	# hide worn props on the head bone if the head went
	if 1 in todo:
		for c in sk.get_children():
			if c is BoneAttachment3D and (c as BoneAttachment3D).bone_name == "head" and c.visible:
				c.visible = false
				st["hidden"].append(c)
	# ragdoll bones of lost limbs stop colliding
	for g in todo:
		_detach_ragdoll_bones(st, sk, g)
	_sev_stages["assign_ms"] = (Time.get_ticks_usec() - t1) / 1000.0
	var t2 := Time.get_ticks_usec()
	var push := _push_dir(st, cv)
	for g in todo:
		_make_stump_and_limb(st, cv, sk, host, g, pieces.get(g, []), push)
	_sev_stages["piece_ms"] = (Time.get_ticks_usec() - t2) / 1000.0
	_stats["sev_stages"] = _sev_stages.duplicate()
	st["sev"].append_array(todo)
	_stats["severs"] += todo.size()
	_scream(st["owner"])
	_stats["partition_ms"] = (Time.get_ticks_usec() - t0) / 1000.0
	_log("severed %s in %.1f ms" % [str(todo), _stats["partition_ms"]])
	return true


func _detach_ragdoll_bones(st: Dictionary, sk: Skeleton3D, g: int) -> void:
	var sim = sk.get_node_or_null("Ragdoll")
	if sim == null:
		return
	for c in sim.get_children():
		var pb := c as PhysicalBone3D
		if pb == null:
			continue
		var bn := String(pb.bone_name) if String(pb.bone_name) != "" else String(pb.name).trim_prefix("Phys_").replace("_", ".")
		if int(BONE_GROUP.get(bn, -1)) != g:
			continue
		var seen := false
		for rec in st["ragdoll_saved"]:
			if rec[0] == pb:
				seen = true
		if seen:
			continue
		st["ragdoll_saved"].append([pb, pb.collision_layer, pb.collision_mask, pb.joint_type])
		pb.collision_layer = 0
		pb.collision_mask = 0


func _phys_bone(sk: Skeleton3D, bone_name: String):
	var sim = sk.get_node_or_null("Ragdoll")
	if sim == null:
		return null
	for c in sim.get_children():
		var pb := c as PhysicalBone3D
		if pb != null and String(pb.bone_name) == bone_name:
			return pb
	return null


## World transform of a bone. While the character is a ragdoll the physical bodies are the truth
## (the skeleton pose can lag or be stale), so read those; otherwise the skeleton pose.
func _bone_world(cv: Node, sk: Skeleton3D, bone_idx: int) -> Transform3D:
	var rag: bool = cv != null and cv.has_method("is_ragdolling") and bool(cv.call("is_ragdolling"))
	if rag:
		var pb = _phys_bone(sk, sk.get_bone_name(bone_idx))
		if pb != null and is_instance_valid(pb):
			return (pb as PhysicalBone3D).global_transform * (pb as PhysicalBone3D).body_offset.affine_inverse()
	return sk.global_transform * sk.get_bone_global_pose(bone_idx)


func _group_joint(cv: Node, sk: Skeleton3D, g: int) -> Vector3:
	var bi := sk.find_bone(String(GROUP_ROOT[g]))
	if bi < 0:
		return (sk.global_transform * Transform3D.IDENTITY).origin
	return _bone_world(cv, sk, bi).origin


func _make_stump_and_limb(st: Dictionary, cv: Node, sk: Skeleton3D, host: Node, g: int, parts: Array, push: Vector3) -> void:
	var joint := _group_joint(cv, sk, g)
	# limb centroid direction (world) = outward from the stump
	var cen := Vector3.ZERO
	var cnt := 0
	for p in parts:
		var arr: Array = p["surf"]["arrays"]
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var tris: PackedInt32Array = p["tris"]
		var mats: Array = p["mats"]
		var bones = arr[Mesh.ARRAY_BONES]
		var weights = arr[Mesh.ARRAY_WEIGHTS]
		var per: int = p["surf"]["per"]
		for k in range(0, tris.size(), 3):
			var vi := tris[k]
			var wp := Vector3.ZERO
			for j in per:
				var w: float = weights[vi * per + j]
				if w > 0.0:
					wp += w * ((mats[bones[vi * per + j]] as Transform3D) * verts[vi])
			cen += wp
			cnt += 1
	var outward := Vector3.UP
	if cnt > 0:
		outward = (cen / cnt - joint)
		if outward.length_squared() < 0.0001:
			outward = Vector3.DOWN if g >= 4 else Vector3.UP
		outward = outward.normalized()
	if g == 1:
		outward = Vector3.UP if outward.y < 0.2 else outward
	var radius: float = GROUP_RADIUS[g] * (cv as Node3D).global_basis.get_scale().x
	# ---- stump (on the body skeleton, follows the ragdoll)
	var tst := Time.get_ticks_usec()
	_make_stump(st, sk, g, joint, outward, radius)
	_sev_stages["stump_fx_ms"] = (Time.get_ticks_usec() - tst) / 1000.0
	# ---- the flying piece
	_log("piece g=%d parts=%d outward=%s" % [g, parts.size(), str(outward)])
	if parts.is_empty():
		return
	if not is_instance_valid(host):
		return
	_limb_prune()
	var rb := RigidBody3D.new()
	rb.name = "GoreLimb"
	rb.mass = 5.0
	rb.linear_damp = 0.3
	rb.angular_damp = 0.6
	rb.collision_layer = LAYER_LIMB
	rb.collision_mask = MASK_LIMB
	rb.continuous_cd = true
	rb.contact_monitor = true
	rb.max_contacts_reported = 2
	var shape_mesh := ArrayMesh.new()
	var hull_pts := PackedVector3Array()
	for p in parts:
		var s: Dictionary = p["surf"]
		var arr: Array = s["arrays"]
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var norms = arr[Mesh.ARRAY_NORMAL]
		var uvs = arr[Mesh.ARRAY_TEX_UV]
		var bones = arr[Mesh.ARRAY_BONES]
		var weights = arr[Mesh.ARRAY_WEIGHTS]
		var per: int = s["per"]
		var mats: Array = p["mats"]
		var tris: PackedInt32Array = p["tris"]
		var remap := {}
		var nv := PackedVector3Array()
		var nn := PackedVector3Array()
		var nu := PackedVector2Array()
		var ni := PackedInt32Array()
		for vi in tris:
			if not remap.has(vi):
				remap[vi] = nv.size()
				var wp := Vector3.ZERO
				var wn := Vector3.ZERO
				for j in per:
					var w: float = weights[vi * per + j]
					if w > 0.0:
						var m: Transform3D = mats[bones[vi * per + j]]
						wp += w * (m * verts[vi])
						if norms != null and norms.size() > vi:
							wn += w * (m.basis * (norms[vi] as Vector3))
				nv.append(wp - joint)
				nn.append(wn.normalized() if wn.length_squared() > 0.0001 else Vector3.UP)
				if uvs != null and uvs.size() > vi:
					nu.append(uvs[vi])
				else:
					nu.append(Vector2.ZERO)
			ni.append(remap[vi])
		var parr := []
		parr.resize(Mesh.ARRAY_MAX)
		parr[Mesh.ARRAY_VERTEX] = nv
		parr[Mesh.ARRAY_NORMAL] = nn
		parr[Mesh.ARRAY_TEX_UV] = nu
		parr[Mesh.ARRAY_INDEX] = ni
		var pm := ArrayMesh.new()
		pm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, parr)
		var mi: MeshInstance3D = p["mi"]
		var mat = null
		if int(p["src_i"]) < mi.get_surface_override_material_count():
			mat = mi.get_surface_override_material(p["src_i"])
		if mat == null:
			mat = s["mat"]
		pm.surface_set_material(0, mat)
		var pmi := MeshInstance3D.new()
		pmi.mesh = pm
		for u in INSTANCE_UNIFORMS:
			var val = mi.get_instance_shader_parameter(u)
			if val != null:
				pmi.set_instance_shader_parameter(u, val)
		rb.add_child(pmi)
		if FAST_PIECE_SHAPE:
			hull_pts.append_array(nv)
		else:
			shape_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, parr)
	# cap disc on the piece, facing the body
	rb.add_child(_cap_mesh(radius, -outward, Vector3.ZERO))
	var cs := CollisionShape3D.new()
	var tsh := Time.get_ticks_usec()
	var shape: Shape3D = null
	if FAST_PIECE_SHAPE:
		if hull_pts.size() >= 4 and g == 1:
			var bb := AABB(hull_pts[0], Vector3.ZERO)
			for q in hull_pts:
				bb = bb.expand(q)
			var sph := SphereShape3D.new()
			sph.radius = clampf(minf(bb.size.x, minf(bb.size.y, bb.size.z)) * 0.5, 0.06, 0.16)
			cs.position = bb.get_center()
			shape = sph
		elif hull_pts.size() >= 4:
			var cps := ConvexPolygonShape3D.new()
			cps.points = hull_pts
			shape = cps
	else:
		shape = shape_mesh.create_convex_shape(true, true)
	_sev_stages["shape_ms"] = (Time.get_ticks_usec() - tsh) / 1000.0
	if shape == null:
		var sp := SphereShape3D.new()
		sp.radius = maxf(radius, 0.08)
		shape = sp
	cs.shape = shape
	rb.add_child(cs)
	_log("piece built, children=%d shape=%s" % [rb.get_child_count(), str(shape)])
	host.add_child(rb)
	rb.global_position = joint
	var base_v := push * 3.0 + outward * 2.2 + Vector3.UP * 2.5
	rb.linear_velocity = base_v * (0.8 + 0.4 * randf())
	var proot = _phys_bone(sk, String(GROUP_ROOT[g])) if (cv.has_method("is_ragdolling") and bool(cv.call("is_ragdolling"))) else null
	if proot != null and is_instance_valid(proot):
		rb.linear_velocity += (proot as PhysicalBone3D).linear_velocity
		_log("piece g=%d inherits bone velocity %s" % [g, str((proot as PhysicalBone3D).linear_velocity)])
	rb.angular_velocity = Vector3(randf_range(-6, 6), randf_range(-6, 6), randf_range(-6, 6))
	_log("piece added at %s vel=%s" % [str(rb.global_position), str(rb.linear_velocity)])
	_limbs.append(rb)
	st["limbs"].append(rb)
	_stats["limbs"] += 1
	# limb effects: trail + single impact splat
	_attach_gusher(rb, Vector3.ZERO, -outward, 1.5, 14)
	rb.body_entered.connect(_limb_hit.bind(rb, cv, [false]))
	get_tree().create_timer(LIMB_LIFE).timeout.connect(_limb_expire.bind(rb))


func _limb_hit(_b, rb, cv, done: Array) -> void:
	if done[0] or not is_instance_valid(rb) or not is_instance_valid(cv):
		return
	done[0] = true
	var hit := _ray_down(cv, (rb as Node3D).global_position + Vector3.UP * 0.3, 1.2)
	if not hit.is_empty():
		_decal(_fx_host(cv), hit["position"] + (hit["normal"] as Vector3) * 0.02, hit["normal"], randf_range(0.7, 1.1), randi(), 0.4)


func _limb_expire(rb) -> void:
	if not is_instance_valid(rb):
		return
	var tw := (rb as Node).create_tween()
	tw.set_parallel(true)
	for ch in rb.get_children():
		if ch is MeshInstance3D:
			tw.tween_property(ch, "scale", Vector3.ONE * 0.01, 1.5)
	tw.chain().tween_callback(rb.queue_free)


func _limb_prune() -> void:
	_limbs = _limbs.filter(func(x): return is_instance_valid(x))
	while _limbs.size() >= MAX_LIMBS:
		var o = _limbs.pop_front()
		if is_instance_valid(o):
			o.queue_free()


func _cap_mesh(radius: float, normal: Vector3, at: Vector3) -> MeshInstance3D:
	var m := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = radius
	cyl.bottom_radius = radius
	cyl.height = 0.015
	cyl.radial_segments = 8
	cyl.rings = 1
	m.mesh = cyl
	m.material_override = _cap_mat
	m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var y := normal.normalized()
	var ref := Vector3.RIGHT if absf(y.dot(Vector3.RIGHT)) < 0.9 else Vector3.FORWARD
	var x := ref.cross(y).normalized()
	var z := x.cross(y)
	m.transform = Transform3D(Basis(x, y, z), at)
	return m


func _make_stump(st: Dictionary, sk: Skeleton3D, g: int, joint: Vector3, outward: Vector3, radius: float) -> void:
	var bi := sk.find_bone("body")
	if bi < 0:
		return
	var cv = st["cv"]
	var att: Node3D
	var pose_world: Transform3D
	var phys = _phys_bone(sk, "body") if (cv.has_method("is_ragdolling") and bool(cv.call("is_ragdolling"))) else null
	if phys != null and is_instance_valid(phys):
		# ragdoll: parent the stump to the physical body (the truth), not to the skeleton pose
		att = Node3D.new()
		att.name = "GoreStump"
		(phys as Node).add_child(att)
		pose_world = (phys as PhysicalBone3D).global_transform
	else:
		var ba := BoneAttachment3D.new()
		ba.name = "GoreStump"
		ba.bone_name = "body"
		sk.add_child(ba)
		att = ba
		pose_world = _bone_world(cv, sk, bi)
	var inv := pose_world.affine_inverse()
	var local_pos := inv * joint
	var spray_world := _stump_dir(cv, sk, g, joint, outward)
	var local_dir := (inv.basis * outward).normalized()
	var local_spray := (inv.basis * spray_world).normalized()
	if DEBUG:
		var skel_pos: Vector3 = sk.global_transform * sk.get_bone_global_pose(bi).origin
		_log("stump g=%d ragdoll=%s joint=%s body(live)=%s body(skeleton pose)=%s skeleton-vs-live=%.2f m" % [g, str(phys != null), str(joint), str(pose_world.origin), str(skel_pos), skel_pos.distance_to(_bone_world(cv, sk, bi).origin)])
	att.add_child(_cap_mesh(radius, local_dir, local_pos + local_dir * 0.01))
	st["extras"].append(att)
	if BLOOD_PLUS and _stump_count < MAX_STUMPS:
		_stump_count += 1
		get_tree().create_timer(6.0).timeout.connect(func(): _stump_count = maxi(0, _stump_count - 1))
		_attach_gusher(att, local_pos, local_spray, 5.0, 16, true)
		# one-shot burst
		var burst := _make_particles(48, 0.9, _gush_mesh)
		burst.initial_velocity_min = 2.0
		burst.initial_velocity_max = 5.0
		burst.spread = 18.0
		burst.gravity = Vector3(0, -12.0, 0)
		var holder := Node3D.new()
		att.add_child(holder)
		holder.add_child(burst)
		holder.transform = _aim(local_pos, local_spray)
		burst.emitting = true
		for pi in 5:
			get_tree().create_timer(0.45 * (pi + 1)).timeout.connect(_burst_again.bind(burst))
		var cv_ref = st["cv"]
		for i in 6:
			get_tree().create_timer(0.5 + 0.7 * i).timeout.connect(_spatter.bind(cv_ref))


func _burst_again(burst) -> void:
	if is_instance_valid(burst):
		burst.restart()
		burst.emitting = true


func _spatter(cv) -> void:
	if not is_instance_valid(cv) or not cv.is_inside_tree():
		return
	var h := _hips(cv) + Vector3(randf_range(-0.8, 0.8), 0.3, randf_range(-0.8, 0.8))
	var hit := _ray_down(cv, h, 3.0)
	if not hit.is_empty():
		_decal(_fx_host(cv), hit["position"] + (hit["normal"] as Vector3) * 0.02, hit["normal"], randf_range(0.25, 0.6), randi())


func _stump_dir(cv: Node, sk: Skeleton3D, g: int, joint: Vector3, fallback: Vector3) -> Vector3:
	# limb axis (cut bone -> its child bone) blended with away-from-body; gravity does the rest
	var child := {1: "", 2: "lowerarm.l", 3: "lowerarm.r", 4: "lowerleg.l", 5: "lowerleg.r"}
	var axis := fallback
	if g == 1:
		var bi0 := sk.find_bone("body")
		if bi0 >= 0:
			var b0: Vector3 = _bone_world(cv, sk, bi0).origin
			if joint.distance_to(b0) > 0.01:
				axis = (joint - b0).normalized()   # neck axis, body -> head
	var cn: String = child[g]
	if cn != "":
		var ci := sk.find_bone(cn)
		if ci >= 0:
			var co: Vector3 = _bone_world(cv, sk, ci).origin
			if co.distance_to(joint) > 0.01:
				axis = (co - joint).normalized()
	var bi := sk.find_bone("body")
	var away := fallback
	if bi >= 0:
		var hips: Vector3 = _bone_world(cv, sk, bi).origin
		if joint.distance_to(hips) > 0.01:
			away = (joint - hips).normalized()
	return (axis * 0.7 + away * 0.3).normalized()


func _aim(pos: Vector3, dir: Vector3) -> Transform3D:
	# basis whose -Z points along dir (particles emit along -Z)
	var z := -dir.normalized()
	var ref := Vector3.UP if absf(z.dot(Vector3.UP)) < 0.9 else Vector3.RIGHT
	var x := ref.cross(z).normalized()
	var y := z.cross(x)
	return Transform3D(Basis(x, y, z), pos)


func _attach_gusher(parent: Node3D, pos: Vector3, dir: Vector3, seconds: float, rate: int, stump: bool = false) -> void:
	var holder := Node3D.new()
	parent.add_child(holder)
	holder.transform = _aim(pos, dir)
	var fx := _make_particles(rate, 0.7, _gush_mesh)
	fx.one_shot = false
	fx.explosiveness = 0.0
	fx.initial_velocity_min = 1.2 if not stump else 2.0
	fx.initial_velocity_max = 3.0 if not stump else 4.0
	fx.spread = 14.0
	fx.gravity = Vector3(0, -12.0, 0)
	holder.add_child(fx)
	fx.emitting = true
	get_tree().create_timer(seconds).timeout.connect(_stop_emit.bind(fx))


func _stop_emit(fx) -> void:
	if is_instance_valid(fx):
		fx.emitting = false


# ---- scale fallback (mode "scale"): collapse the limb bones, no mesh work
class ScaleMod extends SkeletonModifier3D:
	var bones: Array = []
	func _process_modification() -> void:
		var sk := get_skeleton()
		if sk == null:
			return
		for b in bones:
			sk.set_bone_pose_scale(b, Vector3.ONE * 0.001)


func _sever_scale(st: Dictionary, cv: Node, sk: Skeleton3D, todo: Array) -> void:
	var mod: ScaleMod = st.get("scale_mod")
	if mod == null:
		mod = ScaleMod.new()
		mod.name = "GoreScale"
		sk.add_child(mod)
		st["scale_mod"] = mod
		st["extras"].append(mod)
	for g in todo:
		var bi := sk.find_bone(String(GROUP_ROOT[g]))
		if bi >= 0 and not (bi in mod.bones):
			mod.bones.append(bi)
		_detach_ragdoll_bones(st, sk, g)
		_make_stump(st, sk, g, _group_joint(cv, sk, g), Vector3.UP, GROUP_RADIUS[g])


# ------------------------------------------------------------------ reset / cleanup
func _free_state(st: Dictionary) -> void:
	for mi in st["orig"].keys():
		# only valid if the mesh instance still exists
		pass
	for e in st["extras"]:
		if is_instance_valid(e):
			e.queue_free()
	st["extras"].clear()
	for l in st["limbs"]:
		if is_instance_valid(l):
			l.queue_free()
	st["limbs"].clear()
	st["orig"].clear()
	st["assigned"].clear()
	st["sev"].clear()
	st["ragdoll_saved"].clear()
	st["hidden"].clear()
	st.erase("scale_mod")


func _reset(st: Dictionary, cv: Node) -> void:
	_stats["resets"] += 1
	for mi in st["orig"].keys():
		if is_instance_valid(mi) and (mi as MeshInstance3D).mesh == st["assigned"].get(mi):
			(mi as MeshInstance3D).mesh = st["orig"][mi]
	for rec in st["ragdoll_saved"]:
		var pb = rec[0]
		if is_instance_valid(pb):
			pb.collision_layer = rec[1]
			pb.collision_mask = rec[2]
	for h in st["hidden"]:
		if is_instance_valid(h):
			h.visible = true
	var had: bool = not st["sev"].is_empty()
	_free_state(st)
	st["dead"] = false
	st["done"] = false
	st["pending"] = false
	st["hits"].clear()
	st["react_until"] = 0
	st["streak"] = 0
	st["streak_max"] = 0
	st["mesh_ref"] = cv.get("mesh")
	_log("reset (had_severed=%s)" % had)


func _exit_tree() -> void:
	for id in _tracked.keys():
		var st: Dictionary = _tracked[id]
		if is_instance_valid(st["cv"]):
			for mi in st["orig"].keys():
				if is_instance_valid(mi) and (mi as MeshInstance3D).mesh == st["assigned"].get(mi):
					(mi as MeshInstance3D).mesh = st["orig"][mi]
		_free_state(st)


# ------------------------------------------------------------------ debug entry points (used by the test harness)
func dbg_state_for(owner_node: Node) -> Dictionary:
	if FAST_STATE_LOOKUP and owner_node != null:
		var cid = _by_owner.get(owner_node.get_instance_id())
		if cid != null and _tracked.has(cid) and _tracked[cid]["owner"] == owner_node:
			return _tracked[cid]
	for id in _tracked:
		if _tracked[id]["owner"] == owner_node:
			if owner_node != null:
				_by_owner[owner_node.get_instance_id()] = id
			return _tracked[id]
	return {}


func dbg_sever(owner_node: Node, groups: Array) -> bool:
	var st := dbg_state_for(owner_node)
	if st.is_empty():
		return false
	return sever(st, st["cv"], groups)


func dbg_stats() -> Dictionary:
	return _stats
