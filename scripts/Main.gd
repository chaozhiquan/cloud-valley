extends Node3D
## 《云栖谷》主入口：环境、黄昏光、世界构建、玩家出生、风声音、云漂移。
## 调试参数（-- 之后传）：--shot-vista=路径 / --shot-lake=路径 / --shot-forest=路径 / --validate

const EYE := 1.62

var _hf: HeightField
var _clouds: Node3D
var _player: Player
var _hands: Hands
var _hud: HUD
var _boss: Boss
var _started := false
var _base_yaw := 0.0
var _base_pitch := 0.0
var _sway_t := 0.0
var _shot_kind := ""
var _shot_path := ""
var _validate := false
var _spawn_pos := Vector3.ZERO
# 玩家状态（血量/减速/震屏/复活）
var _player_hp := 100
var _slow_factor := 1.0
var _slow_until := 0.0
var _vignette_on := false
var _shake_t := 0.0
var _shake_amp := 0.0
var _respawning := false

func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shot-"):
			var parts := a.trim_prefix("--shot-").split("=", true, 1)
			_shot_kind = parts[0]
			if parts.size() > 1:
				_shot_path = parts[1]
		elif a == "--validate":
			_validate = true
	_hf = HeightField.new()
	_build_environment()
	_build_sun()
	var wb := WorldBuilder.new()
	add_child(wb.build_terrain(_hf))
	add_child(wb.build_water())
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261128
	add_child(wb.scatter(_hf, rng))
	_clouds = wb.build_clouds(rng)
	add_child(_clouds)
	if _shot_kind.begins_with("test-"):
		_run_test_shot()
		return
	if _validate:
		_run_validate(wb)
		return
	if _shot_kind == "vista" or _shot_kind == "lake" or _shot_kind == "forest":
		_run_shot(wb)
		return
	_start_wind()
	# 玩家出生在观景台，面朝湖与落日
	var player := Player.new()
	_player = player
	var spawn := Vector3(HeightField.SPAWN_POS.x, _hf.height_at(HeightField.SPAWN_POS.x, HeightField.SPAWN_POS.y) + 0.3, HeightField.SPAWN_POS.y)
	_spawn_pos = spawn
	add_child(player)
	player.setup(spawn, Vector3(HeightField.LAKE_CENTER.x, 1.0, HeightField.LAKE_CENTER.y))
	_base_yaw = player.yaw
	_base_pitch = player.pitch
	# 第一人称双手：挂在相机下的独立装备节点，只经状态接口驱动
	_hands = Hands.new()
	player.camera.add_child(_hands)
	if _shot_kind.begins_with("hands-"):
		_run_hands_shot()
		return
	if _shot_kind.begins_with("gun-"):
		_run_gun_shot()
		return
	if _shot_kind.begins_with("boss-"):
		_run_boss_shot()
		return
	var hud := HUD.new()
	_hud = hud
	hud.player = player
	add_child(hud)
	hud.game_started.connect(func() -> void: _started = true)
	# 枪械系统：随机点位放枪，拾取/开火/换弹/检视走 HUD 按钮
	var gun := Gun.new()
	add_child(gun)
	gun.setup(_hf, player, _hands, hud, rng)
	# 湖怪 Boss：沉在湖心，拾取枪完成时出场
	var boss := Boss.new()
	add_child(boss)
	boss.setup(_hf, player)
	_boss = boss
	gun.set_boss_body(boss.body)
	gun.pickup_completed.connect(boss.trigger_rise)
	gun.boss_hit.connect(boss.take_hit)
	boss.hp_changed.connect(func(c: int, _m: int) -> void: hud.set_boss_hp(c))
	boss.appeared.connect(func() -> void:
		hud.show_boss_bar(Boss.MAX_HP)
		hud.show_hint("湖怪出现了！", 2.0))
	boss.died.connect(func() -> void:
		hud.hide_boss_bar()
		hud.show_hint("你击败了湖怪！", 3.0))
	boss.damage_player.connect(_on_player_damage)
	boss.slow_player.connect(_on_player_slow)
	boss.shake.connect(func(a: float) -> void:
		_shake_amp = a
		_shake_t = 1.0)
	if _shot_kind == "ui":
		_run_ui_shot()

func _process(delta: float) -> void:
	# 双手状态：按实际速度与摇杆推幅驱动（静止 IDLE / 小推 WALK / 大推 RUN）
	if _hands and _player:
		var hv := Vector2(_player.velocity.x, _player.velocity.z).length()
		var st: int = Hands.MoveState.IDLE
		if hv > 0.4:
			st = Hands.MoveState.RUN if _player.move_strength > 0.82 else Hands.MoveState.WALK
		_hands.set_move_state(st, hv / Player.RUN_SPEED)
	if _clouds:
		for c in _clouds.get_children():
			var sp := c as Node3D
			sp.position.x += float(sp.get_meta("drift")) * delta * 1.3
			if sp.position.x > 360.0:
				sp.position.x = -360.0
	# 开屏未开始：相机极缓慢环视（幅度 ±2.6°，周期约 1 分钟），营造活感
	if not _started and _player and not _shot_kind.begins_with("hands-") and not _shot_kind.begins_with("gun-") and not _shot_kind.begins_with("boss-"):
		_sway_t += delta
		_player.yaw = _base_yaw + sin(_sway_t * 0.11) * 0.045
		_player.pitch = _base_pitch + sin(_sway_t * 0.083 + 1.2) * 0.014
		_player._apply_look()
	# 减速效果（Boss 笑声）与震屏
	if _player:
		var now := Time.get_ticks_msec() / 1000.0
		var slowed := now < _slow_until
		_player.speed_scale = _slow_factor if slowed else 1.0
		if slowed != _vignette_on:
			_vignette_on = slowed
			if _hud:
				_hud.set_vignette(slowed)
		if _shake_t > 0.0:
			_shake_t = maxf(_shake_t - delta * 1.6, 0.0)
			var amp := _shake_amp * _shake_t * 0.055
			_player.camera.h_offset = randf_range(-amp, amp)
			_player.camera.v_offset = randf_range(-amp, amp)
		elif _player.camera.h_offset != 0.0:
			_player.camera.h_offset = 0.0
			_player.camera.v_offset = 0.0

# ---------------------------------------------------------------- 玩家受伤/减速/复活
func _on_player_damage(amount: int) -> void:
	if _respawning or _player_hp <= 0:
		return
	_player_hp -= amount
	if _hud:
		_hud.set_player_hp(_player_hp)
		_hud.flash_red()
	_shake_amp = 0.6
	_shake_t = 1.0
	if _player_hp <= 0:
		_respawn()

func _on_player_slow(factor: float, duration: float) -> void:
	_slow_factor = factor
	_slow_until = Time.get_ticks_msec() / 1000.0 + duration
	if _hud:
		_hud.show_hint("被笑声震住了！移动减速", 2.2)

func _respawn() -> void:
	_respawning = true
	if _hud:
		_hud.fade_black(1.0, 0.6)
	await get_tree().create_timer(0.75).timeout
	_player.global_position = _spawn_pos
	_player.velocity = Vector3.ZERO
	_player.yaw = _base_yaw
	_player.pitch = _base_pitch
	_player._apply_look()
	_player_hp = 100
	if _hud:
		_hud.set_player_hp(100)
		_hud.fade_black(0.0, 0.6)
	if _boss and _boss.is_active():
		_boss.reset_hp()
	_respawning = false

# ---------------------------------------------------------------- 环境与光
func _build_environment() -> void:
	var we := WorldEnvironment.new()
	var env := Environment.new()
	var sky := Sky.new()
	var mat := ProceduralSkyMaterial.new()
	mat.sky_top_color = Color(0.10, 0.22, 0.48)
	mat.sky_horizon_color = Color(0.98, 0.52, 0.26)
	mat.sky_curve = 0.11
	mat.ground_bottom_color = Color(0.13, 0.11, 0.10)
	mat.ground_horizon_color = Color(0.72, 0.42, 0.28)
	mat.ground_curve = 0.08
	mat.sun_angle_max = 25.0
	mat.sun_curve = 0.06
	sky.sky_material = mat
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_BG
	env.ambient_light_energy = 0.95
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.05
	env.glow_enabled = true
	env.glow_intensity = 0.55
	env.glow_strength = 0.9
	env.glow_bloom = 0.08
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SCREEN
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_DEPTH
	env.fog_light_color = Color(0.58, 0.60, 0.68)
	env.fog_light_energy = 0.45
	env.fog_depth_begin = 130.0
	env.fog_depth_end = 420.0
	we.environment = env
	add_child(we)

func _build_sun() -> void:
	var sun := DirectionalLight3D.new()
	sun.light_color = Color(1.0, 0.62, 0.38)
	sun.light_energy = 1.35
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 170.0
	sun.shadow_bias = 0.06
	sun.shadow_normal_bias = 1.8
	sun.rotation_degrees = Vector3(-13, 48, 0)
	add_child(sun)
	# 冷色补光（无阴影、低强度）：给背光面/阴影区留一点天空蓝细节，避免死黑
	var fill := DirectionalLight3D.new()
	fill.light_color = Color(0.55, 0.65, 0.85)
	fill.light_energy = 0.3
	fill.shadow_enabled = false
	fill.rotation_degrees = Vector3(-38, -125, 0)
	add_child(fill)

func _start_wind() -> void:
	var stream := load("res://audio/wind.wav") as AudioStreamWAV
	if stream == null:
		return
	stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
	stream.loop_begin = 0
	stream.loop_end = int(stream.get_length() * stream.mix_rate)
	var p := AudioStreamPlayer.new()
	p.stream = stream
	p.volume_db = -26.0
	add_child(p)
	p.play()

# ---------------------------------------------------------------- 截图模式
func _run_shot(wb: WorldBuilder) -> void:
	var cam := Camera3D.new()
	cam.fov = 70.0
	cam.near = 0.08
	cam.far = 900.0
	add_child(cam)
	cam.current = true
	var lake := Vector3(HeightField.LAKE_CENTER.x, 0.0, HeightField.LAKE_CENTER.y)
	match _shot_kind:
		"vista":
			var sp := Vector3(HeightField.SPAWN_POS.x, _hf.height_at(HeightField.SPAWN_POS.x, HeightField.SPAWN_POS.y) + EYE, HeightField.SPAWN_POS.y)
			cam.look_at_from_position(sp, Vector3(lake.x, 2.0, lake.z), Vector3.UP)
		"lake":
			var dir2 := (HeightField.SPAWN_POS - HeightField.LAKE_CENTER).normalized()
			var cp := HeightField.LAKE_CENTER + dir2 * 54.0
			var pos := Vector3(cp.x, maxf(_hf.height_at(cp.x, cp.y), 0.4) + EYE, cp.y)
			var target := lake - Vector3(dir2.x, 0, dir2.y) * 30.0 + Vector3(0, 1.0, 0)
			cam.look_at_from_position(pos, target, Vector3.UP)
		"forest":
			var best := Vector3.ZERO
			var best_count := -1
			for p in wb.tree_positions:
				var cnt := 0
				for q in wb.tree_positions:
					if p != q and Vector2(p.x - q.x, p.z - q.z).length() < 16.0:
						cnt += 1
				if cnt > best_count:
					best_count = cnt
					best = p
			# 在密点周围找一个 3 米内无树干的站位，避免镜头钻进树冠
			var stand := best
			for r in [0.0, 1.5, 3.0, 4.5, 6.0]:
				var ok := false
				for k in 8:
					var cand := best + Vector3(cos(k * TAU / 8.0) * r, 0, sin(k * TAU / 8.0) * r)
					var clear := true
					for q in wb.tree_positions:
						if Vector2(cand.x - q.x, cand.z - q.z).length() < 3.0:
							clear = false
							break
					if clear:
						stand = cand
						ok = true
						break
				if ok:
					break
			stand.y = _hf.height_at(stand.x, stand.z)
			var pos := stand + Vector3(0, EYE, 0)
			cam.look_at_from_position(pos, Vector3(lake.x, stand.y + 1.0, lake.z), Vector3.UP)
			print("FOREST_SPOT ", stand, " neighbors=", best_count)
	await get_tree().create_timer(2.5).timeout
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(_shot_path)
	print("SHOT_SAVED ", _shot_path)
	get_tree().quit()

## POLYGON 试验区验证截图：eye=区内平视（before 同机位、无试验区）、high=俯瞰全区
func _run_test_shot() -> void:
	var cam := Camera3D.new()
	cam.fov = 70.0
	cam.near = 0.08
	cam.far = 900.0
	add_child(cam)
	cam.current = true
	var c := Vector3(-45, 0, -35) # 原试验区中心（配方已全图推广，此机位保留作对照）
	c.y = _hf.height_at(c.x, c.z)
	match _shot_kind:
		"test-eye", "test-before":
			var pos := c + Vector3(-11, 0, -11)
			pos.y = _hf.height_at(pos.x, pos.z) + 1.7
			cam.look_at_from_position(pos, c + Vector3(2, 1.0, 2), Vector3.UP)
		"test-high":
			var pos2 := c + Vector3(-19, 30, -19)
			cam.look_at_from_position(pos2, c + Vector3(0, -1, 0), Vector3.UP)
		"test-spawn":
			var sp := Vector3(HeightField.SPAWN_POS.x, 0, HeightField.SPAWN_POS.y)
			sp.y = _hf.height_at(sp.x, sp.z)
			cam.look_at_from_position(sp + Vector3(-3, 12, -3), sp + Vector3(2, 0, 2), Vector3.UP)
	await get_tree().create_timer(2.5).timeout
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(_shot_path)
	print("SHOT_SAVED ", _shot_path)
	get_tree().quit()

# 双手验证截图：强制状态+步相定格（hands-down 低头看地，验不穿地）
func _run_hands_shot() -> void:
	var state: int = Hands.MoveState.IDLE
	var phase := 0.0
	match _shot_kind:
		"hands-walk":
			state = Hands.MoveState.WALK
			phase = PI / 2.0
		"hands-run":
			state = Hands.MoveState.RUN
			phase = PI / 2.0
		"hands-down":
			_player.pitch = deg_to_rad(-55.0)
			_player._apply_look()
	_hands.debug_pose(state, phase)
	await get_tree().create_timer(2.2).timeout
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(_shot_path)
	print("SHOT_SAVED ", _shot_path)
	get_tree().quit()

# UI 验证截图：正常开局（玩家+HUD+标题）下截一帧
## 截图用 HUD：跳过开屏、持枪模式（验准星/弹药显示）
func _make_shot_hud() -> void:
	var hud := HUD.new()
	_hud = hud
	hud.player = _player
	add_child(hud)
	hud.debug_skip_splash()
	hud.set_gun_mode(2)
	hud.set_ammo(12)

func _run_boss_shot() -> void:
	var boss := Boss.new()
	add_child(boss)
	boss.setup(_hf, _player)
	_boss = boss
	var lake := Vector3(HeightField.LAKE_CENTER.x, 0, HeightField.LAKE_CENTER.y)
	var wait := 2.2
	if _shot_kind == "boss-portrait":
		_hands.set_overlay_visible(false) # 特写要干净：关掉第一人称手部覆盖层
		var gp := Vector3(HeightField.SPAWN_POS.x + 7.0, 0, HeightField.SPAWN_POS.y + 5.0)
		gp.y = _hf.height_at(gp.x, gp.z)
		boss.debug_place_on_land(gp)
		var face_dir := (Vector3(HeightField.SPAWN_POS.x, 0, HeightField.SPAWN_POS.y) - Vector3(gp.x, 0, gp.z)).normalized()
		var cam := Camera3D.new()
		cam.fov = 42.0
		add_child(cam)
		cam.position = gp + face_dir * 8.0 + Vector3(0, 3.0, 0)
		cam.look_at(gp + Vector3(0, 2.65, 0), Vector3.UP)
		cam.current = true
	else:
		# 玩家悬在湖面近处看湖心（截图机位：关物理防下沉）
		var to_spawn := (Vector3(HeightField.SPAWN_POS.x, 0, HeightField.SPAWN_POS.y) - lake).normalized()
		var pp := lake + to_spawn * 15.0
		pp.y = 0.5
		_player.setup(pp, lake + Vector3(0, 0.8, 0))
		_player.set_physics_process(false)
		match _shot_kind:
			"boss-rise":
				boss.debug_start_rise()
				wait = 0.55
			"boss-idle":
				boss.debug_set_active()
			"boss-laugh":
				boss.debug_force_laugh()
				wait = 0.5
			"boss-throw":
				boss.debug_force_throw()
			"boss-hit":
				boss.debug_set_active()
				boss.debug_set_hp(31)
				var gun := Gun.new()
				add_child(gun)
				var rng := RandomNumberGenerator.new()
				rng.seed = 20261128
				gun.setup(_hf, _player, _hands, null, rng)
				_hands.debug_hold_live()
				gun.debug_give()
				_make_shot_hud()
				_hud.show_boss_bar(Boss.MAX_HP)
				_hud.set_boss_hp(31)
				_hud.set_player_hp(80)
				_hud.set_ammo(9)
	await get_tree().create_timer(wait).timeout
	var img := get_viewport().get_texture().get_image()
	img.save_png(_shot_path)
	print("SHOT_SAVED ", _shot_path)
	get_tree().quit()

func _run_gun_shot() -> void:
	var gun := Gun.new()
	add_child(gun)
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261128
	gun.setup(_hf, _player, _hands, null, rng)
	match _shot_kind:
		"gun-ground":
			var spot2 := Vector2(-5.4, 4.6) # 湖畔点位
			gun.debug_place_near(Vector3(spot2.x, 0, spot2.y))
			var cam := Camera3D.new()
			cam.fov = 55.0
			add_child(cam)
			var gp := Vector3(spot2.x, _hf.height_at(spot2.x, spot2.y), spot2.y)
			cam.position = gp + Vector3(2.4, 1.35, 2.4)
			cam.look_at(gp + Vector3(0, 0.65, 0), Vector3.UP)
			cam.current = true
		"gun-pickup":
			var dir := Vector3(HeightField.LAKE_CENTER.x, 0, HeightField.LAKE_CENTER.y) - _player.global_position
			dir.y = 0
			dir = dir.normalized()
			gun.debug_place_near(_player.global_position + dir * 2.0)
			_hands.debug_hold_blend(0.45)
			gun.debug_pickup_at(0.45)
		"gun-hold":
			_hands.debug_hold_live()
			gun.debug_give()
			_make_shot_hud()
		"gun-reload", "gun-inspect":
			_hands.debug_hold()
			gun.debug_give()
			_make_shot_hud()
			await get_tree().process_frame
			await get_tree().process_frame
			gun.debug_action_visual("reload" if _shot_kind == "gun-reload" else "inspect", 0.30)
	await get_tree().create_timer(2.2).timeout
	var img := get_viewport().get_texture().get_image()
	img.save_png(_shot_path)
	print("SHOT_SAVED ", _shot_path)
	get_tree().quit()

func _run_ui_shot() -> void:
	await get_tree().create_timer(2.2).timeout
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(_shot_path)
	print("SHOT_SAVED ", _shot_path)
	get_tree().quit()

# ---------------------------------------------------------------- 验证模式
func _run_validate(wb: WorldBuilder) -> void:
	await get_tree().create_timer(1.0).timeout
	await get_tree().physics_frame
	await get_tree().physics_frame
	var space := get_world_3d().direct_space_state
	var samples: Array[Vector2] = [Vector2(-70, -60), Vector2(0, 0), Vector2(30, 90), Vector2(-120, 40), Vector2(80, -80), Vector2(-40, 120), Vector2(100, 100), Vector2(0, -150), Vector2(150, -30), Vector2(-160, -160)]
	var fails := 0
	for s in samples:
		var expect := _hf.height_at(s.x, s.y)
		var query := PhysicsRayQueryParameters3D.create(Vector3(s.x, expect + 90.0, s.y), Vector3(s.x, expect - 90.0, s.y))
		var hit := space.intersect_ray(query)
		if hit.is_empty():
			print("VALIDATE MISS at ", s, " expect h=", expect)
			fails += 1
		else:
			var got := (hit["position"] as Vector3).y
			var diff := absf(got - expect)
			var ok := diff < 0.6
			if not ok:
				fails += 1
			print("VALIDATE ", "OK " if ok else "FAIL", " at ", s, " expect=", snappedf(expect, 0.01), " got=", snappedf(got, 0.01), " diff=", snappedf(diff, 0.01))
	print("VALIDATE trees=", wb.tree_positions.size(), " fails=", fails)
	get_tree().quit()
