class_name Gun
extends Node3D
## 枪械系统：Polyfork 木托栓动狙击枪（CC BY 4.0 署名见 assets/models/LICENSES）。
## 模型约定（实测）：全长沿 X 轴——枪口在 +X 端、枪托在 -X 端，原点在枪身底部；
## 视图基变换绕 Y 转 +90° 把 +X 对到视图 -Z（枪栓柄同时落到右侧，符合右手枪栓）。
## v2 用 blaster-d 时误判枪口方向还多加了 PI 翻转，结果枪口对着玩家，已纠正。
## 无独立弹夹节点：换弹动画改驱动枪栓（bolt 节点后拉/复位）代替弹夹脱落。
## 流程：每局从 5 个风景点位随机放一把（悬浮缓转+光柱标记）→ 走近出「拾取」→
## 拾取动画（枪飞向右手掌心锚点，双手切持枪姿势）→ 开火/换弹/检视。
## 持枪时枪体挂在 Hands 的 HandAnchor_R 下的 mount 上；枪的朝向由本类每帧
## 按视图系目标变换回算局部变换，保证枪口恒对准星、动作动画可组合。

signal pickup_completed ## 拾取动画完成（Boss 出场触发）
signal boss_hit(point: Vector3) ## 射线命中 Boss 碰撞体

var _boss_body: CollisionObject3D

func set_boss_body(b: CollisionObject3D) -> void:
	_boss_body = b

const GUN_PATH := "res://assets/models/polyfork/bolt-action-rifle.glb"
const MAG := 12
const PICKUP_DIST := 2.2
const PICKUP_TIME := 0.8
const RELOAD_TIME := 1.6
const INSPECT_TIME := 2.2
const FIRE_INTERVAL := 0.14

enum State { GROUND, PICKUP, HELD }

var _hf: HeightField
var _player: Player
var _hands: Hands
var _hud: HUD

var _state: int = State.GROUND
var _gun_root: Node3D ## 地面态：枪+光柱+光源的载体（主世界）
var _gun_inst: Node3D ## 枪模型实例（拾取后改挂 mount）
var _mag_node: Node3D ## 独立弹夹节点（换弹动画动它；本枪无此节点，改动枪栓）
var _mag_home := Transform3D.IDENTITY
var _bolt_node: Node3D ## 枪栓节点（换弹时后拉）
var _bolt_home := Transform3D.IDENTITY
var _muzzle: Marker3D
var _flash: MeshInstance3D
var _flash_light: OmniLight3D
var _flash_t := 0.0
var _mount: Node3D ## 挂在 HandAnchor_R 上的挂点
var _ground_pos := Vector3.ZERO
var _spin := 0.0

var _pickup_t := 0.0
var _pickup_from := Transform3D.IDENTITY
var _firing := false
var _fire_cd := 0.0
var _ammo := MAG
var _busy_t := -1.0 ## 动作计时（>=0 表示动作进行中）
var _busy_kind := "" ## reload / inspect
var _ammo_restored := false
var _debug_frozen := false

var _snd_shot: AudioStreamPlayer
var _snd_reload: AudioStreamPlayer
var _snd_pickup: AudioStreamPlayer
var _snd_empty: AudioStreamPlayer
var _impact: GPUParticles3D

# ---------------------------------------------------------------- 装配
func setup(hf: HeightField, player: Player, hands: Hands, hud: HUD, rng: RandomNumberGenerator) -> void:
	_hf = hf
	_player = player
	_hands = hands
	_hud = hud
	_build_audio()
	_build_impact()
	_build_ground_gun(rng)
	if _hud:
		_hud.pickup_pressed.connect(start_pickup)
		_hud.fire_down.connect(func() -> void: set_firing(true))
		_hud.fire_up.connect(func() -> void: set_firing(false))
		_hud.reload_pressed.connect(start_reload)
		_hud.inspect_pressed.connect(start_inspect)
		_hud.set_gun_mode(0)
		_hud.set_ammo(_ammo)

func _mk_player(path: String, vol_db: float) -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	p.stream = load(path)
	p.volume_db = vol_db
	add_child(p)
	return p

func _build_audio() -> void:
	_snd_shot = _mk_player("res://audio/gunshot.wav", -7.0)
	_snd_reload = _mk_player("res://audio/reload.wav", -10.0)
	_snd_pickup = _mk_player("res://audio/pickup.wav", -12.0)
	_snd_empty = _mk_player("res://audio/empty.wav", -12.0)

func _build_impact() -> void:
	_impact = GPUParticles3D.new()
	_impact.amount = 14
	_impact.one_shot = true
	_impact.explosiveness = 0.9
	_impact.lifetime = 0.45
	var pm := ParticleProcessMaterial.new()
	pm.direction = Vector3(0, 1, 0)
	pm.spread = 42.0
	pm.initial_velocity_min = 1.2
	pm.initial_velocity_max = 2.8
	pm.gravity = Vector3(0, -6.5, 0)
	pm.scale_min = 0.012
	pm.scale_max = 0.03
	pm.color = Color(0.95, 0.85, 0.6)
	_impact.process_material = pm
	var quad := QuadMesh.new()
	quad.size = Vector2(0.03, 0.03)
	var qm := StandardMaterial3D.new()
	qm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	qm.albedo_color = Color(1.0, 0.9, 0.65)
	qm.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	quad.material = qm
	_impact.draw_pass_1 = quad
	_impact.emitting = false
	add_child(_impact)

func _gun_spot_candidates() -> Array[Vector3]:
	var cands: Array[Vector3] = []
	var lake := HeightField.LAKE_CENTER
	var spawn := HeightField.SPAWN_POS
	var to_spawn := (spawn - lake).normalized()
	cands.append(_on_ground(lake + to_spawn * 50.0)) # 湖畔沙滩
	cands.append(_on_ground(spawn + Vector2(17, 13))) # 出生点旁花坡
	var mid := spawn + (lake - spawn) * 0.45
	var perp := Vector2(-(lake - spawn).y, (lake - spawn).x).normalized()
	cands.append(_on_ground(mid + perp * 15.0)) # 谷地中段
	cands.append(_on_ground(Vector2(-125, 25))) # 林间
	cands.append(_on_ground(Vector2(115, -85))) # 山坡观景点
	return cands

func _on_ground(p: Vector2) -> Vector3:
	return Vector3(p.x, _hf.height_at(p.x, p.y), p.y)

func _pick_spot(rng: RandomNumberGenerator) -> Vector3:
	var valid: Array[Vector3] = []
	for c in _gun_spot_candidates():
		if c.y > 0.6 and c.y < 40.0 and _hf.slope_at(c.x, c.z) <= 0.35:
			valid.append(c)
	if valid.is_empty():
		return _gun_spot_candidates()[0]
	return valid[rng.randi() % valid.size()]

## 枪身配色：Polyfork 模型自带命名材质与顶点色（木托原木色 + 枪管黑），原样保留不覆盖。
func _apply_gun_tint(_root: Node) -> void:
	pass

func _collect_mesh_instances(root: Node) -> Array:
	var out: Array = []
	if root is MeshInstance3D:
		out.append(root)
	for c in root.get_children():
		out.append_array(_collect_mesh_instances(c))
	return out

func _build_ground_gun(rng: RandomNumberGenerator) -> void:
	_ground_pos = _pick_spot(rng)
	_gun_root = Node3D.new()
	_gun_root.name = "GunGround"
	_gun_root.position = _ground_pos
	add_child(_gun_root)
	var ps := load(GUN_PATH) as PackedScene
	_gun_inst = ps.instantiate()
	_gun_inst.name = "BoltRifle"
	_gun_inst.position = Vector3(0, 0.62, 0)
	_gun_inst.rotation.y = 0.7
	_gun_root.add_child(_gun_inst)
	_apply_gun_tint(_gun_inst)
	_mag_node = _find_node(_gun_inst, "magazine")
	if _mag_node:
		_mag_home = _mag_node.transform
	_bolt_node = _find_node(_gun_inst, "bolt")
	if _bolt_node:
		_bolt_home = _bolt_node.transform
	_build_muzzle_flash()
	# 柔光柱标记
	var pillar := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.30
	cyl.bottom_radius = 0.42
	cyl.height = 26.0
	cyl.radial_segments = 20
	pillar.mesh = cyl
	var pm := StandardMaterial3D.new()
	pm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	pm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	pm.albedo_color = Color(1.0, 0.84, 0.45, 0.10)
	pm.cull_mode = BaseMaterial3D.CULL_DISABLED
	pillar.material_override = pm
	pillar.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	pillar.position = Vector3(0, 13.0, 0)
	_gun_root.add_child(pillar)
	var ring := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 0.52
	torus.outer_radius = 0.62
	ring.mesh = torus
	var rm := StandardMaterial3D.new()
	rm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	rm.albedo_color = Color(1.0, 0.85, 0.45, 0.85)
	rm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ring.material_override = rm
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ring.position = Vector3(0, 0.06, 0)
	_gun_root.add_child(ring)
	var glow := OmniLight3D.new()
	glow.light_color = Color(1.0, 0.82, 0.45)
	glow.light_energy = 0.7
	glow.omni_range = 5.0
	glow.position = Vector3(0, 0.8, 0)
	_gun_root.add_child(glow)

func _build_muzzle_flash() -> void:
	_muzzle = Marker3D.new()
	_muzzle.name = "Muzzle"
	_muzzle.position = Vector3(0.56, 0.13, 0) # 枪口（模型 +X 端枪管尖，管线高约 0.13）
	_gun_inst.add_child(_muzzle)
	_flash = MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = Vector2(0.30, 0.30)
	_flash.mesh = quad
	var fm := StandardMaterial3D.new()
	fm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	fm.albedo_color = Color(1.0, 0.85, 0.45, 0.95)
	fm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	fm.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	fm.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	fm.cull_mode = BaseMaterial3D.CULL_DISABLED
	quad.material = fm
	_flash.material_override = fm
	_flash.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_flash.visible = false
	_muzzle.add_child(_flash)
	_flash_light = OmniLight3D.new()
	_flash_light.light_color = Color(1.0, 0.8, 0.45)
	_flash_light.light_energy = 0.0
	_flash_light.omni_range = 7.0
	_muzzle.add_child(_flash_light)

func _find_node(root: Node, target: String) -> Node3D:
	if root.name == target:
		return root as Node3D
	for c in root.get_children():
		var r := _find_node(c, target)
		if r:
			return r
	return null

# ---------------------------------------------------------------- 拾取
func start_pickup() -> void:
	if _state != State.GROUND or _player == null:
		return
	if _player.global_position.distance_to(_ground_pos) > PICKUP_DIST + 0.6:
		return
	_state = State.PICKUP
	_pickup_t = 0.0
	_pickup_from = _gun_inst.global_transform
	_player.locked = true
	_hands.set_holding(true)
	_snd_pickup.play()
	if _hud:
		_hud.set_gun_mode(0)
	# 光柱/光环/地面光源留下（变空标记点），淡化处理：直接隐藏
	for c in _gun_root.get_children():
		if c != _gun_inst:
			(c as Node3D).visible = false
	_mount = Node3D.new()
	_mount.name = "GunMount"
	_hands.attach_item(Hands.Side.RIGHT, _mount)

## 持枪视图缩放：栓动步枪全长 1.10m，缩到约 0.55m 摆到眼前
const VIEW_SCALE := 0.5
## 左手支撑点（枪局部坐标）：前护木下方（+X 为枪口方向，枪身底面 y≈0）——离握把够远，双手分得开
const SUPPORT_LOCAL := Vector3(0.28, -0.01, 0)

## 视图系里枪的目标变换：握把对右掌心；基旋转绕 Y +90° 把模型 +X（枪口）对到视图 -Z
func _desired_view_xf(extra_rot: Vector3, extra_off: Vector3) -> Transform3D:
	var anchor := _hands.get_anchor(Hands.Side.RIGHT)
	var base := Transform3D(Basis.from_euler(Vector3(0, PI / 2.0, 0)).scaled(Vector3.ONE * VIEW_SCALE), Vector3(0, 0.05, -0.13))
	var rot := Transform3D(Basis.from_euler(extra_rot), Vector3.ZERO)
	var pivot := Transform3D(Basis.IDENTITY, Vector3(0, 0, -0.03))
	var xf := Transform3D(Basis.IDENTITY, anchor.global_position + extra_off) * pivot * rot * pivot.affine_inverse() * base
	return xf

func _apply_pickup() -> void:
	var e := _ease_in_out(clampf(_pickup_t, 0.0, 1.0))
	var target_view := _desired_view_xf(Vector3.ZERO, Vector3.ZERO)
	var target_world := _player.camera.global_transform * target_view
	var pos := _pickup_from.origin.lerp(target_world.origin, e)
	var qa := _pickup_from.basis.get_rotation_quaternion()
	var qb := target_world.basis.get_rotation_quaternion()
	var basis := Basis(qa.slerp(qb, e)).scaled(Vector3.ONE * lerpf(1.0, VIEW_SCALE, e))
	_gun_inst.global_transform = Transform3D(basis, pos)

func _finish_pickup() -> void:
	_state = State.HELD
	_player.locked = false
	# 枪实例改挂 mount，之后每帧按视图目标回算局部变换
	_gun_inst.get_parent().remove_child(_gun_inst)
	_mount.add_child(_gun_inst)
	_gun_inst.transform = Transform3D.IDENTITY
	if _hud:
		_hud.set_gun_mode(2)
		_hud.set_ammo(_ammo)
	pickup_completed.emit()

# ---------------------------------------------------------------- 开火
func set_firing(b: bool) -> void:
	_firing = b
	if b:
		_fire_cd = 0.0

func _shoot() -> void:
	if _ammo <= 0:
		_snd_empty.play()
		start_reload()
		return
	_ammo -= 1
	if _hud:
		_hud.set_ammo(_ammo)
	_snd_shot.play()
	_hands.apply_recoil(0.55)
	_flash.visible = true
	_flash.rotation.z = randf() * TAU
	var fs := randf_range(0.8, 1.25)
	_flash.scale = Vector3(fs, fs, fs)
	_flash_light.light_energy = 2.2
	_flash_t = 0.05
	# 射线：主相机准星方向
	var cam := _player.camera
	var from := cam.global_position
	var to := from - cam.global_transform.basis.z * 140.0
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.exclude = [_player.get_rid()]
	var space := get_world_3d().direct_space_state
	var hit := space.intersect_ray(query)
	if not hit.is_empty():
		_impact.global_position = hit["position"]
		_impact.restart()
		if _boss_body and hit.get("collider") == _boss_body:
			boss_hit.emit(hit["position"])

# ---------------------------------------------------------------- 换弹 / 检视
func start_reload() -> void:
	if _state != State.HELD or _busy_t >= 0.0 or _ammo >= MAG:
		return
	_busy_kind = "reload"
	_busy_t = 0.0
	_ammo_restored = false
	_snd_reload.play()

func start_inspect() -> void:
	if _state != State.HELD or _busy_t >= 0.0:
		return
	_busy_kind = "inspect"
	_busy_t = 0.0

func _action_duration() -> float:
	return RELOAD_TIME if _busy_kind == "reload" else INSPECT_TIME

## 换弹视觉（t01 归一化）：枪侧倾、弹夹脱落→新弹夹插入、上膛
func _reload_visual(t: float) -> Dictionary:
	var tilt := 0.0
	if t < 0.12:
		tilt = t / 0.12
	elif t > 0.88:
		tilt = (1.0 - t) / 0.12
	else:
		tilt = 1.0
	tilt = clampf(tilt, 0.0, 1.0)
	var mag_drop := 0.0
	var mag_visible := true
	if t < 0.16:
		mag_drop = 0.0
	elif t < 0.36:
		mag_drop = (t - 0.16) / 0.20 * 0.34
	elif t < 0.47:
		mag_drop = 0.34
	elif t < 0.52:
		mag_visible = false
		mag_drop = 0.34
	elif t < 0.66:
		mag_drop = 0.34
	elif t < 0.82:
		mag_drop = 0.34 * (1.0 - (t - 0.66) / 0.16)
	else:
		mag_drop = 0.0
	var bolt := 0.0
	if t > 0.84 and t < 0.97:
		bolt = sin((t - 0.84) / 0.13 * PI) * 0.035
	return {
		"rot": Vector3(-0.10 * tilt, 0.0, 0.34 * tilt),
		"off": Vector3(-0.02 * tilt, -0.028 * tilt, bolt),
		"mag_drop": mag_drop,
		"mag_visible": mag_visible,
		"hand_blend": tilt,
	}

## 检视视觉（t01）：抬枪、左右翻转看两侧与枪口
func _inspect_visual(t: float) -> Dictionary:
	var env := 1.0
	if t < 0.14:
		env = t / 0.14
	elif t > 0.86:
		env = (1.0 - t) / 0.14
	env = clampf(env, 0.0, 1.0)
	var yaw := 0.0
	if t < 0.40:
		yaw = lerpf(0.0, 0.95, smoothstep(0.10, 0.40, t))
	elif t < 0.68:
		yaw = lerpf(0.95, -0.95, smoothstep(0.40, 0.68, t))
	else:
		yaw = lerpf(-0.95, 0.0, smoothstep(0.68, 0.92, t))
	return {
		"rot": Vector3(-0.10 * env, yaw, 0.06 * env),
		"off": Vector3(0.0, 0.045 * env, -0.030 * env),
		"hand_blend": env,
		"mag_drop": 0.0,
		"mag_visible": true,
	}

func _apply_action_visual() -> Dictionary:
	if _busy_t < 0.0:
		return {"rot": Vector3.ZERO, "off": Vector3.ZERO, "hand_blend": 0.0, "mag_drop": 0.0, "mag_visible": true}
	var t := clampf(_busy_t / _action_duration(), 0.0, 1.0)
	if _busy_kind == "reload":
		return _reload_visual(t)
	return _inspect_visual(t)

func _ease_in_out(x: float) -> float:
	return x * x * (3.0 - 2.0 * x)

# ---------------------------------------------------------------- 主循环
func _process(delta: float) -> void:
	if _debug_frozen:
		return
	match _state:
		State.GROUND:
			_spin += delta
			if _gun_inst:
				_gun_inst.rotation.y = 0.7 + _spin * 0.7
				_gun_inst.position.y = 0.62 + sin(_spin * 1.6) * 0.05
			if _hud and _player:
				var near := _player.global_position.distance_to(_ground_pos) <= PICKUP_DIST
				_hud.set_gun_mode(1 if near else 0)
		State.PICKUP:
			_pickup_t += delta / PICKUP_TIME
			_apply_pickup()
			if _pickup_t >= 1.0:
				_finish_pickup()
		State.HELD:
			# 动作推进
			var vis := {"rot": Vector3.ZERO, "off": Vector3.ZERO, "hand_blend": 0.0, "mag_drop": 0.0, "mag_visible": true}
			if _busy_t >= 0.0:
				_busy_t += delta
				vis = _apply_action_visual()
				if _busy_kind == "reload":
					_hands.set_action_pose(Hands.ActionPose.RELOAD, float(vis["hand_blend"]))
					if not _ammo_restored and _busy_t / RELOAD_TIME > 0.66:
						_ammo = MAG
						_ammo_restored = true
						if _hud:
							_hud.set_ammo(_ammo)
				else:
					_hands.set_action_pose(Hands.ActionPose.INSPECT, float(vis["hand_blend"]))
				if _busy_t >= _action_duration():
					_busy_t = -1.0
					_busy_kind = ""
					_hands.set_action_pose(Hands.ActionPose.NONE, 0.0)
					vis = {"rot": Vector3.ZERO, "off": Vector3.ZERO, "hand_blend": 0.0, "mag_drop": 0.0, "mag_visible": true}
			# 枪体跟随视图目标（含动作旋转/偏移）
			if _mount and _gun_inst:
				var desired := _desired_view_xf(vis["rot"], vis["off"])
				_gun_inst.transform = _mount.global_transform.affine_inverse() * desired
				# 左手支撑点跟随枪身前段下方（动作期间停用，改走预设动作姿势）
				if _busy_t < 0.0:
					var sup: Vector3 = _gun_inst.global_transform * SUPPORT_LOCAL
					sup.y = maxf(sup.y, -0.27) # 别让左手目标沉出画面下缘
					_hands.set_hold_left_target(sup, true)
				else:
					_hands.set_hold_left_target(Vector3.ZERO, false)
			# 弹夹/枪栓动画（本枪无弹夹节点：换弹时后拉枪栓代替）
			if _mag_node:
				_mag_node.visible = bool(vis["mag_visible"])
				_mag_node.transform = Transform3D(_mag_home.basis, _mag_home.origin + Vector3(0, -float(vis["mag_drop"]), 0))
			elif _bolt_node:
				_bolt_node.transform = Transform3D(_bolt_home.basis, _bolt_home.origin + Vector3(-float(vis["mag_drop"]) * 0.35, 0, 0))
			# 开火
			_fire_cd -= delta
			if _firing and _busy_t < 0.0 and _fire_cd <= 0.0:
				_fire_cd = FIRE_INTERVAL
				_shoot()
			if not _firing:
				_fire_cd = 0.0
	# 枪口火光衰减
	if _flash_t > 0.0:
		_flash_t -= delta
		if _flash_t <= 0.0:
			if _flash:
				_flash.visible = false
			if _flash_light:
				_flash_light.light_energy = 0.0

# ---------------------------------------------------------------- 截图调试
func debug_place_near(pos: Vector3) -> void:
	_ground_pos = Vector3(pos.x, _hf.height_at(pos.x, pos.z), pos.z)
	_gun_root.position = _ground_pos

func debug_give() -> void:
	if _state == State.HELD:
		return
	for c in _gun_root.get_children():
		if c != _gun_inst:
			(c as Node3D).visible = false
	_mount = Node3D.new()
	_mount.name = "GunMount"
	_hands.attach_item(Hands.Side.RIGHT, _mount)
	_gun_inst.get_parent().remove_child(_gun_inst)
	_mount.add_child(_gun_inst)
	_gun_inst.transform = Transform3D.IDENTITY
	_state = State.HELD
	_debug_frozen = false # 之后每帧由 _process 按持枪逻辑摆位（截图等待期间自然定格）

func debug_pickup_at(t: float) -> void:
	# 同步构造拾取中间帧：mount 已挂、枪在飞行途中
	for c in _gun_root.get_children():
		if c != _gun_inst:
			(c as Node3D).visible = false
	_mount = Node3D.new()
	_mount.name = "GunMount"
	_hands.attach_item(Hands.Side.RIGHT, _mount)
	_pickup_from = _gun_inst.global_transform
	_pickup_t = t
	_state = State.PICKUP
	_debug_frozen = true
	_apply_pickup()

func debug_action_visual(kind: String, t: float) -> void:
	_debug_frozen = true
	_busy_kind = kind
	var vis: Dictionary
	if kind == "reload":
		vis = _reload_visual(t)
		_hands.debug_action(Hands.ActionPose.RELOAD, float(vis["hand_blend"]))
	else:
		vis = _inspect_visual(t)
		_hands.debug_action(Hands.ActionPose.INSPECT, float(vis["hand_blend"]))
	var desired := _desired_view_xf(vis["rot"], vis["off"])
	_gun_inst.transform = _mount.global_transform.affine_inverse() * desired
	if _mag_node:
		_mag_node.visible = bool(vis.get("mag_visible", true))
		_mag_node.transform = Transform3D(_mag_home.basis, _mag_home.origin + Vector3(0, -float(vis.get("mag_drop", 0.0)), 0))
	elif _bolt_node:
		_bolt_node.transform = Transform3D(_bolt_home.basis, _bolt_home.origin + Vector3(-float(vis.get("mag_drop", 0.0)) * 0.35, 0, 0))
	_busy_kind = ""
