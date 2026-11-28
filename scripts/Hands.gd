class_name Hands
extends Node3D
## 第一人称「双手」视图模型：独立装备节点，挂在玩家相机下，只通过接口被驱动。
##
## 渲染方案：双手建在独立 SubViewport 的自有 World3D 里渲染，再以透明纹理叠加到
## 主画面之上——手的深度只与自身比较，永远画在世界之上：低头贴地、贴近斜坡都
## 不插进地形、不闪烁。主相机 FOV 70，视图模型相机 FOV 58（手不变形）。
##
## 对外接口：
##   set_move_state(state, speed_factor)  state ∈ MoveState，speed_factor 0~1（实际速度/跑速）
##   attach_item(side, node) / clear_item(side)  side ∈ Side；物品挂到掌心 HandAnchor，本地变换清零
##   debug_pose(state, phase)  截图调试：定格状态与步相
##
## 动画：步相按实际移动距离推进，左右反相绕肩支点摆动；IDLE 只有呼吸浮动与视角
## 滞后倾斜；状态切换约 0.15 秒插值平滑。

enum MoveState { IDLE, WALK, RUN }
enum Side { LEFT, RIGHT }

const AMP_WALK := 0.314 ## 18°
const AMP_RUN := 0.663 ## 38°
const STRIDE_WALK := 0.72 ## 步长（米/步），相位每步进 π
const STRIDE_RUN := 1.18
const RUN_SPEED_REF := 8.0 ## speed_factor 归一化基准（与 Player.RUN_SPEED 对齐）

const SLEEVE := Color(0.14, 0.33, 0.45) ## 深青蓝衣袖
const CUFF := Color(0.42, 0.58, 0.65) ## 袖口亮一档的青蓝
const SKIN := Color(0.82, 0.58, 0.41)
const SKIN_DARK := Color(0.77, 0.53, 0.38)

var _vp: SubViewport
var _rig: Node3D
var _pivot_l: Node3D
var _pivot_r: Node3D
var _anchor_l: Marker3D
var _anchor_r: Marker3D
var _item_l: Node3D
var _item_r: Node3D

var _state: int = MoveState.IDLE
var _speed_factor := 0.0
var _phase := 0.0
var _amp := 0.0
var _run_blend := 0.0
var _breath_t := 0.0
var _lag_yaw := 0.0
var _lag_pitch := 0.0
var _prev_cam_yaw := 0.0
var _prev_cam_pitch := 0.0
var _cam_track_init := false
var _frozen := false

# ---------------------------------------------------------------- 公共接口
func set_move_state(state: int, speed_factor: float) -> void:
	_state = state
	_speed_factor = clampf(speed_factor, 0.0, 1.0)

func attach_item(side: int, node: Node3D) -> void:
	if node == null:
		return
	clear_item(side)
	var anchor := _anchor_l if side == Side.LEFT else _anchor_r
	if node.get_parent():
		node.get_parent().remove_child(node)
	anchor.add_child(node)
	node.transform = Transform3D.IDENTITY
	if side == Side.LEFT:
		_item_l = node
	else:
		_item_r = node

func clear_item(side: int) -> void:
	var item := _item_l if side == Side.LEFT else _item_r
	if is_instance_valid(item):
		item.queue_free()
	if side == Side.LEFT:
		_item_l = null
	else:
		_item_r = null

func get_anchor(side: int) -> Marker3D:
	return _anchor_l if side == Side.LEFT else _anchor_r

## 截图调试：定格到指定状态与步相，不再自动推进
func debug_pose(state: int, phase_value: float) -> void:
	_state = state
	_phase = phase_value
	_amp = _target_amp()
	_run_blend = 1.0 if state == MoveState.RUN else 0.0
	_frozen = true
	_apply_pose()

# ---------------------------------------------------------------- 构建
func _ready() -> void:
	_build_viewport()
	_build_arm_pair()
	_sync_vp_size()
	get_tree().root.size_changed.connect(_sync_vp_size)

func _sync_vp_size() -> void:
	if _vp:
		var s := get_viewport().get_visible_rect().size
		if s.x > 0 and s.y > 0:
			_vp.size = Vector2i(s)

func _build_viewport() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 0 # HUD 是 1：手在下、界面在上
	add_child(layer)
	_vp = SubViewport.new()
	_vp.own_world_3d = true
	_vp.transparent_bg = true
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vp.gui_disable_input = true
	_vp.handle_input_locally = false
	add_child(_vp)
	var rect := TextureRect.new()
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_SCALE
	rect.texture = _vp.get_texture()
	layer.add_child(rect)
	# 子世界环境：透明底 + 暖黄昏环境光（与主世界色调对齐，仅照亮双手）
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0, 0, 0, 0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.46, 0.43, 0.50)
	env.ambient_light_energy = 0.85
	we.environment = env
	_vp.add_child(we)
	var sun := DirectionalLight3D.new()
	sun.light_color = Color(1.0, 0.68, 0.45)
	sun.light_energy = 1.05
	sun.shadow_enabled = false
	sun.rotation_degrees = Vector3(-32, 28, 0)
	_vp.add_child(sun)
	var fill := DirectionalLight3D.new()
	fill.light_color = Color(0.55, 0.65, 0.85)
	fill.light_energy = 0.35
	fill.shadow_enabled = false
	fill.rotation_degrees = Vector3(-20, -60, 0)
	_vp.add_child(fill)
	var cam := Camera3D.new()
	cam.fov = 58.0
	cam.near = 0.02
	cam.far = 8.0
	_vp.add_child(cam)
	cam.current = true
	_rig = Node3D.new()
	_rig.name = "HandsRig"
	_vp.add_child(_rig)

func _build_arm_pair() -> void:
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.85
	_pivot_r = _build_arm(1.0, mat)
	_pivot_r.name = "ArmR"
	_pivot_r.position = Vector3(0.25, -0.27, -0.03)
	_rig.add_child(_pivot_r)
	_anchor_r = _make_anchor(_pivot_r, "HandAnchor_R")
	_pivot_l = _build_arm(-1.0, mat)
	_pivot_l.name = "ArmL"
	_pivot_l.position = Vector3(-0.25, -0.27, -0.03)
	_rig.add_child(_pivot_l)
	_anchor_l = _make_anchor(_pivot_l, "HandAnchor_L")
	_apply_pose()

func _make_anchor(pivot: Node3D, anchor_name: String) -> Marker3D:
	var m := Marker3D.new()
	m.name = anchor_name
	m.position = Vector3(0, 0.012, -0.545) # 掌心
	pivot.add_child(m)
	return m

## 建一条手臂（mirror: +1 右 / -1 左）。局部空间：支点=肩，-Z 为前方。
## 袖筒（深青蓝）→ 袖口环 → 小臂（肤）→ 手掌 → 四指（微蜷）+ 拇指。
func _build_arm(mirror: float, mat: Material) -> Node3D:
	var a := {"v": PackedVector3Array(), "n": PackedVector3Array(), "c": PackedColorArray(), "i": PackedInt32Array()}
	_add_tube(a, 0.06, -0.42, 0.058, 0.047, 8, SLEEVE)
	_add_tube(a, -0.42, -0.455, 0.049, 0.046, 8, CUFF)
	_add_tube(a, -0.455, -0.50, 0.037, 0.033, 8, SKIN)
	_add_box(a, Vector3(0, -0.003, -0.545), Vector3(0.080, 0.027, 0.105), Basis.IDENTITY, SKIN_DARK)
	# 四指：指根在掌前缘 z=-0.5975，单节微蜷（蜷曲角各指略不同，放松感）
	var lens := [0.058, 0.070, 0.064, 0.046]
	var curls := [0.30, 0.36, 0.40, 0.46]
	var xs := [-0.0308, -0.0103, 0.0103, 0.0308]
	for f in 4:
		var b := Basis(Vector3.RIGHT, -curls[f])
		var knuckle := Vector3(xs[f], -0.002, -0.5975)
		var center := knuckle + b * Vector3(0, 0, -lens[f] * 0.5)
		_add_box(a, center, Vector3(0.016, 0.021, lens[f]), b, SKIN)
	# 拇指：掌内侧前角，朝前内倾
	var tb := Basis.from_euler(Vector3(-0.25, -0.55 * mirror, 0.15 * mirror))
	_add_box(a, Vector3(-0.047 * mirror, -0.006, -0.52), Vector3(0.022, 0.024, 0.062), tb, SKIN)
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = a["v"]
	arrays[Mesh.ARRAY_NORMAL] = a["n"]
	arrays[Mesh.ARRAY_COLOR] = a["c"]
	arrays[Mesh.ARRAY_INDEX] = a["i"]
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var pivot := Node3D.new()
	pivot.add_child(mi)
	return pivot

## 锥形管（沿 -Z，z0→z1，半径 r0→r1），逐面平法线
func _add_tube(a: Dictionary, z0: float, z1: float, r0: float, r1: float, segs: int, color: Color) -> void:
	for i in segs:
		var a0 := TAU * float(i) / float(segs)
		var a1 := TAU * float(i + 1) / float(segs)
		var q := [
			Vector3(r0 * cos(a0), r0 * sin(a0), z0),
			Vector3(r0 * cos(a1), r0 * sin(a1), z0),
			Vector3(r1 * cos(a1), r1 * sin(a1), z1),
			Vector3(r1 * cos(a0), r1 * sin(a0), z1),
		]
		var nrm: Vector3 = (q[2] - q[0]).cross(q[1] - q[0]).normalized()
		var base: int = a["v"].size()
		for k in 4:
			a["v"].append(q[k])
			a["n"].append(nrm)
			a["c"].append(color)
		a["i"].append_array([base, base + 1, base + 2, base, base + 2, base + 3])

## 盒（任意朝向），逐面平法线；面序按 Godot 顺时针正面约定排布
func _add_box(a: Dictionary, center: Vector3, size: Vector3, basis: Basis, color: Color) -> void:
	var h := size * 0.5
	# 每面 4 角（局部坐标，顺序使 cross(q1-q0, q2-q0) 与外法线反向）
	var faces := [
		[Vector3(1, 0, 0), [Vector3(1, -1, -1), Vector3(1, -1, 1), Vector3(1, 1, 1), Vector3(1, 1, -1)]],
		[Vector3(-1, 0, 0), [Vector3(-1, -1, 1), Vector3(-1, -1, -1), Vector3(-1, 1, -1), Vector3(-1, 1, 1)]],
		[Vector3(0, 1, 0), [Vector3(-1, 1, -1), Vector3(1, 1, -1), Vector3(1, 1, 1), Vector3(-1, 1, 1)]],
		[Vector3(0, -1, 0), [Vector3(-1, -1, 1), Vector3(1, -1, 1), Vector3(1, -1, -1), Vector3(-1, -1, -1)]],
		[Vector3(0, 0, 1), [Vector3(-1, -1, 1), Vector3(-1, 1, 1), Vector3(1, 1, 1), Vector3(1, -1, 1)]],
		[Vector3(0, 0, -1), [Vector3(1, -1, -1), Vector3(1, 1, -1), Vector3(-1, 1, -1), Vector3(-1, -1, -1)]],
	]
	for f in faces:
		var n_local: Vector3 = f[0]
		var nrm := (basis * n_local).normalized()
		var base: int = a["v"].size()
		for corner in f[1]:
			var p: Vector3 = Vector3(corner.x * h.x, corner.y * h.y, corner.z * h.z)
			a["v"].append(center + basis * p)
			a["n"].append(nrm)
			a["c"].append(color)
		a["i"].append_array([base, base + 1, base + 2, base, base + 2, base + 3])

# ---------------------------------------------------------------- 动画
func _target_amp() -> float:
	match _state:
		MoveState.WALK:
			return AMP_WALK
		MoveState.RUN:
			return AMP_RUN
	return 0.0

func _process(delta: float) -> void:
	if _frozen:
		return
	_breath_t += delta
	# 摆幅/跑动混合平滑（时间常数约 0.15 秒量级）
	var w := 1.0 - exp(-delta * 9.0)
	_amp = lerpf(_amp, _target_amp(), w)
	_run_blend = lerpf(_run_blend, 1.0 if _state == MoveState.RUN else 0.0, w)
	# 步相按实际移动距离推进
	var speed_est := _speed_factor * RUN_SPEED_REF
	if _state != MoveState.IDLE and speed_est > 0.03:
		var stride := lerpf(STRIDE_WALK, STRIDE_RUN, _run_blend)
		_phase = fmod(_phase + speed_est * delta / stride * PI, TAU)
	_update_lag(delta)
	_apply_pose()

## 视角转动时手臂细微滞后：测主相机 yaw/pitch 角速度，反向小角度倾斜 rig
func _update_lag(delta: float) -> void:
	var cam := get_parent() as Camera3D
	if cam == null or delta <= 0.0:
		return
	var d := -cam.global_transform.basis.z
	var cy := atan2(-d.x, -d.z)
	var cp := asin(clampf(d.y, -1.0, 1.0))
	if not _cam_track_init:
		_prev_cam_yaw = cy
		_prev_cam_pitch = cp
		_cam_track_init = true
		return
	var yaw_rate := wrapf(cy - _prev_cam_yaw, -PI, PI) / delta
	var pitch_rate := (cp - _prev_cam_pitch) / delta
	_prev_cam_yaw = cy
	_prev_cam_pitch = cp
	var w := 1.0 - exp(-delta * 11.0)
	_lag_yaw = lerpf(_lag_yaw, clampf(-yaw_rate * 0.030, -0.055, 0.055), w)
	_lag_pitch = lerpf(_lag_pitch, clampf(pitch_rate * 0.030, -0.045, 0.045), w)

func _apply_pose() -> void:
	if _pivot_l == null or _pivot_r == null:
		return
	var move_w := clampf(_amp / AMP_RUN, 0.0, 1.0)
	var idle_w := 1.0 - clampf(_amp / deg_to_rad(20.0), 0.0, 1.0)
	var breath := sin(_breath_t * 1.45) * deg_to_rad(1.5) * idle_w
	var swing_l := sin(_phase) * _amp
	var swing_r := sin(_phase + PI) * _amp
	_pivot_l.rotation = Vector3(0.22 + swing_l + breath, -1.0 * (0.10 + 0.09 * _run_blend), 0.04)
	_pivot_r.rotation = Vector3(0.22 + swing_r + breath, 1.0 * (0.10 + 0.09 * _run_blend), -0.04)
	# 身体 bob（双倍频小幅上下 + 随步相轻微横移），只作用于双手 rig
	_rig.position = Vector3(
		sin(_phase) * 0.006 * move_w,
		sin(_phase * 2.0) * 0.011 * move_w + sin(_breath_t * 1.45) * 0.0025 * idle_w,
		0.0)
	_rig.rotation = Vector3(_lag_pitch, _lag_yaw, sin(_phase) * 0.010 * move_w)
