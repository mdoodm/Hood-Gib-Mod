extends Node
## HOOD gore mod: extra blood. Client-side, visual only.
##
## No @rpc, no gameplay state written. Each peer that runs the mod watches the
## replicated state (health, hit-react, ragdoll) and spawns local effects on top of
## the game's own blood. Peers without the mod see normal behaviour.
##
## Dismemberment is native since HOOD 0.14.33 (Settings > Dismemberment, GameConfig.dismemberment,
## CharacterVisual.dismember); the mod's own severing was removed. Executions call the native path (hood_exec.gd).
##
## F12        toggle on/off
##
## Uninstall: remove the Gore= line from override.cfg.

const TAG := "[Gore] "

# ------------------------------------------------------------------ flags
var ENABLED := true
var BLOOD_PLUS := true         # hit spray, bigger decal pool, floor pools (adds to the game's BloodBurst / blood_decals)
var FAST_STATE_LOOKUP := true   # owner -> state index for dbg_state_for (10 Hz scan); a stale or wrong entry is rejected by the owner check, then the old scan runs
var _by_owner := {}             # owner instance id -> tracked cv instance id (FAST_STATE_LOOKUP)
var DEBUG := false   # writes user://mods/gore_log.txt (flushed). Set false for release.

var HEAVY_DMG := 40.0          # damage inside the window that counts as a heavy hit (bigger spray)
var HEAVY_WINDOW_MS := 120
var MAX_DECALS := 96
var DECAL_LIFE := 240.0
var CULL_DIST := 40.0
var POOL_SCALE := 2.5          # multiplier for the corpse blood pool (user: pools were too small)
var POOL_CUT_SCALE := 1.6      # pool size factor when the game dismembered the corpse (CharacterVisual.limb_mask() != 0)
var SPRAY_POOL := 8

# ------------------------------------------------------------------ constants
const RAY_MASK := 1 | 16       # floor rays (world + props), same mask the old limb pieces collided with

# ------------------------------------------------------------------ state
var _tracked: Dictionary = {}          # cv instance id -> state Dictionary
var _decals: Array = []                # live Decal (FIFO)
var _spray_pool: Array = []
var _spray_live := 0
var _textures: Array = []
var _decal_mask := 1
var _tick_t := 0.0
var _headless := false
var _stats := {"sprays": 0, "decals": 0, "pools": 0, "resets": 0, "errors": 0}
var _spray_mesh: BoxMesh
var _spray_mat: StandardMaterial3D
var _spray_ramp: Gradient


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
	_log("loaded (extra blood; dismemberment is the game's own setting). F12 toggle.")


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
		"last_push": Vector3.ZERO,
	}


func _forget(id: int) -> void:
	_tracked.erase(id)


# ------------------------------------------------------------------ main loop
func _process(dt: float) -> void:
	if not ENABLED or _headless:
		return
	_tick_t += dt
	var now := Time.get_ticks_msec()
	for id in _tracked.keys():
		var st: Dictionary = _tracked[id]
		var cv = st["cv"]
		if not is_instance_valid(cv):
			_forget(id)
			continue
		if not cv.is_inside_tree():
			continue
		_update(st, cv, now)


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
	if is_nan(st["hp"]):
		st["hp"] = hp
		st["hit_msec"] = int(cv.get("_hit_start_msec")) if cv.get("_hit_start_msec") != null else -1
		if _owner_dead(st, hp):
			st["dead"] = true
			st["done"] = true
		return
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
	if DEBUG:
		var fresh = cv.get("_hit_bone")
		var sk1: Skeleton3D = cv.get("skeleton")
		var bn := "-"
		if sk1 != null and fresh != null and int(fresh) >= 0 and int(fresh) < sk1.get_bone_count():
			bn = sk1.get_bone_name(int(fresh))
		var oname := str(st["owner"].name) if st["owner"] != null and is_instance_valid(st["owner"]) else "?"
		_log("hit %s dealt=%.0f bone=%s hp=%.0f" % [oname, dealt, bn, _owner_hp(st)])
	# the game's WorldRuntime.play_hit_blood already bursts + splats per hit (0.14.33); this spray is extra on top
	if BLOOD_PLUS and _near_camera(cv, at):
		var heavy := _window_dmg(st, now) >= HEAVY_DMG * 0.6
		_spray(cv, at, dir, 2 if heavy else 1)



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
	if DEBUG:
		_log("death %s window_dmg=%.0f hits=%d since_hit=%d ms" % [
			str(st["owner"].name) if st["owner"] != null else "?",
			_window_dmg(st, now), st["hits"].size(), now - int(st["last_hit_t"])])
	if BLOOD_PLUS:
		_floor_pool(st, cv, 0.9)   # the game adds its own pool (npc._bleed_pool -> WorldRuntime.play_blood_pool); this one is extra


## Native dismemberment state of a character (0.14.33+): CharacterVisual.limb_mask() bits (Dismember.HEAD=1, ARM_L=2 ...).
## 0 on older builds, with the game setting off, or for a living NPC (the game only cuts dead bodies).
func _limb_mask(cv: Node) -> int:
	if cv != null and is_instance_valid(cv) and cv.has_method("limb_mask"):
		return int(cv.call("limb_mask"))
	return 0



# ------------------------------------------------------------------ blood: assets
func _make_assets() -> void:
	_spray_mesh = BoxMesh.new()
	_spray_mesh.size = Vector3(0.04, 0.04, 0.04)
	_spray_mat = StandardMaterial3D.new()
	_spray_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_spray_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_spray_mat.vertex_color_use_as_albedo = true
	_spray_mat.disable_fog = true
	_spray_mat.albedo_color = Color(0.7, 0.05, 0.06)
	_spray_ramp = Gradient.new()
	_spray_ramp.offsets = PackedFloat32Array([0.0, 0.55, 1.0])
	_spray_ramp.colors = PackedColorArray([Color(0.82, 0.06, 0.08, 1), Color(0.42, 0.03, 0.04, 1), Color(0.18, 0.02, 0.02, 1)])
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
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * depth, RAY_MASK)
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
	_stats["pools"] += 1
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
	if _limb_mask(cv) != 0:
		size *= POOL_CUT_SCALE   # the game cut this corpse (native dismemberment): bigger pool, as the mod's severs used to get
	var base: Vector3 = hit["position"] + (hit["normal"] as Vector3) * 0.02
	_decal(host, base, hit["normal"], size * POOL_SCALE, seed_v, 5.0)
	_decal(host, base + (hit["normal"] as Vector3) * 0.005, hit["normal"], size * POOL_SCALE * 0.7, seed_v + 3, 7.0)
	_decal(host, base + (hit["normal"] as Vector3) * 0.01, hit["normal"], size * POOL_SCALE * 0.45, seed_v + 5, 9.0)
	for i in 3:
		var off := Vector3(randf_range(-0.7, 0.7), 0, randf_range(-0.7, 0.7))
		var h2 := _ray_down(cv, h + off + Vector3.UP * 0.4, 3.0)
		if not h2.is_empty():
			_decal(host, h2["position"], h2["normal"], randf_range(0.3, 0.7), seed_v + i + 1, 1.5)



# ------------------------------------------------------------------ bones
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



# ------------------------------------------------------------------ reset / cleanup
func _reset(st: Dictionary, cv: Node) -> void:
	# revived / respawned: nothing of ours to undo (the game restores its own limbs via CharacterVisual.restore_limbs)
	_stats["resets"] += 1
	st["dead"] = false
	st["done"] = false
	st["pending"] = false
	st["hits"].clear()
	_log("reset %s" % str(cv.name))



# ------------------------------------------------------------------ debug entry points (used by the test harness and hood_squirm.gd)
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


func dbg_stats() -> Dictionary:
	return _stats
