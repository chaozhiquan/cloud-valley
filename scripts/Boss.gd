class_name Boss
extends Node3D
## 湖怪 Boss：按小Q 官方三视图程序化建模（高挑水滴身、细长腿、正面大圆奶白肚皮、
## 高位小绿眼、小弧线嘴），代码动画驱动：出水/待机呼吸眨眼/捞石投掷/捧腹大笑/受击回弹/死亡下沉。
## 触发：玩家拾取枪完成（Gun.pickup_completed）→ trigger_rise()。

signal hp_changed(cur: int, max_hp: int)
signal appeared
signal died
signal damage_player(amount: int)
signal slow_player(factor: float, duration: float)
signal shake(amount: float)

const MAX_HP := 40
const RISE_TIME := 2.5
const LAUGH_TIME := 2.9 ## 与 boss_laugh.wav 等长
const LAUGH_WINDUP := 0.7
const THROW_RANGE := 60.0
const LAUGH_RANGE := 45.0
const ROCK_DAMAGE := 20
const GRAV := 12.0

enum State { HIDDEN, RISING, IDLE, SCOOP, RAISE, THROW, LAUGH_WINDUP, LAUGH, RECOVER, DYING, GONE }

const YELLOW := Color(0.95, 0.80, 0.10)
const ORANGE := Color(0.97, 0.60, 0.13)
const CREAM := Color(1.0, 0.91, 0.74)
const BROWN := Color(0.32, 0.21, 0.11)
const GREEN := Color(0.35, 0.78, 0.36)

var body: StaticBody3D ## 供 Gun 射线命中判定

var _hf: HeightField
var _player: Player
var _state: int = State.HIDDEN
var _state_t := 0.0
var _hp := MAX_HP
var _time := 0.0
var _rng := RandomNumberGenerator.new()

var _stand_y := -4.86 ## 站立时 root 的 y（16.4m 巨型体型：水线落在大腿/胯部，local 髋高 0.95×5.1≈4.85）
var _base_y := -4.86 ## 待机起伏的基准高度（陆地特写时由 debug_place_on_land 改写）
var _on_land := false ## 陆地展示模式（特写）：不刷水面涟漪
var _home := Vector3.ZERO ## 湖心坐标（x,z）
var _yaw := 0.0

var _lean: Node3D ## 胯部以上（前倾/后仰）
var _squash: Node3D ## 受击压扁（以脚底为原点缩放）
var _body_mi: MeshInstance3D
var _jaw: Node3D
var _mouth_cavity: MeshInstance3D
var _mouth_teeth: Node3D
var _mouth_tongue: MeshInstance3D
var _eye_l: Node3D
var _eye_r: Node3D
var _arm_l: Node3D ## 肩支点
var _arm_r: Node3D
var _hand_r: Node3D
var _rock_hand: MeshInstance3D ## 手里的石头（捞起后可见）
var _mouth_open := 0.0
var _blink_t := 2.0
var _eyes_shut := false

var _squash_v := 0.0 ## 压扁弹簧速度
var _squash_x := 0.0 ## 压扁量（0=正常）

var _throw_next := 5.0
var _laugh_next := 0.0
var _laugh_first_done := false
var _slow_sent := false

var _rock: MeshInstance3D ## 飞行中的石头
var _rock_vel := Vector3.ZERO
var _rock_active := false

var _splash: GPUParticles3D
var _splash_small: GPUParticles3D
var _impact_fx: GPUParticles3D
var _rings: Array = [] ## {node, t, dur, max_r, color}
var _ring_timer := 0.0

var _snd_splash: AudioStreamPlayer3D
var _snd_scoop: AudioStreamPlayer3D
var _snd_hit: AudioStreamPlayer3D
var _snd_laugh: AudioStreamPlayer3D

var _debug_frozen := false

# ---------------------------------------------------------------- 装配
func setup(hf: HeightField, player: Player) -> void:
	_hf = hf
	_player = player
	_rng.seed = 20261128
	_home = Vector3(HeightField.LAKE_CENTER.x, 0, HeightField.LAKE_CENTER.y)
	position = Vector3(_home.x, -17.7, _home.z)
	_face_toward_spawn()
	_build_model()
	_build_fx()
	_build_audio()
	visible = false

func _face_toward_spawn() -> void:
	var to_spawn := Vector3(HeightField.SPAWN_POS.x, 0, HeightField.SPAWN_POS.y) - _home
	_yaw = atan2(to_spawn.x, to_spawn.z)
	rotation.y = _yaw

func _mat(color: Color, rough := 0.55) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = rough
	return m

func _sphere(parent: Node, pos: Vector3, scl: Vector3, mat: Material, r := 0.5) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = r
	sm.height = r * 2.0
	sm.radial_segments = 40
	sm.rings = 24
	mi.mesh = sm
	mi.position = pos
	mi.scale = scl
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi

func _capsule(parent: Node, pos: Vector3, radius: float, height: float, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var cm := CapsuleMesh.new()
	cm.radius = radius
	cm.height = height
	cm.radial_segments = 20
	cm.rings = 8
	mi.mesh = cm
	mi.position = pos
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi

## ================================================================ v2 建模
## 构造法：一整块放样身体（顶点色肚皮斑）+ 曲线锥形管四肢 + 嵌入式眼睛 + 可开合下巴段
## 全模型共用一个顶点色材质，平滑法线、无拼装块、无接缝

const PROFILE := [
	[0.80, 0.16, 0.00], [0.86, 0.34, 0.005], [0.94, 0.50, 0.01], [1.06, 0.66, 0.03],
	[1.24, 0.80, 0.06], [1.45, 0.90, 0.10], [1.66, 0.91, 0.10], [1.88, 0.85, 0.07],
	[2.08, 0.76, 0.04], [2.28, 0.66, 0.02], [2.48, 0.56, 0.01], [2.66, 0.47, 0.00],
	[2.84, 0.40, 0.00], [3.00, 0.33, 0.00], [3.12, 0.25, 0.00], [3.20, 0.20, 0.00],
	[3.24, 0.10, 0.00],
]
const PATCH_CENTER_Y := 1.22
const PATCH_R := Vector2(0.57, 0.32)
const PATCH_COLOR := Color(0.85, 0.72, 0.47)
const BROWN_DARK := Color(0.30, 0.19, 0.09)

var _vc_mat: StandardMaterial3D

func _shared_vc_mat() -> StandardMaterial3D:
	if _vc_mat == null:
		_vc_mat = StandardMaterial3D.new()
		_vc_mat.vertex_color_use_as_albedo = true
		_vc_mat.roughness = 0.75
		_vc_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return _vc_mat

## 剖面插值：先把控制点线性密采样再多遍滑动平均（单调友好、不像样条那样过冲出凹槽），
## 位置与法线共用这张平滑表。返回 (半径, 前凸)
var _prof_r := PackedFloat32Array()
var _prof_zo := PackedFloat32Array()

func _profile_at(y: float) -> Vector2:
	if _prof_r.is_empty():
		var steps := 244
		var raw_r := PackedFloat32Array()
		var raw_zo := PackedFloat32Array()
		for s in steps + 1:
			var yy := lerpf(0.80, 3.24, float(s) / float(steps))
			raw_r.append(_profile_raw(yy).x)
			raw_zo.append(_profile_raw(yy).y)
		_prof_r = raw_r
		_prof_zo = raw_zo
		for pass_i in 3:
			_prof_r = _smooth_pass(_prof_r)
			_prof_zo = _smooth_pass(_prof_zo)
	var f := clampf((y - 0.80) / 2.44, 0.0, 1.0) * 244.0
	var i0 := mini(int(f), 243)
	var k := f - float(i0)
	return Vector2(maxf(lerpf(_prof_r[i0], _prof_r[i0 + 1], k), 0.008), lerpf(_prof_zo[i0], _prof_zo[i0 + 1], k))

func _smooth_pass(a: PackedFloat32Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(a.size())
	for i in a.size():
		var sum := 0.0
		var cnt := 0
		for o in range(-3, 4):
			var j := clampi(i + o, 0, a.size() - 1)
			sum += a[j]
			cnt += 1
		out[i] = sum / float(cnt)
	return out

func _profile_raw(y: float) -> Vector2:
	var n := PROFILE.size()
	if y <= float(PROFILE[0][0]):
		return Vector2(float(PROFILE[0][1]), float(PROFILE[0][2]))
	if y >= float(PROFILE[n - 1][0]):
		return Vector2(float(PROFILE[n - 1][1]), float(PROFILE[n - 1][2]))
	for i in n - 1:
		var y0 := float(PROFILE[i][0])
		var y1 := float(PROFILE[i + 1][0])
		if y <= y1:
			var t := (y - y0) / (y1 - y0)
			return Vector2(lerpf(float(PROFILE[i][1]), float(PROFILE[i + 1][1]), t), lerpf(float(PROFILE[i][2]), float(PROFILE[i + 1][2]), t))
	return Vector2(float(PROFILE[n - 1][1]), float(PROFILE[n - 1][2]))

## 身体顶点色：顶亮黄→底偏橙渐变 + 正面大圆奶白肚皮斑（边缘羽化）
func _body_color(y: float, a: float, r: float) -> Color:
	# 八成是黄：橙只在最底部 0.85m 内轻微加深
	var base := Color(0.94, 0.68, 0.13).lerp(YELLOW, clampf((y - 0.80) / 0.85, 0.0, 1.0))
	var sa := sin(a)
	var px := cos(a) * r / PATCH_R.x
	var py := (y - PATCH_CENTER_Y) / PATCH_R.y
	var d2 := px * px + py * py
	var w := clampf((1.18 - d2) / 0.50, 0.0, 1.0)
	w *= clampf((sa - 0.25) / 0.45, 0.0, 1.0)
	return base.lerp(PATCH_COLOR, w * 0.97)

## 放样表面法线（剖面斜率解析求解，绕角周期连续、无接缝）
func _lathe_normal(y: float, a: float) -> Vector3:
	var e := 0.09 # 宽窗口求斜率：平滑表仍是分段线性的，小窗口会把台阶量化成细密条纹
	var p0 := _profile_at(y - e)
	var p1 := _profile_at(y + e)
	var dr := (p1.x - p0.x) / (2.0 * e)
	var dzo := (p1.y - p0.y) / (2.0 * e)
	var r := _profile_at(y).x
	var pa := Vector3(-sin(a) * r, 0.0, cos(a) * r * 0.88)
	var py := Vector3(cos(a) * dr, 1.0, sin(a) * 0.88 * dr + dzo)
	var n := pa.cross(py)
	if n.dot(Vector3(cos(a), 0.0, sin(a))) < 0.0:
		n = -n
	return n.normalized()

func _make_mesh(verts: PackedVector3Array, normals: PackedVector3Array, colors: PackedColorArray, indices: PackedInt32Array) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh

## 一整块身体：剖面加密放样，连续网格 + 平滑法线 + 顶点色（渐变与肚皮斑都在顶点色里）
func _build_body_mesh() -> ArrayMesh:
	var ys: Array = []
	for i in PROFILE.size() - 1:
		for s in 3:
			ys.append(lerpf(float(PROFILE[i][0]), float(PROFILE[i + 1][0]), float(s) / 3.0))
	ys.append(float(PROFILE[PROFILE.size() - 1][0]))
	var segs := 48
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	for ri in ys.size():
		var y := float(ys[ri])
		var pr := _profile_at(y)
		for j in segs:
			var a := TAU * float(j) / float(segs)
			verts.append(Vector3(cos(a) * pr.x, y, sin(a) * pr.x * 0.88 + pr.y))
			normals.append(_lathe_normal(y, a))
			colors.append(_body_color(y, a, pr.x))
	for ri in ys.size() - 1:
		for j in segs:
			var j1 := (j + 1) % segs
			var i0 := ri * segs + j
			var i1 := ri * segs + j1
			var i2 := (ri + 1) * segs + j
			var i3 := (ri + 1) * segs + j1
			indices.append_array([i0, i2, i1, i1, i2, i3])
	return _make_mesh(verts, normals, colors, indices)

## 沿折线的锥形管（四肢用）：圆头收尾、逐环顶点色、径向平滑法线——像从身体里长出来的
func _tube(parent: Node, points: Array, radii: Array, colors: Array, segs := 20) -> MeshInstance3D:
	var n := points.size()
	var pts: Array = []
	var rads: Array = []
	var cols: Array = []
	var dir0 := ((points[1] as Vector3) - (points[0] as Vector3)).normalized()
	pts.append((points[0] as Vector3) - dir0 * float(radii[0]) * 0.9)
	rads.append(float(radii[0]) * 0.25)
	cols.append(colors[0])
	for i in n:
		pts.append(points[i])
		rads.append(radii[i])
		cols.append(colors[i])
	var dir1 := ((points[n - 1] as Vector3) - (points[n - 2] as Vector3)).normalized()
	pts.append((points[n - 1] as Vector3) + dir1 * float(radii[n - 1]) * 0.9)
	rads.append(float(radii[n - 1]) * 0.25)
	cols.append(colors[n - 1])
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var vcols := PackedColorArray()
	var indices := PackedInt32Array()
	var m := pts.size()
	for i in m:
		var c := pts[i] as Vector3
		var d: Vector3
		if i == 0:
			d = ((pts[1] as Vector3) - (pts[0] as Vector3)).normalized()
		elif i == m - 1:
			d = ((pts[m - 1] as Vector3) - (pts[m - 2] as Vector3)).normalized()
		else:
			d = ((pts[i + 1] as Vector3) - (pts[i - 1] as Vector3)).normalized()
		var up := Vector3(0, 0, 1) if absf(d.z) < 0.9 else Vector3(1, 0, 0)
		var side := d.cross(up).normalized()
		var bin := side.cross(d).normalized()
		for j in segs:
			var t := TAU * float(j) / float(segs)
			var off := side * cos(t) + bin * sin(t)
			verts.append(c + off * float(rads[i]))
			normals.append(off)
			vcols.append(cols[i] as Color)
	for i in m - 1:
		for j in segs:
			var j1 := (j + 1) % segs
			var a0 := i * segs + j
			var a1 := i * segs + j1
			var a2 := (i + 1) * segs + j
			var a3 := (i + 1) * segs + j1
			indices.append_array([a0, a1, a2, a1, a3, a2])
	var mi := MeshInstance3D.new()
	mi.mesh = _make_mesh(verts, normals, vcols, indices)
	mi.material_override = _shared_vc_mat()
	parent.add_child(mi)
	return mi

## 扁平大脚掌：放样网格 + 前缘三趾波纹，深棕顶点色
func _build_foot(parent: Node, side: float) -> void:
	var prof := [[0.003, 0.025], [0.011, 0.156], [0.028, 0.199], [0.05, 0.184], [0.072, 0.139], [0.094, 0.081], [0.11, 0.015]]
	var segs := 36
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	for ri in prof.size():
		var fy := float(prof[ri][0])
		var fr := float(prof[ri][1])
		var rimk := clampf(1.0 - absf(fy - 0.016) / 0.028, 0.0, 1.0) # 趾纹只在前缘低带
		for j in segs:
			var a := TAU * float(j) / float(segs)
			var phi := a - PI / 2.0
			var toe := 1.0 + 0.17 * pow(maxf(cos(3.0 * phi), 0.0), 2.0) * maxf(sin(a), 0.0) * rimk
			var rr := fr * toe
			verts.append(Vector3(cos(a) * rr, fy, sin(a) * rr * 1.9))
			normals.append(Vector3(cos(a) * 0.85, lerpf(-0.25, 0.85, fy / 0.11), sin(a) * 0.85).normalized())
			colors.append(BROWN_DARK.lerp(Color(0.37, 0.24, 0.11), fy / 0.11 * 0.55))
	for ri in prof.size() - 1:
		for j in segs:
			var j1 := (j + 1) % segs
			var i0 := ri * segs + j
			var i1 := ri * segs + j1
			var i2 := (ri + 1) * segs + j
			var i3 := (ri + 1) * segs + j1
			indices.append_array([i0, i2, i1, i1, i2, i3])
	var mi := MeshInstance3D.new()
	mi.mesh = _make_mesh(verts, normals, colors, indices)
	mi.material_override = _shared_vc_mat()
	mi.position = Vector3(side * 0.26, 0.0, 0.02)
	parent.add_child(mi)

## 腿：细长锥形管（身体黄）+ 深棕大脚掌
func _build_leg(side: float) -> void:
	var y1 := Color(1.0, 0.75, 0.13)
	var y2 := Color(0.98, 0.70, 0.13)
	_tube(_squash, [Vector3(side * 0.24, 1.02, 0), Vector3(side * 0.25, 0.55, 0.005), Vector3(side * 0.26, 0.15, 0.02)], [0.115, 0.098, 0.084], [y1, y2, y2.lerp(BROWN_DARK, 0.25)])
	_build_foot(_squash, side)

## 眼睛：嵌进头面的光滑圆顶（白球大半埋入，绿虹膜+黑瞳+高光顺面排布）
func _build_eye(side: float) -> Node3D:
	var eye := Node3D.new()
	eye.position = Vector3(side * 0.165, 1.74, 0.300)
	eye.rotation.x = -0.30
	_lean.add_child(eye)
	_sphere(eye, Vector3.ZERO, Vector3(0.180, 0.200, 0.075), _mat(Color(0.97, 0.96, 0.92), 0.35))
	_sphere(eye, Vector3(0, 0.006, 0.040), Vector3(0.099, 0.110, 0.050), _mat(Color(0.35, 0.78, 0.36), 0.35))
	_sphere(eye, Vector3(0, 0.006, 0.068), Vector3(0.047, 0.052, 0.026), _mat(Color(0.05, 0.05, 0.06), 0.3))
	_sphere(eye, Vector3(0.036, 0.046, 0.080), Vector3(0.022, 0.022, 0.014), _mat(Color(1, 1, 1), 0.2))
	return eye

## 下巴段：与身体同曲率同顶点色的贴合片，绕嘴线支点下摆开合
func _build_jaw_patch() -> MeshInstance3D:
	var rows := [1.615, 1.568, 1.520, 1.473, 1.425, 1.380, 1.335]
	var cols := 17
	var half := 0.90
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	for ri in rows.size():
		var ly := float(rows[ri])
		var sy := ly + 1.12
		var pr := _profile_at(sy)
		for ci in cols:
			var phi := -half + 2.0 * half * float(ci) / float(cols - 1)
			var a := PI / 2.0 - phi
			var r := pr.x + 0.012 # 抬出 12mm 防与身体深度打架出条纹（接缝读作下巴线）
			verts.append(Vector3(sin(phi) * r, ly - 1.615, cos(phi) * r * 0.88 + pr.y))
			normals.append(_lathe_normal(sy, a))
			colors.append(_body_color(sy, a, pr.x))
	for ri in rows.size() - 1:
		for ci in cols - 1:
			var i0 := ri * cols + ci
			var i1 := i0 + 1
			var i2 := i0 + cols
			var i3 := i2 + 1
			indices.append_array([i0, i2, i1, i1, i2, i3]) # 与身体同绕序：反了会被渲染器翻法线、整片发暗
	var mi := MeshInstance3D.new()
	mi.mesh = _make_mesh(verts, normals, colors, indices)
	mi.material_override = _shared_vc_mat()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi

## 嘴：深色口腔（扁椭球，闭嘴压成细弧线）+ 上排牙 + 舌 + 可开合下巴段
func _build_mouth() -> void:
	var mouth := Node3D.new()
	mouth.position = Vector3(0, 1.570, 0.385)
	mouth.rotation.x = -0.30
	_lean.add_child(mouth)
	_mouth_cavity = _sphere(mouth, Vector3(0, 0, 0.010), Vector3(0.30, 0.018, 0.07), _mat(Color(0.25, 0.05, 0.06), 0.85), 0.5)
	_mouth_tongue = _sphere(mouth, Vector3(0, -0.048, 0.018), Vector3(0.17, 0.07, 0.05), _mat(Color(0.78, 0.34, 0.34), 0.7), 0.5)
	_mouth_tongue.visible = false
	_mouth_teeth = Node3D.new()
	_lean.add_child(_mouth_teeth)
	var tooth_mat := _mat(Color(0.98, 0.97, 0.94), 0.4)
	for i in 4:
		var tooth := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(0.062, 0.055, 0.025)
		tooth.mesh = bm
		tooth.material_override = tooth_mat
		tooth.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		tooth.position = Vector3((float(i) - 1.5) * 0.068, 1.640, 0.360)
		_mouth_teeth.add_child(tooth)
	_mouth_teeth.visible = false
	_jaw = Node3D.new()
	_jaw.position = Vector3(0, 1.615, 0)
	_lean.add_child(_jaw)
	_jaw.add_child(_build_jaw_patch())

## 手：深棕小掌（扁圆顶）+ 三根小指管
func _build_hand(parent: Node) -> void:
	_sphere(parent, Vector3(0, -0.045, 0), Vector3(0.155, 0.20, 0.09), _mat(BROWN_DARK, 0.7), 0.5)
	for f in 3:
		var fx := (float(f) - 1.0) * 0.042
		_tube(parent, [Vector3(fx, -0.10, 0.005), Vector3(fx * 1.15, -0.155, 0.02), Vector3(fx * 1.25, -0.185, 0.045)], [0.021, 0.018, 0.012], [BROWN_DARK, BROWN_DARK, BROWN_DARK], 10)

## 胳膊：两段锥形管（肩→肘→腕，越往下越细），身体黄，前臂末端渐变深棕到手
func _build_arm(side: float) -> Node3D:
	var pivot := Node3D.new()
	pivot.name = "ArmL" if side < 0.0 else "ArmR"
	pivot.position = Vector3(side * 0.63, 1.18, 0.02)
	_lean.add_child(pivot)
	var y1 := Color(1.0, 0.76, 0.13)
	var y2 := Color(0.99, 0.72, 0.13)
	_tube(pivot, [Vector3(0, 0.07, 0), Vector3(side * 0.06, -0.26, 0.01), Vector3(side * 0.13, -0.52, 0.03)], [0.108, 0.098, 0.084], [y1, y1, y2])
	var elbow := Node3D.new()
	elbow.name = "Elbow"
	elbow.position = Vector3(side * 0.13, -0.52, 0.03)
	pivot.add_child(elbow)
	_tube(elbow, [Vector3(0, 0.03, 0), Vector3(0, -0.24, 0.005), Vector3(0, -0.47, 0.01)], [0.080, 0.066, 0.056], [y2, y2.lerp(BROWN_DARK, 0.45), y2.lerp(BROWN_DARK, 0.85)])
	var hand := Node3D.new()
	hand.name = "Hand"
	hand.position = Vector3(0, -0.47, 0.01)
	elbow.add_child(hand)
	_build_hand(hand)
	pivot.rotation.z = side * 0.13
	return pivot

func _build_model() -> void:
	_squash = Node3D.new()
	_squash.name = "Squash"
	add_child(_squash)
	for side in [-1.0, 1.0]:
		_build_leg(side)
	_lean = Node3D.new()
	_lean.name = "Lean"
	_lean.position = Vector3(0, 1.12, 0)
	_squash.add_child(_lean)
	_body_mi = MeshInstance3D.new()
	_body_mi.mesh = _build_body_mesh()
	_body_mi.material_override = _shared_vc_mat()
	_body_mi.position = Vector3(0, -1.12, 0)
	_lean.add_child(_body_mi)
	# 鼻：轮廓上的轻微凸起（同色小圆顶，大半埋进面里）
	_sphere(_lean, Vector3(0, 1.70, 0.330), Vector3(0.085, 0.050, 0.040), _mat(Color(1.0, 0.76, 0.14), 0.62))
	_eye_l = _build_eye(-1.0)
	_eye_r = _build_eye(1.0)
	_build_mouth()
	_arm_l = _build_arm(-1.0)
	_arm_r = _build_arm(1.0)
	_hand_r = _arm_r.get_node("Elbow/Hand") as Node3D
	# 手中石头（捞起后显示）
	_rock_hand = _make_rock()
	_rock_hand.visible = false
	_hand_r.add_child(_rock_hand)
	_rock_hand.position = Vector3(0, -0.10, 0.06)
	# ---- 碰撞体（供枪射线命中，按 16.4m 巨型体型）
	body = StaticBody3D.new()
	body.name = "BossBody"
	var cs := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 4.86
	cap.height = 15.81
	cs.shape = cap
	cs.position = Vector3(0, 8.94, 0)
	body.add_child(cs)
	add_child(body)
	body.collision_layer = 0 # 出场前不参与射线命中
	body.collision_mask = 0

func _make_rock(radius := 0.24) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = radius
	sm.height = radius * 1.87
	sm.radial_segments = 9
	sm.rings = 6
	mi.mesh = sm
	mi.scale = Vector3(1.0, 0.88, 0.92)
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.42, 0.40, 0.38)
	m.roughness = 0.95
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi

# ---------------------------------------------------------------- 特效与声音
func _build_fx() -> void:
	_splash = _make_splash(160, 1.0)
	add_child(_splash)
	_splash.position = Vector3(0, 0.4, 0)
	_splash.scale = Vector3.ONE * 2.6 # 巨型体型：水花体量同步放大
	_splash_small = _make_splash(60, 0.55)
	_splash_small.scale = Vector3.ONE * 2.2
	add_child(_splash_small)
	_splash_small.position = Vector3(0, 0.3, 0)
	_impact_fx = _make_splash(46, 0.5)
	add_child(_impact_fx)

func _make_splash(amount: int, power: float) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.amount = amount
	p.one_shot = true
	p.explosiveness = 0.85
	p.lifetime = 0.9
	p.emitting = false
	var pm := ParticleProcessMaterial.new()
	pm.direction = Vector3(0, 1, 0)
	pm.spread = 34.0
	pm.initial_velocity_min = 2.6 * power
	pm.initial_velocity_max = 5.2 * power
	pm.gravity = Vector3(0, -9.5, 0)
	pm.scale_min = 0.03
	pm.scale_max = 0.075
	pm.color = Color(0.92, 0.97, 1.0, 0.9)
	p.process_material = pm
	var quad := QuadMesh.new()
	quad.size = Vector2(0.06, 0.06)
	var qm := StandardMaterial3D.new()
	qm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	qm.albedo_color = Color(0.92, 0.97, 1.0, 0.9)
	qm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	qm.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	quad.material = qm
	p.draw_pass_1 = quad
	return p

## 扩散光环（出水涟漪/笑声声波共用）：扁环从 Boss 向外扩
func _spawn_ring(color: Color, max_r: float, dur: float, y: float, thick := 0.05) -> void:
	var mi := MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = 0.94
	tm.outer_radius = 1.0
	mi.mesh = tm
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = color
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	mi.position = Vector3(0, y, 0)
	mi.scale = Vector3(0.5, thick / 0.06, 0.5)
	_rings.append({"node": mi, "t": 0.0, "dur": dur, "max_r": max_r, "alpha": color.a})

func _update_rings(delta: float) -> void:
	for i in range(_rings.size() - 1, -1, -1):
		var r: Dictionary = _rings[i]
		r["t"] = float(r["t"]) + delta
		var k: float = clampf(float(r["t"]) / float(r["dur"]), 0.0, 1.0)
		var node := r["node"] as MeshInstance3D
		var rad := lerpf(0.5, float(r["max_r"]), 1.0 - pow(1.0 - k, 2.0))
		node.scale.x = rad
		node.scale.z = rad
		var mat := node.material_override as StandardMaterial3D
		mat.albedo_color.a = float(r["alpha"]) * (1.0 - k)
		if k >= 1.0:
			node.queue_free()
			_rings.remove_at(i)

func _mk_snd(path: String, vol: float) -> AudioStreamPlayer3D:
	var p := AudioStreamPlayer3D.new()
	p.stream = load(path)
	p.volume_db = vol
	p.max_distance = 90.0
	add_child(p)
	return p

func _build_audio() -> void:
	_snd_splash = _mk_snd("res://audio/boss_splash.wav", -8.0)
	_snd_scoop = _mk_snd("res://audio/boss_scoop.wav", -10.0)
	_snd_hit = _mk_snd("res://audio/boss_hit.wav", -9.0)
	_snd_laugh = _mk_snd("res://audio/boss_laugh.wav", -5.0)

# ---------------------------------------------------------------- 姿态工具
func _set_mouth_open(v: float) -> void:
	_mouth_open = clampf(v, 0.0, 1.0)
	_jaw.rotation.x = _mouth_open * 0.80 # 下巴段下摆
	_mouth_cavity.scale = Vector3(0.30, 0.018 + _mouth_open * 0.155, 0.07) # 口腔张开
	_mouth_teeth.visible = _mouth_open > 0.12
	_mouth_tongue.visible = _mouth_open > 0.35

func _set_eyes_shut(shut: bool) -> void:
	_eyes_shut = shut

func _arm_pose(arm: Node3D, side: float, rx: float, rz: float) -> void:
	arm.rotation.x = rx
	arm.rotation.z = side * 0.13 + rz

func _arms_rest() -> void:
	_arm_pose(_arm_l, -1.0, 0.0, 0.0)
	_arm_pose(_arm_r, 1.0, 0.0, 0.0)

func _arms_belly() -> void:
	# 捧肚：双臂前抬内收，手贴到肚皮前下方（按新体型半径校准，防手陷进肚子）
	_arm_pose(_arm_l, -1.0, -0.62, 0.34)
	_arm_pose(_arm_r, 1.0, -0.62, -0.34)

# ---------------------------------------------------------------- 触发与受击
func _start_laugh() -> void:
	_state = State.LAUGH_WINDUP
	_state_t = 0.0
	_slow_sent = false

func trigger_rise() -> void:
	if _state != State.HIDDEN:
		return
	_state = State.RISING
	_state_t = 0.0
	visible = true
	body.collision_layer = 2
	_snd_splash.play()
	_splash.position.y = 17.9 # 水花在水面处（此时 Boss 还在水下）
	_splash.restart()
	_spawn_ring(Color(0.95, 0.98, 1.0, 0.55), 18.0, 1.6, 17.7)
	shake.emit(0.6)
	appeared.emit()

func take_hit(_point: Vector3) -> void:
	if _state == State.HIDDEN or _state == State.RISING or _state == State.DYING or _state == State.GONE:
		return
	_hp -= 1
	_squash_v -= 3.4
	_snd_hit.play()
	hp_changed.emit(_hp, MAX_HP)
	if _hp <= 0:
		_state = State.DYING
		_state_t = 0.0
		_set_mouth_open(0.55)
		_snd_splash.play()
		_splash.position.y = 4.7
		_splash.restart()

func reset_hp() -> void:
	_hp = MAX_HP
	hp_changed.emit(_hp, MAX_HP)

func is_active() -> bool:
	return _state != State.HIDDEN and _state != State.GONE

# ---------------------------------------------------------------- 主循环
func _process(delta: float) -> void:
	if _debug_frozen or _state == State.HIDDEN or _state == State.GONE:
		_update_rings(delta)
		return
	_time += delta
	_state_t += delta
	_update_rings(delta)
	_update_squash(delta)
	_update_projectile(delta)
	match _state:
		State.RISING:
			var k := clampf(_state_t / RISE_TIME, 0.0, 1.0)
			position.y = lerpf(-17.7, _stand_y, 1.0 - pow(1.0 - k, 3.0))
			_splash.position.y = -position.y + 0.2
			_splash_small.position.y = -position.y + 0.15
			_set_mouth_open(0.25 * sin(k * PI))
			if _state_t > 0.8 and _state_t - delta <= 0.8:
				_splash_small.restart()
			if k >= 1.0:
				_state = State.IDLE
				_state_t = 0.0
				_throw_next = _time + _rng.randf_range(3.5, 5.0)
				_laugh_next = _time + 2.4 # 出场后不久先笑一次
				_set_mouth_open(0.0)
		State.IDLE:
			_idle_anim(delta)
			_face_player(delta, 1.4)
			if _time >= _laugh_next:
				_start_laugh()
			elif _time >= _throw_next:
				if _player_dist() <= THROW_RANGE:
					_state = State.SCOOP
					_state_t = 0.0
					_snd_scoop.play()
				else:
					_throw_next = _time + 1.0
		State.SCOOP:
			var k1 := clampf(_state_t / 0.55, 0.0, 1.0)
			_lean.rotation.x = 0.38 * sin(k1 * PI * 0.5)
			_arm_pose(_arm_r, 1.0, -0.5 * k1, 0.0)
			if _state_t >= 0.55:
				_state = State.RAISE
				_state_t = 0.0
				_rock_hand.visible = true
				_splash_small.global_position = _hand_r.global_position + Vector3(0, 0.4, 0)
				_splash_small.restart()
		State.RAISE:
			_lean.rotation.x = lerpf(_lean.rotation.x, 0.0, delta * 6.0)
			var k2 := clampf(_state_t / 0.9, 0.0, 1.0)
			_arm_pose(_arm_r, 1.0, lerpf(-0.5, -2.95, _ease_out(k2)), 0.0)
			_face_player(delta, 2.2)
			if _state_t >= 0.9:
				_state = State.THROW
				_state_t = 0.0
				_launch_rock()
		State.THROW:
			var k3 := clampf(_state_t / 0.28, 0.0, 1.0)
			_arm_pose(_arm_r, 1.0, lerpf(-2.95, -1.15, _ease_out(k3)), 0.0)
			if _state_t >= 0.3:
				_state = State.IDLE
				_state_t = 0.0
				_arms_rest()
				_throw_next = _time + _rng.randf_range(4.0, 6.0)
		State.LAUGH_WINDUP:
			var k4 := clampf(_state_t / LAUGH_WINDUP, 0.0, 1.0)
			_arms_belly()
			_lean.rotation.x = -0.16 * k4
			_set_mouth_open(0.35 * k4)
			if _state_t >= LAUGH_WINDUP:
				_state = State.LAUGH
				_state_t = 0.0
				_snd_laugh.play()
				if not _slow_sent:
					_slow_sent = true
					if _player_dist() <= LAUGH_RANGE:
						slow_player.emit(0.45, 3.5)
		State.LAUGH:
			_laugh_anim()
			if _state_t >= LAUGH_TIME:
				_state = State.RECOVER
				_state_t = 0.0
				_set_eyes_shut(false)
		State.RECOVER:
			var k5 := clampf(_state_t / 0.5, 0.0, 1.0)
			_lean.rotation.x = lerpf(-0.30, 0.0, k5)
			_set_mouth_open(1.0 - k5)
			_arms_rest()
			if _state_t >= 0.5:
				_state = State.IDLE
				_state_t = 0.0
				_laugh_next = _time + _rng.randf_range(14.0, 18.0)
		State.DYING:
			_lean.rotation.z = sin(_state_t * 5.0) * 0.10 * minf(_state_t, 1.0)
			_lean.rotation.x = -0.12 * minf(_state_t, 1.0)
			position.y = _stand_y - maxf(0.0, _state_t - 0.5) * 5.7
			_ring_timer -= delta
			if _ring_timer <= 0.0 and _state_t < 2.8:
				_ring_timer = 0.4
				_spawn_ring(Color(0.95, 0.98, 1.0, 0.5), 16.0, 1.4, -position.y)
			if _state_t >= 3.4:
				_state = State.GONE
				visible = false
				body.collision_layer = 0
				died.emit()
	# 待机涟漪
	if _state != State.HIDDEN and _state != State.GONE and _state != State.RISING and not _on_land:
		_apply_eye_scale(delta)
		_ring_timer -= delta
		if _ring_timer <= 0.0:
			_ring_timer = 1.6
			_spawn_ring(Color(0.95, 0.98, 1.0, 0.30), 12.0, 1.8, 4.88)

func _idle_anim(delta: float) -> void:
	# 水面起伏 + 呼吸 + 眨眼
	position.y = _base_y + sin(_time * 0.9) * 0.045
	_lean.rotation.z = sin(_time * 0.6) * 0.012
	_lean.rotation.x = sin(_time * 0.45) * 0.008
	var br := 1.0 + sin(_time * 1.5) * 0.018
	_body_mi.scale = Vector3(br, 1.0, br) # 呼吸：整个躯干微微起伏（肚皮已是顶点色，不能单独缩放）
	_blink_t -= delta
	if _blink_t <= 0.0:
		_blink_t = _rng.randf_range(2.4, 4.6)
		_eyes_shut = true
		get_tree().create_timer(0.13).timeout.connect(func() -> void: _eyes_shut = false)

func _apply_eye_scale(delta: float) -> void:
	var target := 0.10 if _eyes_shut else 1.0
	for e in [_eye_l, _eye_r]:
		var s := (e as Node3D).scale
		s.y = lerpf(s.y, target, clampf(delta * 22.0, 0.0, 1.0))
		(e as Node3D).scale = s

func _laugh_anim() -> void:
	# 与 boss_laugh.wav 同步的 2.9 秒：嘴最大、头后仰、闭眼、浑身抖、肚子颤、声波圈
	var t := _state_t
	var env := clampf(t / 0.25, 0.0, 1.0) * clampf((LAUGH_TIME - t) / 0.4, 0.0, 1.0)
	_set_mouth_open(env)
	_set_eyes_shut(true)
	_apply_eye_scale(0.05)
	_lean.rotation.x = -0.30 * env
	_lean.position.x = sin(t * 41.0) * 0.012 * env
	_lean.rotation.z = sin(t * 33.0) * 0.010 * env
	var jig := 1.0 + sin(t * 47.0) * 0.045 * env
	_body_mi.scale = Vector3(1.0 + (jig - 1.0) * 0.45, 1.0, 1.0 + (jig - 1.0) * 0.45) # 大笑肚颤：躯干横向微颤
	_arms_belly()
	if int(t / 0.48) != int((t - 0.016) / 0.48):
		_spawn_ring(Color(1.0, 0.85, 0.4, 0.5), 16.0, 1.5, 7.9)

func _update_squash(delta: float) -> void:
	# 弹簧压扁：受击时 _squash_v 给负冲量。子步进积分——低帧率下单步欧拉会发散、把身体钉在压扁钳位上
	var steps := clampi(int(ceil(delta / 0.0166)), 1, 10)
	var h := delta / float(steps)
	for i in steps:
		_squash_v += (-_squash_x * 90.0 - _squash_v * 9.0) * h
		_squash_x = clampf(_squash_x + _squash_v * h, -0.22, 0.22)
	var sy := 1.0 + _squash_x
	_squash.scale = Vector3(1.0 - _squash_x * 0.7, sy, 1.0 - _squash_x * 0.7) * 5.1 # 整体放大：总高 3.22→约 16.4m（巨型）

func _face_player(delta: float, speed: float) -> void:
	if _player == null:
		return
	var to_p := _player.global_position - global_position
	var target := atan2(to_p.x, to_p.z)
	_yaw = lerp_angle(_yaw, target, clampf(delta * speed, 0.0, 1.0))
	rotation.y = _yaw

func _player_dist() -> float:
	if _player == null:
		return 999.0
	return Vector2(_player.global_position.x - global_position.x, _player.global_position.z - global_position.z).length()

func _ease_out(x: float) -> float:
	return 1.0 - pow(1.0 - x, 3.0)

# ---------------------------------------------------------------- 石头投掷
func _launch_rock() -> void:
	_rock_hand.visible = false
	if _rock == null:
		_rock = _make_rock(1.22) # 投掷石头直径约 2.4m（与手里那块的世界尺寸一致：0.24×5.1）
		add_child(_rock)
	_rock.visible = true
	var start := _hand_r.global_position
	_rock.global_position = start
	var target := _player.global_position + Vector3(0, 0.4, 0)
	var flat := Vector2(target.x - start.x, target.z - start.z).length()
	var t := clampf(flat / 15.0, 0.75, 1.5)
	_rock_vel = Vector3((target.x - start.x) / t, (target.y - start.y) / t + 0.5 * GRAV * t, (target.z - start.z) / t)
	_rock_active = true

func _update_projectile(delta: float) -> void:
	if not _rock_active or _rock == null:
		return
	_rock_vel.y -= GRAV * delta
	_rock.global_position += _rock_vel * delta
	_rock.rotation.x += delta * 6.0
	_rock.rotation.z += delta * 4.0
	var p := _rock.global_position
	var ground := maxf(_hf.height_at(p.x, p.z), 0.0)
	if p.y <= ground + 0.18:
		_rock_active = false
		_rock.visible = false
		_impact_fx.global_position = p
		_impact_fx.restart()
		if _player:
			var d := Vector2(_player.global_position.x - p.x, _player.global_position.z - p.z).length()
			if d <= 3.4 and absf(_player.global_position.y - p.y) < 3.4:
				damage_player.emit(ROCK_DAMAGE)
				shake.emit(0.5)

# ---------------------------------------------------------------- 截图调试
func debug_set_active() -> void:
	_state = State.IDLE
	_state_t = 0.0
	visible = true
	body.collision_layer = 2
	position.y = _stand_y
	_throw_next = 1e9 # 截图待机：不自主攻击/大笑
	_laugh_next = 1e9
	_arms_rest()
	_set_mouth_open(0.0)

func debug_start_rise() -> void:
	_state = State.RISING
	_state_t = 0.0
	visible = true
	_debug_frozen = true
	_state_t = 1.15
	position.y = lerpf(-17.7, _stand_y, 1.0 - pow(1.0 - 1.15 / RISE_TIME, 3.0))
	_splash.restart()
	_spawn_ring(Color(0.95, 0.98, 1.0, 0.55), 5.0, 1.6, -position.y)

func debug_force_laugh() -> void:
	debug_set_active()
	_state = State.LAUGH
	_state_t = 1.3
	_debug_frozen = true
	_laugh_anim()
	_spawn_ring(Color(1.0, 0.85, 0.4, 0.5), 16.0, 1.5, 7.9)
	_rings[_rings.size() - 1]["t"] = 0.55

func debug_force_throw() -> void:
	debug_set_active()
	_state = State.RAISE
	_debug_frozen = true
	_rock_hand.visible = true
	_arm_pose(_arm_r, 1.0, -2.95, 0.0)
	_face_player(10.0, 10.0)

func debug_set_hp(v: int) -> void:
	_hp = v

func debug_place_on_land(ground_pos: Vector3) -> void:
	position = ground_pos
	var to_spawn := Vector3(HeightField.SPAWN_POS.x, 0, HeightField.SPAWN_POS.y) - ground_pos
	_yaw = atan2(to_spawn.x, to_spawn.z)
	rotation.y = _yaw
	debug_set_active()
	position.y = ground_pos.y
	_base_y = ground_pos.y
	_on_land = true
