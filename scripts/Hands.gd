class_name Hands
extends Node3D
## 第一人称「双手」视图模型：独立装备节点，挂在玩家相机下，只通过接口被驱动。
##
## 渲染方案：双手建在独立 SubViewport 的自有 World3D 里渲染，再以透明纹理叠加到
## 主画面之上——手的深度只与自身比较，永远画在世界之上：低头贴地、贴近斜坡都
## 不插进地形、不闪烁。主相机 FOV 70，视图模型相机 FOV 58。
##
## 骨骼：肩支点 → 上臂 → 肘关节 → 小臂 → 手（掌心朝内、两节手指微蜷）。
## 姿态按真人摆臂规律：静止垂臂（画面最下角只露手+一截小臂）、走路小幅摆、
## 跑步弯肘在腰前泵动。实现上用两段 IK：给每只手定手腕目标点（始终落在
## 画面下缘的“口袋”里），肘部由极点（朝下后）解出，杜绝整臂前伸的僵尸感。
##
## 对外接口：
##   set_move_state(state, speed_factor)  state ∈ MoveState，speed_factor 0~1
##   set_holding(b)                       持枪模式：双手切到持枪姿势（覆盖摆臂）
##   set_action_pose(pose, blend)         pose ∈ ActionPose：换弹/检视时左手配合动作
##   apply_recoil(amount)                 开火后坐（rig 后座+上跳后回正）
##   attach_item(side, node) / clear_item(side)  物品挂掌心 HandAnchor
##   debug_pose(state, phase) / debug_hold()     截图调试定格

enum MoveState { IDLE, WALK, RUN }
enum Side { LEFT, RIGHT }
enum ActionPose { NONE, RELOAD, INSPECT }

const UPPER_LEN := 0.24
const FORE_LEN := 0.215
const REACH := 0.26 ## 肘→掌心距离（IK 第二段）
const STRIDE_WALK := 0.72
const STRIDE_RUN := 1.18
const RUN_SPEED_REF := 8.0

const SLEEVE := Color(0.14, 0.33, 0.45) ## 深青蓝衣袖
const CUFF := Color(0.42, 0.58, 0.65) ## 袖口亮一档的青蓝
const SKIN := Color(0.90, 0.64, 0.51) ## 自然肤色（旧版偏橙已改）
const SKIN_DARK := Color(0.83, 0.57, 0.45)

var _vp: SubViewport
var _layer: CanvasLayer

## 显隐第一人称手部覆盖层（CanvasLayer 不随 Node3D visible 联动，需单独开关）
func set_overlay_visible(v: bool) -> void:
	if _layer:
		_layer.visible = v
var _rig: Node3D
var _pivot_l: Node3D
var _pivot_r: Node3D
var _elbow_l: Node3D
var _elbow_r: Node3D
var _anchor_l: Marker3D
var _anchor_r: Marker3D
var _item_l: Node3D
var _item_r: Node3D

var _state: int = MoveState.IDLE
var _speed_factor := 0.0
var _phase := 0.0
var _w_walk := 0.0 ## 状态混合权重（平滑后）
var _w_run := 0.0
var _holding := false
var _hold_blend := 0.0
var _hold_target_l := Vector3.ZERO ## 左手持枪支撑点（Gun 每帧覆写：弹夹下方）
var _hold_target_l_active := false
var _action_pose: int = ActionPose.NONE
var _action_blend := 0.0
var _recoil := 0.0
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

func set_holding(b: bool) -> void:
	_holding = b

## Gun 每帧调用：左手持枪支撑点（视图系坐标）；active=false 时用固定目标
func set_hold_left_target(p: Vector3, active: bool) -> void:
	_hold_target_l = p
	_hold_target_l_active = active

func set_action_pose(pose: int, blend: float) -> void:
	_action_pose = pose
	_action_blend = clampf(blend, 0.0, 1.0)

func apply_recoil(amount: float) -> void:
	_recoil = minf(_recoil + amount, 1.8)

func get_anchor(side: int) -> Marker3D:
	return _anchor_l if side == Side.LEFT else _anchor_r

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

## 截图调试：冻结在指定动作姿态
func debug_action(pose: int, blend: float) -> void:
	_action_pose = pose
	_action_blend = blend
	_frozen = true
	_apply_pose()

## 截图调试：定格到指定摆臂状态与步相
func debug_pose(state: int, phase_value: float) -> void:
	_state = state
	_phase = phase_value
	_w_walk = 1.0 if state == MoveState.WALK else 0.0
	_w_run = 1.0 if state == MoveState.RUN else 0.0
	_frozen = true
	_apply_pose()

## 截图调试：定格到持枪姿势
func debug_hold() -> void:
	_holding = true
	_hold_blend = 1.0
	_frozen = true
	_apply_pose()

## 截图调试：持枪但不冻结（让 Gun 的左手支撑点覆写实时生效）
func debug_hold_live() -> void:
	_holding = true
	_hold_blend = 1.0
	_apply_pose()

## 截图调试：定格到指定持枪混合度（拾取动画中间帧用）
func debug_hold_blend(v: float) -> void:
	_holding = true
	_hold_blend = v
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
	_layer = layer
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
	env.ambient_light_color = Color(0.50, 0.47, 0.50)
	env.ambient_light_energy = 0.85
	we.environment = env
	_vp.add_child(we)
	var sun := DirectionalLight3D.new()
	sun.light_color = Color(1.0, 0.74, 0.55)
	sun.light_energy = 1.0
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

func _shoulder_pos(mirror: float) -> Vector3:
	return Vector3(mirror * 0.27, -0.20, -0.08)

func _build_arm_pair() -> void:
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.85
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var built_r := _build_arm(1.0, mat)
	_pivot_r = built_r[0]
	_elbow_r = built_r[1]
	_rig.add_child(_pivot_r)
	_anchor_r = _make_anchor(_elbow_r, "HandAnchor_R")
	var built_l := _build_arm(-1.0, mat)
	_pivot_l = built_l[0]
	_elbow_l = built_l[1]
	_rig.add_child(_pivot_l)
	_anchor_l = _make_anchor(_elbow_l, "HandAnchor_L")
	_apply_pose()

func _make_anchor(elbow: Node3D, anchor_name: String) -> Marker3D:
	var m := Marker3D.new()
	m.name = anchor_name
	m.position = Vector3(0, -REACH, 0.005) # 掌心
	elbow.add_child(m)
	return m

## 建一条手臂，返回 [肩支点, 肘节点]。局部空间：关节处沿 -Y 向下延伸。
## 上臂=袖筒；小臂=长袖覆盖大半+袖口环+一截腕部皮肤；手=手掌（掌心朝内）+两节微蜷手指+拇指。
func _build_arm(mirror: float, mat: Material) -> Array:
	var pivot := Node3D.new()
	pivot.name = "ArmR" if mirror > 0.0 else "ArmL"
	pivot.position = _shoulder_pos(mirror)
	var up := {"v": PackedVector3Array(), "n": PackedVector3Array(), "c": PackedColorArray(), "i": PackedInt32Array()}
	_add_tube_y(up, 0.03, -UPPER_LEN, 0.057, 0.047, 8, SLEEVE)
	var up_mi := MeshInstance3D.new()
	up_mi.mesh = _finish(up)
	up_mi.material_override = mat
	up_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	pivot.add_child(up_mi)

	var elbow := Node3D.new()
	elbow.name = "Elbow"
	elbow.position = Vector3(0, -UPPER_LEN, 0)
	pivot.add_child(elbow)
	var fo := {"v": PackedVector3Array(), "n": PackedVector3Array(), "c": PackedColorArray(), "i": PackedInt32Array()}
	# 长袖直到腕部：袖筒渐细 → 袖口环收在腕上，皮肤只露手部——任何角度入画都是袖子
	_add_tube_y(fo, 0.012, -0.030, 0.0495, 0.0475, 8, SLEEVE)
	_add_tube_y(fo, -0.030, -0.185, 0.0475, 0.0405, 8, SLEEVE)
	_add_tube_y(fo, -0.185, -FORE_LEN, 0.0420, 0.0395, 8, CUFF)
	# 手掌：薄（X=掌心法线方向）、长沿 -Y、宽沿 Z；掌心朝身体中线（∓X）
	_add_box(fo, Vector3(0, -0.262, 0.004), Vector3(0.027, 0.098, 0.084), Basis.IDENTITY, SKIN_DARK)
	# 四指：两节，指根在掌下缘 y=-0.311，绕 Z 轴朝掌心侧蜷（γ 符号随左右手镜像）
	var lens1 := [0.040, 0.050, 0.046, 0.033]
	var lens2 := [0.026, 0.032, 0.029, 0.021]
	var zs := [-0.0315, -0.0105, 0.0105, 0.0315]
	for f in 4:
		var g1 := -mirror * 0.55
		var g2 := -mirror * (0.55 + 0.75)
		var b1 := Basis(Vector3(0, 0, 1), g1)
		var knuckle := Vector3(0, -0.311, zs[f])
		_add_box(fo, knuckle + b1 * Vector3(0, -lens1[f] * 0.5, 0), Vector3(0.020, lens1[f], 0.017), b1, SKIN)
		var joint2 := knuckle + b1 * Vector3(0, -lens1[f], 0)
		var b2 := Basis(Vector3(0, 0, 1), g2)
		_add_box(fo, joint2 + b2 * Vector3(0, -lens2[f] * 0.5, 0), Vector3(0.018, lens2[f], 0.015), b2, SKIN)
	# 拇指：掌前内角，两节，朝前内收
	var tb1 := Basis(Vector3(1, 0, 0), -0.30) * Basis(Vector3(0, 0, 1), -mirror * 0.55)
	var tbase := Vector3(-mirror * 0.0135, -0.240, -0.030)
	_add_box(fo, tbase + tb1 * Vector3(0, -0.021, 0), Vector3(0.020, 0.042, 0.019), tb1, SKIN)
	var tb2 := Basis(Vector3(1, 0, 0), -0.55) * Basis(Vector3(0, 0, 1), -mirror * 0.80)
	var tjoint := tbase + tb1 * Vector3(0, -0.042, 0)
	_add_box(fo, tjoint + tb2 * Vector3(0, -0.014, 0), Vector3(0.018, 0.028, 0.017), tb2, SKIN)
	var fo_mi := MeshInstance3D.new()
	fo_mi.mesh = _finish(fo)
	fo_mi.material_override = mat
	fo_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	elbow.add_child(fo_mi)
	return [pivot, elbow]

func _finish(a: Dictionary) -> ArrayMesh:
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = a["v"]
	arrays[Mesh.ARRAY_NORMAL] = a["n"]
	arrays[Mesh.ARRAY_COLOR] = a["c"]
	arrays[Mesh.ARRAY_INDEX] = a["i"]
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh

## 沿 -Y 的锥形管（y0→y1，半径 r0→r1），逐面平法线
func _add_tube_y(a: Dictionary, y0: float, y1: float, r0: float, r1: float, segs: int, color: Color) -> void:
	for i in segs:
		var a0 := TAU * float(i) / float(segs)
		var a1 := TAU * float(i + 1) / float(segs)
		var q := [
			Vector3(r0 * cos(a0), y0, r0 * sin(a0)),
			Vector3(r0 * cos(a1), y0, r0 * sin(a1)),
			Vector3(r1 * cos(a1), y1, r1 * sin(a1)),
			Vector3(r1 * cos(a0), y1, r1 * sin(a0)),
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

# ---------------------------------------------------------------- 姿态（手腕目标 + 两段 IK）
## 每只手的手腕（掌心）目标点：按状态在“口袋”里取点，相位椭圆给摆动感。
func _wrist_target(mirror: float, is_right: bool) -> Vector3:
	var phase_s := _phase + (0.0 if is_right else PI)
	var idle := Vector3(mirror * 0.275, -0.272 + sin(_breath_t * 1.45) * 0.004, -0.495)
	var walk := Vector3(
		mirror * 0.275 - mirror * 0.008 * sin(phase_s),
		-0.268 + 0.024 * sin(phase_s - 0.9),
		-0.500 + 0.080 * sin(phase_s))
	var run := Vector3(
		mirror * 0.270 - mirror * 0.010 * sin(phase_s),
		-0.245 + 0.040 * sin(phase_s - 0.9),
		-0.475 + 0.125 * sin(phase_s))
	var wsum := _w_walk + _w_run
	var t := idle
	if wsum > 0.001:
		t = (walk * _w_walk + run * _w_run + idle * maxf(0.0, 1.0 - wsum)) / maxf(1.0, wsum)
	# 持枪姿势覆盖（右手握把位；左手目标由 Gun 每帧按弹夹下方支撑点覆写）
	if _hold_blend > 0.001:
		var hold := Vector3(0.20, -0.23, -0.475) if is_right else Vector3(0.04, -0.25, -0.52)
		if not is_right and _hold_target_l_active:
			hold = _hold_target_l
		t = t.lerp(hold, _hold_blend)
	# 动作姿势（换弹/检视）再覆盖一层
	if _action_blend > 0.001 and _hold_blend > 0.5:
		var act := t
		match _action_pose:
			ActionPose.RELOAD:
				act = Vector3(0.25, -0.26, -0.50) if is_right else Vector3(0.10, -0.31, -0.46)
			ActionPose.INSPECT:
				act = Vector3(0.23, -0.215, -0.53) if is_right else Vector3(0.05, -0.205, -0.53)
		t = t.lerp(act, _action_blend)
	return t

func _solve_arm(mirror: float, is_right: bool) -> void:
	var pivot := _pivot_r if is_right else _pivot_l
	var elbow := _elbow_r if is_right else _elbow_l
	var s := _shoulder_pos(mirror)
	var w := _wrist_target(mirror, is_right)
	var pole := Vector3(mirror * 0.20, -0.88, 0.42) # 肘朝下后外
	var sw := w - s
	var d := clampf(sw.length(), 0.08, (UPPER_LEN + REACH) * 0.999)
	var dirv := sw.normalized()
	var a := (UPPER_LEN * UPPER_LEN - REACH * REACH + d * d) / (2.0 * d)
	var h := sqrt(maxf(UPPER_LEN * UPPER_LEN - a * a, 0.0))
	var perp := pole - dirv * pole.dot(dirv)
	if perp.length() < 0.01:
		perp = Vector3(0, -1, 0.3)
	perp = perp.normalized()
	var e := s + dirv * a + perp * h
	var du := (e - s).normalized()
	var dw := (w - e).normalized()
	var qs := Quaternion(Vector3(0, -1, 0), du)
	pivot.quaternion = qs
	var local_dir: Vector3 = qs.inverse() * dw
	elbow.quaternion = Quaternion(Vector3(0, -1, 0), local_dir)
	# 掌心滚转校正：最短弧 IK 的滚转不可控，会让掌心转向镜头；
	# 绕小臂轴把掌心法线旋回「朝身体中线、略朝后」，持枪时渐隐（握姿保持原样）
	if _hold_blend < 0.999:
		var r_total := qs * elbow.quaternion
		var n_cur: Vector3 = r_total * Vector3(-mirror, 0, 0)
		var n_des := Vector3(-mirror, -0.08, 0.20).normalized()
		var phi := atan2(n_cur.cross(n_des).dot(dw), clampf(n_cur.dot(n_des), -1.0, 1.0))
		phi *= 1.0 - _hold_blend
		if absf(phi) > 0.0001:
			elbow.quaternion = qs.inverse() * (Quaternion(dw, phi) * r_total)

func _apply_pose() -> void:
	if _pivot_l == null or _pivot_r == null:
		return
	_solve_arm(1.0, true)
	_solve_arm(-1.0, false)
	# rig 级微动：步态 bob + 视角滞后 + 后坐（持枪时 bob 大幅收敛）
	var move_w := clampf(_w_walk + _w_run, 0.0, 1.0) * (1.0 - _hold_blend * 0.75)
	var idle_w := 1.0 - clampf(_w_walk + _w_run, 0.0, 1.0)
	_rig.position = Vector3(
		sin(_phase) * 0.006 * move_w,
		sin(_phase * 2.0) * 0.010 * move_w + sin(_breath_t * 1.45) * 0.0025 * idle_w,
		_recoil * 0.045)
	_rig.rotation = Vector3(
		_lag_pitch + _recoil * 0.055,
		_lag_yaw,
		sin(_phase) * 0.010 * move_w)

# ---------------------------------------------------------------- 动画推进
func _process(delta: float) -> void:
	if _frozen:
		return
	_breath_t += delta
	var w := 1.0 - exp(-delta * 9.0)
	_w_walk = lerpf(_w_walk, 1.0 if _state == MoveState.WALK else 0.0, w)
	_w_run = lerpf(_w_run, 1.0 if _state == MoveState.RUN else 0.0, w)
	_hold_blend = lerpf(_hold_blend, 1.0 if _holding else 0.0, 1.0 - exp(-delta * 5.5))
	_recoil = lerpf(_recoil, 0.0, 1.0 - exp(-delta * 13.0))
	var speed_est := _speed_factor * RUN_SPEED_REF
	if _state != MoveState.IDLE and speed_est > 0.03 and _hold_blend < 0.6:
		var stride := lerpf(STRIDE_WALK, STRIDE_RUN, _w_run)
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
