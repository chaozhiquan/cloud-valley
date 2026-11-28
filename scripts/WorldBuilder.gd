class_name WorldBuilder
extends RefCounted
## 程序化构建整个世界：地形/湖水/云仍为代码生成；植被/岩石/花草改用
## Kenney Nature Kit（CC0，见 assets/models/LICENSES/）的 GLB 模型：
## 导入网格按材质名重映射成本场景的配色、烘焙为顶点色后走 MultiMesh 实例化。

const SEG := 160 ## 地形分段数（161x161 顶点 ≈ 26k 顶点 / 51k 三角）
const TREE_PINE_COUNT := 205
const TREE_LEAF_COUNT := 145
const ROCK_COUNT := 80

const MODEL_DIR := "res://assets/models/kenney/"

## Kenney 调色板名 → 本场景配色（原包是青蓝绿，与本地形深绿系打架，按名换色）
const PALETTE := {
	"leafsDark": Color(0.13, 0.36, 0.16),
	"leafsGreen": Color(0.23, 0.51, 0.20),
	"leafs": Color(0.23, 0.51, 0.20),
	"woodBarkDark": Color(0.30, 0.19, 0.11),
	"woodBark": Color(0.40, 0.26, 0.15),
	"dirt": Color(0.46, 0.44, 0.42),
	"grass": Color(0.36, 0.58, 0.26),
	"colorRed": Color(0.78, 0.32, 0.30),
	"colorYellow": Color(0.92, 0.70, 0.25),
	"colorPurple": Color(0.50, 0.40, 0.70),
	"colorWhite": Color(0.92, 0.90, 0.85),
	"_defaultMat": Color(0.38, 0.55, 0.30),
}

var tree_positions: Array[Vector3] = []

var _mat_vc: StandardMaterial3D
var _model_cache: Dictionary = {}

func _init() -> void:
	_mat_vc = StandardMaterial3D.new()
	_mat_vc.vertex_color_use_as_albedo = true
	_mat_vc.roughness = 0.95
	_mat_vc.albedo_color = Color.WHITE

# ---------------------------------------------------------------- 地形
func build_terrain(hf: HeightField) -> Node3D:
	var root := Node3D.new()
	root.name = "Terrain"
	var step := HeightField.SIZE / SEG
	var n := SEG + 1
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	verts.resize(n * n)
	normals.resize(n * n)
	colors.resize(n * n)
	for j in n:
		for i in n:
			var x := -HeightField.HALF + i * step
			var z := -HeightField.HALF + j * step
			var idx := j * n + i
			var h := hf.height_at(x, z)
			verts[idx] = Vector3(x, h, z)
			normals[idx] = hf.normal_at(x, z)
			colors[idx] = hf.color_at(x, z)
	for j in SEG:
		for i in SEG:
			var a := j * n + i
			var b := a + 1
			var c := a + n
			var d := c + 1
			indices.append_array([a, b, c, b, d, c]) # Godot 前面=顺时针（自上而下看），绕序反了会被剔除/射线不中
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = _mat_vc
	root.add_child(mi)
	# 碰撞：与可见网格同一份三角面（HeightMapShape3D 缩放后射线/碰撞只覆盖 1/4 象限，实测弃用）
	var faces := PackedVector3Array()
	faces.resize(indices.size())
	for k in indices.size():
		faces[k] = verts[indices[k]]
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(faces)
	var col := CollisionShape3D.new()
	col.shape = shape
	var body := StaticBody3D.new()
	body.name = "TerrainBody"
	body.add_child(col)
	root.add_child(body)
	return root

# ---------------------------------------------------------------- 湖水
func build_water() -> MeshInstance3D:
	var pm := PlaneMesh.new()
	pm.size = Vector2(150, 150)
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/water.gdshader")
	pm.material = mat
	var mi := MeshInstance3D.new()
	mi.mesh = pm
	mi.position = Vector3(HeightField.LAKE_CENTER.x, HeightField.WATER_Y, HeightField.LAKE_CENTER.y)
	mi.name = "Lake"
	return mi

# ---------------------------------------------------------------- 模型加载（烘焙顶点色）
## 载入 Kenney GLB，把每个 surface 按其材质名查 PALETTE 得到颜色，
## 全部 surface 合并成一张带顶点色的 ArrayMesh（保留导入节点的整体变换）。
func load_model_mesh(file_name: String) -> ArrayMesh:
	if _model_cache.has(file_name):
		return _model_cache[file_name]
	var ps := load(MODEL_DIR + file_name) as PackedScene
	var result: ArrayMesh = null
	if ps != null:
		var inst := ps.instantiate()
		var a := _new_arrays()
		_bake_node(inst, Transform3D.IDENTITY, a)
		if a["v"].size() > 0:
			result = _finish_mesh(a)
		inst.free()
	_model_cache[file_name] = result
	return result

func _bake_node(node: Node, parent_xf: Transform3D, a: Dictionary) -> void:
	var xf := parent_xf
	if node is Node3D:
		xf = parent_xf * (node as Node3D).transform
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		var mesh := mi.mesh
		for s in mesh.get_surface_count():
			var mat := mesh.surface_get_material(s)
			var mat_name := ""
			if mat != null:
				mat_name = mat.resource_name
			var tint: Color = PALETTE.get(mat_name, Color(0.5, 0.5, 0.5))
			if mat_name == "" and mat is StandardMaterial3D:
				tint = (mat as StandardMaterial3D).albedo_color
			_append_surface(a, mesh, s, xf, tint)
	for c in node.get_children():
		_bake_node(c, xf, a)

func _append_surface(arrays: Dictionary, src: Mesh, surf: int, xf: Transform3D, tint: Color) -> void:
	var sa := src.surface_get_arrays(surf)
	var sv: PackedVector3Array = sa[Mesh.ARRAY_VERTEX]
	var sn: PackedVector3Array = sa[Mesh.ARRAY_NORMAL]
	var si: PackedInt32Array = sa[Mesh.ARRAY_INDEX]
	var base: int = arrays["v"].size()
	var nb := xf.basis.inverse().transposed()
	for k in sv.size():
		arrays["v"].append(xf * sv[k])
		arrays["n"].append((nb * sn[k]).normalized() if sn.size() == sv.size() else Vector3.UP)
		arrays["c"].append(tint)
	if si.size() > 0:
		for k in si.size():
			arrays["i"].append(base + si[k])
	else:
		for k in sv.size():
			arrays["i"].append(base + k)

func _finish_mesh(arrays: Dictionary) -> ArrayMesh:
	var out: Array = []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = arrays["v"]
	out[Mesh.ARRAY_NORMAL] = arrays["n"]
	out[Mesh.ARRAY_COLOR] = arrays["c"]
	out[Mesh.ARRAY_INDEX] = arrays["i"]
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, out)
	return m

func _new_arrays() -> Dictionary:
	return {"v": PackedVector3Array(), "n": PackedVector3Array(), "c": PackedColorArray(), "i": PackedInt32Array()}


# ---------------------------------------------------------------- Quaternius（CC0）烘焙：按 albedo 分类重着色
const QUAT_DIR := "res://assets/models/quaternius/"

# POLYGON 风高饱和黄绿系（试验区定版配方，全图推广）
const LEAF_LIGHT := Color(0.55, 0.80, 0.25)
const LEAF_FRESH := Color(0.34, 0.72, 0.20)
const LEAF_DEEP := Color(0.17, 0.49, 0.15)
const LEAF_PINE := Color(0.24, 0.58, 0.19)
const LEAF_AUTUMN := Color(0.82, 0.62, 0.17)
const Q_BARK := Color(0.40, 0.27, 0.16)
const Q_BARK_WHITE := Color(0.87, 0.86, 0.80)
const Q_BERRY := Color(0.78, 0.18, 0.20)
const Q_ROCK := Color(0.56, 0.52, 0.46)
const Q_DARK := Color(0.30, 0.30, 0.30)

const GRASS_TOTAL := 30000 # 全图草丛上限（自生成草簇 28 tris/株，30000 株 ≈ 84 万 tris，手机友好）
const TREE_TOTAL := 430

var _quat_cache: Dictionary = {}

func _quat_tint_for(albedo: Color, leaf_tint: Color) -> Color:
	var mx := maxf(albedo.r, maxf(albedo.g, albedo.b))
	var mn := minf(albedo.r, minf(albedo.g, albedo.b))
	var sat := mx - mn
	if albedo.g >= albedo.r and albedo.g >= albedo.b and sat > 0.04:
		return leaf_tint
	if albedo.r > 0.5 and albedo.g < 0.25:
		return Q_BERRY
	if mx > 0.65 and sat < 0.06:
		return Q_BARK_WHITE
	if sat < 0.06:
		return Q_DARK if mx < 0.3 else Q_ROCK
	return Q_BARK

func load_quaternius_mesh(file_name: String, leaf_tint: Color) -> ArrayMesh:
	var key := file_name + "|" + str(leaf_tint)
	if _quat_cache.has(key):
		return _quat_cache[key]
	var ps := load(QUAT_DIR + file_name) as PackedScene
	var result: ArrayMesh = null
	if ps != null:
		var inst := ps.instantiate()
		var a := _new_arrays()
		_bake_node_albedo(inst, Transform3D.IDENTITY, a, leaf_tint)
		if a["v"].size() > 0:
			result = _finish_mesh(a)
		inst.free()
	_quat_cache[key] = result
	return result

func _bake_node_albedo(node: Node, parent_xf: Transform3D, a: Dictionary, leaf_tint: Color) -> void:
	var xf := parent_xf
	if node is Node3D:
		xf = parent_xf * (node as Node3D).transform
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		var mesh := mi.mesh
		if mesh:
			for s in mesh.get_surface_count():
				var mat := mesh.surface_get_material(s)
				var albedo := Color(0.5, 0.5, 0.5)
				if mat is StandardMaterial3D:
					albedo = (mat as StandardMaterial3D).albedo_color
				_append_surface(a, mesh, s, xf, _quat_tint_for(albedo, leaf_tint))
	for c in node.get_children():
		_bake_node_albedo(c, xf, a, leaf_tint)

## 程序化草簇：7 片宽叶放射（基部深→叶尖亮的顶点色渐变），剪影宽大、稀疏时也读作草团
func _make_grass_mesh(tint: Color) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 777 + int(tint.r * 1000.0) + int(tint.g * 100.0)
	var a := _new_arrays()
	var base_i := 0
	for blade in 7:
		var ang := float(blade) / 7.0 * TAU + rng.randf_range(-0.25, 0.25)
		var dir := Vector3(cos(ang), 0, sin(ang))
		var side := Vector3(-sin(ang), 0, cos(ang))
		var tilt := rng.randf_range(0.22, 0.48)
		var hgt := rng.randf_range(0.55, 0.85)
		var hw := rng.randf_range(0.05, 0.085)
		var p0 := Vector3(0, -0.28, 0) # 基部埋入地下 0.28：吸收地形网格与解析高度的偏差，防整簇下沉消失
		var p1 := dir * (tilt * hgt * 0.45) + Vector3(0, hgt * 0.55, 0)
		var p2 := dir * (tilt * hgt) + Vector3(0, hgt, 0)
		var nrm := Vector3(dir.x, 0.4, dir.z).normalized()
		var c0 := tint * 0.5
		var c1 := tint * 0.85
		var c2 := Color(minf(tint.r * 1.2, 1.0), minf(tint.g * 1.15, 1.0), tint.b * 1.1)
		var rows := [
			[p0 - side * hw, c0], [p0 + side * hw, c0],
			[p1 - side * hw * 0.55, c1], [p1 + side * hw * 0.55, c1],
			[p2, c2],
		]
		for r in rows:
			a["v"].append(r[0])
			a["n"].append(nrm)
			a["c"].append(r[1])
		for idx in [0, 1, 2, 1, 3, 2, 2, 3, 4]:
			a["i"].append(base_i + idx)
		base_i += 5
	return _finish_mesh(a)

func _pick_weighted(rng: RandomNumberGenerator, weights: Array) -> int:
	var total := 0.0
	for w in weights:
		total += float(w)
	var r := rng.randf() * total
	for i in weights.size():
		r -= float(weights[i])
		if r <= 0.0:
			return i
	return weights.size() - 1

func _ground_ok(hf: HeightField, x: float, z: float, h_min: float, h_max: float, slope_max: float) -> bool:
	var h := hf.height_at(x, z)
	if h < h_min or h > h_max:
		return false
	return hf.slope_at(x, z) <= slope_max

func _spawn_clear(x: float, z: float, dist: float) -> bool:
	return Vector2(x - HeightField.SPAWN_POS.x, z - HeightField.SPAWN_POS.y).length() < dist

func _corridor_clear(hf: HeightField, x: float, z: float) -> bool:
	var st := hf.segment_t(x, z)
	return st > 0.02 and st < 0.98 and hf.segment_dist(x, z) < 15.0


# ---------------------------------------------------------------- 散布
func _make_multimesh(mesh: Mesh, transforms: Array[Transform3D], colors: Array[Color], shadow: bool) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = mesh
	mm.instance_count = transforms.size()
	for i in transforms.size():
		mm.set_instance_transform(i, transforms[i])
		mm.set_instance_color(i, colors[i])
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = _mat_vc
	if not shadow:
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mmi

func _tint(rng: RandomNumberGenerator, lo := 0.88, hi := 1.05) -> Color:
	return Color(rng.randf_range(lo, hi), rng.randf_range(lo, hi), rng.randf_range(lo - 0.04, hi))

func scatter(hf: HeightField, rng: RandomNumberGenerator) -> Node3D:
	var root := Node3D.new()
	root.name = "Vegetation"
	tree_positions.clear()
	var total := 0

	# ============ 树：Quaternius（6 色变体）+ Kenney（4 变体），成簇 3–7 棵 ============
	var tree_defs := [
		{"mesh": load_quaternius_mesh("CommonTree_1.fbx", LEAF_FRESH), "s": 2.25, "w": 3.0, "sink": 0.06, "boost": Color(1, 1, 1)},
		{"mesh": load_quaternius_mesh("CommonTree_2.fbx", LEAF_LIGHT), "s": 1.90, "w": 3.0, "sink": 0.06, "boost": Color(1, 1, 1)},
		{"mesh": load_quaternius_mesh("BirchTree_1.fbx", LEAF_LIGHT), "s": 1.70, "w": 2.0, "sink": 0.06, "boost": Color(1, 1, 1)},
		{"mesh": load_quaternius_mesh("PineTree_1.fbx", LEAF_PINE), "s": 2.10, "w": 2.0, "sink": 0.06, "boost": Color(1, 1, 1)},
		{"mesh": load_quaternius_mesh("PineTree_2.fbx", LEAF_DEEP), "s": 1.80, "w": 2.0, "sink": 0.06, "boost": Color(1, 1, 1)},
		{"mesh": load_quaternius_mesh("CommonTree_1.fbx", LEAF_AUTUMN), "s": 2.10, "w": 1.0, "sink": 0.06, "boost": Color(1, 1, 1)},
		{"mesh": load_model_mesh("tree_oak.glb"), "s": 5.5, "w": 2.0, "sink": 0.10, "boost": Color(1.10, 1.06, 0.86)},
		{"mesh": load_model_mesh("tree_detailed.glb"), "s": 5.4, "w": 2.0, "sink": 0.10, "boost": Color(1.10, 1.06, 0.86)},
		{"mesh": load_model_mesh("tree_pineDefaultA.glb"), "s": 5.5, "w": 2.0, "sink": 0.10, "boost": Color(1.10, 1.06, 0.86)},
		{"mesh": load_model_mesh("tree_pineTallA.glb"), "s": 6.1, "w": 1.0, "sink": 0.10, "boost": Color(1.10, 1.06, 0.86)},
	]
	var tree_weights: Array = []
	var tree_xf: Array = []
	var tree_col: Array = []
	var under_xf: Array = [] # 树下草窝：每棵树脚边补一圈草簇，保证林下不秃（不占分区配额）
	var under_col: Array = []
	for d in tree_defs:
		tree_weights.append(d["w"])
		tree_xf.append([])
		tree_col.append([])
	var tree_count := 0
	var cattempts := 0
	while tree_count < TREE_TOTAL and cattempts < 400:
		cattempts += 1
		var cx := rng.randf_range(-185.0, 185.0)
		var cz := rng.randf_range(-185.0, 185.0)
		if not _ground_ok(hf, cx, cz, 1.3, 27.0, 0.32):
			continue
		if _spawn_clear(cx, cz, 13.0) or _corridor_clear(hf, cx, cz):
			continue
		var n := rng.randi_range(3, 7)
		for k in n:
			if tree_count >= TREE_TOTAL:
				break
			var x := cx + rng.randf_range(-5.5, 5.5)
			var z := cz + rng.randf_range(-5.5, 5.5)
			if absf(x) > 190.0 or absf(z) > 190.0:
				continue
			if not _ground_ok(hf, x, z, 1.3, 27.0, 0.38):
				continue
			if _spawn_clear(x, z, 11.0) or _corridor_clear(hf, x, z):
				continue
			var ok := true
			for q in tree_positions:
				if Vector2(x - q.x, z - q.z).length() < 2.3:
					ok = false
					break
			if not ok:
				continue
			var di := _pick_weighted(rng, tree_weights)
			var def: Dictionary = tree_defs[di]
			var h := hf.height_at(x, z)
			var sc: float = def["s"] * rng.randf_range(0.85, 1.2)
			(tree_xf[di] as Array).append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * sc), Vector3(x, h - float(def["sink"]), z)))
			var b: Color = def["boost"]
			var jt := _tint(rng)
			(tree_col[di] as Array).append(Color(b.r * jt.r, b.g * jt.g, b.b * jt.b))
			tree_positions.append(Vector3(x, h, z))
			tree_count += 1
			for u in 7:
				var ux := x + rng.randf_range(-2.3, 2.3)
				var uz := z + rng.randf_range(-2.3, 2.3)
				var uh := hf.height_at(ux, uz)
				if uh < 0.6:
					continue
				var ub := Basis(Vector3.UP, rng.randf() * TAU)
				under_xf.append(Transform3D(ub.scaled(Vector3(rng.randf_range(0.9, 1.4), rng.randf_range(0.95, 1.4), rng.randf_range(0.9, 1.4))), Vector3(ux, uh + 0.05, uz)))
				under_col.append(_tint(rng, 0.92, 1.08))
	for di in tree_defs.size():
		var xfs: Array[Transform3D] = []
		xfs.assign(tree_xf[di])
		var cols: Array[Color] = []
		cols.assign(tree_col[di])
		if xfs.size() > 0:
			root.add_child(_make_multimesh(tree_defs[di]["mesh"], xfs, cols, true))
			total += xfs.size()

	# ============ 岩石：Kenney 3 变体（原规则）+ Quaternius Rock_1 ============
	var rock_variants := [
		{"mesh": load_model_mesh("rock_smallA.glb"), "base": 2.6},
		{"mesh": load_model_mesh("rock_largeA.glb"), "base": 3.4},
		{"mesh": load_model_mesh("rock_largeB.glb"), "base": 2.8},
	]
	var rock_xf: Array = [[], [], []]
	var rock_col: Array = [[], [], []]
	var attempts := 0
	var placed := 0
	while placed < ROCK_COUNT and attempts < ROCK_COUNT * 60:
		attempts += 1
		var x := rng.randf_range(-190.0, 190.0)
		var z := rng.randf_range(-190.0, 190.0)
		var h := hf.height_at(x, z)
		if h < 0.4 or h > 45.0:
			continue
		if hf.slope_at(x, z) > 0.62:
			continue
		var vi := placed % 3
		var base: float = rock_variants[vi]["base"]
		var s := Vector3(base * rng.randf_range(0.55, 1.5), base * rng.randf_range(0.5, 1.05), base * rng.randf_range(0.55, 1.5))
		(rock_xf[vi] as Array).append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(s), Vector3(x, h - 0.16 * s.y, z)))
		var g := rng.randf_range(0.8, 1.03)
		(rock_col[vi] as Array).append(Color(g, g, g))
		placed += 1
	for vi in 3:
		var xfs: Array[Transform3D] = []
		xfs.assign(rock_xf[vi])
		var cols: Array[Color] = []
		cols.assign(rock_col[vi])
		if xfs.size() > 0:
			root.add_child(_make_multimesh(rock_variants[vi]["mesh"], xfs, cols, true))
			total += xfs.size()
	var qrock_mesh := load_quaternius_mesh("Rock_1.fbx", LEAF_FRESH)
	var qr_xf: Array[Transform3D] = []
	var qr_col: Array[Color] = []
	attempts = 0
	placed = 0
	while placed < 24 and attempts < 24 * 60:
		attempts += 1
		var x := rng.randf_range(-190.0, 190.0)
		var z := rng.randf_range(-190.0, 190.0)
		if not _ground_ok(hf, x, z, 0.5, 40.0, 0.6):
			continue
		var h := hf.height_at(x, z)
		var b := Basis(Vector3.UP, rng.randf() * TAU)
		b = Basis(Vector3.RIGHT, rng.randf_range(-0.12, 0.12)) * b
		qr_xf.append(Transform3D(b.scaled(Vector3.ONE * rng.randf_range(1.3, 2.4)), Vector3(x, h - 0.30, z)))
		qr_col.append(_tint(rng, 0.8, 1.0))
		placed += 1
	if qr_xf.size() > 0:
		root.add_child(_make_multimesh(qrock_mesh, qr_xf, qr_col, true))
		total += qr_xf.size()

	# ============ 花丛：湖畔/出生点簇 + 全图草甸簇，尺度放大保证草海里可见 ============
	var flower_meshes := [
		load_model_mesh("flower_redA.glb"),
		load_model_mesh("flower_yellowA.glb"),
		load_model_mesh("flower_purpleA.glb"),
	]
	var fl_xf: Array = [[], [], []]
	var fl_col: Array = [[], [], []]
	attempts = 0
	var clusters := 0
	while clusters < 88 and attempts < 88 * 60:
		attempts += 1
		var ccx := 0.0
		var ccz := 0.0
		if clusters < 58:
			var near_lake := clusters % 3 != 0
			var cx := HeightField.LAKE_CENTER.x if near_lake else HeightField.SPAWN_POS.x
			var cz := HeightField.LAKE_CENTER.y if near_lake else HeightField.SPAWN_POS.y
			var ang := rng.randf() * TAU
			var rad := rng.randf_range(24.0, 54.0) if near_lake else rng.randf_range(5.0, 36.0)
			ccx = cx + cos(ang) * rad
			ccz = cz + sin(ang) * rad
		else:
			ccx = rng.randf_range(-180.0, 180.0)
			ccz = rng.randf_range(-180.0, 180.0)
		if absf(ccx) > 190.0 or absf(ccz) > 190.0:
			continue
		var ch := hf.height_at(ccx, ccz)
		if ch < 0.8 or ch > 22.0 or hf.slope_at(ccx, ccz) > 0.20:
			continue
		clusters += 1
		var vi := rng.randi() % 3
		var in_cluster := rng.randi_range(7, 12)
		for k in in_cluster:
			var fx := ccx + rng.randf_range(-1.9, 1.9)
			var fz := ccz + rng.randf_range(-1.9, 1.9)
			var fh := hf.height_at(fx, fz)
			if fh < 0.6 or hf.slope_at(fx, fz) > 0.24:
				continue
			var sc := 0.95 * rng.randf_range(0.8, 1.2)
			(fl_xf[vi] as Array).append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * sc), Vector3(fx, fh - 0.02, fz)))
			(fl_col[vi] as Array).append(_tint(rng, 0.92, 1.06))
	for vi in 3:
		var xfs: Array[Transform3D] = []
		xfs.assign(fl_xf[vi])
		var cols: Array[Color] = []
		cols.assign(fl_col[vi])
		if xfs.size() > 0:
			root.add_child(_make_multimesh(flower_meshes[vi], xfs, cols, false))
			total += xfs.size()

	# ============ 草毯：程序化宽叶草簇三色全图密铺（分区密度，湖岸沙滩 h<0.6 不铺） ============
	var grass_meshes := [
		_make_grass_mesh(LEAF_LIGHT),
		_make_grass_mesh(LEAF_FRESH),
		_make_grass_mesh(LEAF_DEEP),
	]
	var grass_weights := [4.0, 3.5, 2.5]
	var gr_xf: Array = [[], [], []]
	var gr_col: Array = [[], [], []]
	var zone_caps := [18000, 8000, 4000] # 核心（走廊±26m）/ 中圈（±80m）/ 远圈
	var zone_counts := [0, 0, 0]
	var gaccepted := 0
	attempts = 0
	while gaccepted < GRASS_TOTAL and attempts < GRASS_TOTAL * 16:
		attempts += 1
		var x := rng.randf_range(-192.0, 192.0)
		var z := rng.randf_range(-192.0, 192.0)
		var dseg := hf.segment_dist(x, z)
		var zone := 0 if dseg < 26.0 else (1 if dseg < 80.0 else 2)
		if zone_counts[zone] >= zone_caps[zone]:
			continue
		var h := hf.height_at(x, z)
		if h < 0.6 or h > 26.0:
			continue
		if h > 20.0 and dseg > 26.0 and rng.randf() > 0.4:
			continue # 高度稀疏只针对走廊外的远山（出生点高原 h≈21.5 是核心区，不许误伤）
		if hf.slope_at(x, z) > 0.85:
			continue
		if _spawn_clear(x, z, 2.5):
			continue
		var vi := _pick_weighted(rng, grass_weights)
		var sc_xz := rng.randf_range(0.9, 1.4)
		var sc_y := rng.randf_range(0.95, 1.4)
		var b := Basis(Vector3.UP, rng.randf() * TAU)
		b = Basis(Vector3.RIGHT, rng.randf_range(-0.07, 0.07)) * b
		(gr_xf[vi] as Array).append(Transform3D(b.scaled(Vector3(sc_xz, sc_y, sc_xz)), Vector3(x, h + 0.05, z)))
		(gr_col[vi] as Array).append(_tint(rng, 0.92, 1.08))
		zone_counts[zone] += 1
		gaccepted += 1
	for vi in 3:
		var xfs: Array[Transform3D] = []
		xfs.assign(gr_xf[vi])
		var cols: Array[Color] = []
		cols.assign(gr_col[vi])
		if xfs.size() > 0:
			root.add_child(_make_multimesh(grass_meshes[vi], xfs, cols, false))
			total += xfs.size()
	# 树下草窝并入三色草网（轮流分配变体）
	if under_xf.size() > 0:
		var u_per: Array = [[], [], []]
		var uc_per: Array = [[], [], []]
		for i in under_xf.size():
			u_per[i % 3].append(under_xf[i])
			uc_per[i % 3].append(under_col[i])
		for vi in 3:
			var uxfs: Array[Transform3D] = []
			uxfs.assign(u_per[vi])
			var ucols: Array[Color] = []
			ucols.assign(uc_per[vi])
			if uxfs.size() > 0:
				root.add_child(_make_multimesh(grass_meshes[vi], uxfs, ucols, false))
				total += uxfs.size()
		gaccepted += under_xf.size()

	# ============ 灌木：Quaternius 两品 + Kenney 灌木，成团分布 ============
	var bush_defs := [
		{"mesh": load_quaternius_mesh("Bush_1.fbx", LEAF_FRESH), "s": 1.6, "sink": 0.05},
		{"mesh": load_quaternius_mesh("BushBerries_1.fbx", LEAF_DEEP), "s": 1.6, "sink": 0.05},
		{"mesh": load_quaternius_mesh("Bush_1.fbx", LEAF_LIGHT), "s": 1.6, "sink": 0.05},
		{"mesh": load_model_mesh("plant_bush.glb"), "s": 3.2, "sink": 0.04},
	]
	var bu_xf: Array = [[], [], [], []]
	var bu_col: Array = [[], [], [], []]
	attempts = 0
	var bclumps := 0
	while bclumps < 34 and attempts < 34 * 60:
		attempts += 1
		var cx := rng.randf_range(-180.0, 180.0)
		var cz := rng.randf_range(-180.0, 180.0)
		if not _ground_ok(hf, cx, cz, 1.0, 24.0, 0.4):
			continue
		if _spawn_clear(cx, cz, 10.0):
			continue
		bclumps += 1
		var n := rng.randi_range(3, 6)
		for k in n:
			var x := cx + rng.randf_range(-2.2, 2.2)
			var z := cz + rng.randf_range(-2.2, 2.2)
			if absf(x) > 190.0 or absf(z) > 190.0:
				continue
			if not _ground_ok(hf, x, z, 1.0, 24.0, 0.45):
				continue
			if _spawn_clear(x, z, 9.0):
				continue
			var di := rng.randi_range(0, bush_defs.size() - 1)
			var def: Dictionary = bush_defs[di]
			var h := hf.height_at(x, z)
			var sc: float = def["s"] * rng.randf_range(0.8, 1.3)
			(bu_xf[di] as Array).append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * sc), Vector3(x, h - float(def["sink"]), z)))
			(bu_col[di] as Array).append(_tint(rng))
	for di in bush_defs.size():
		var xfs: Array[Transform3D] = []
		xfs.assign(bu_xf[di])
		var cols: Array[Color] = []
		cols.assign(bu_col[di])
		if xfs.size() > 0:
			root.add_child(_make_multimesh(bush_defs[di]["mesh"], xfs, cols, true))
			total += xfs.size()

	print("SCATTER trees=", tree_count, " grass=", gaccepted, " zones=", zone_counts, " total=", total)
	return root


# ---------------------------------------------------------------- 云
func _make_cloud_texture(seed_v: int) -> ImageTexture:
	var w := 256
	var h := 128
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	var blobs: Array = []
	for i in 16:
		blobs.append([rng.randf_range(36.0, 220.0), rng.randf_range(44.0, 84.0), rng.randf_range(15.0, 40.0), rng.randf_range(0.4, 0.9)])
	for y in h:
		for x in w:
			var a := 0.0
			for b in blobs:
				var dx: float = (float(x) - float(b[0])) / float(b[2])
				var dy: float = (float(y) - float(b[1])) / (float(b[2]) * 0.52)
				a += float(b[3]) * exp(-(dx * dx + dy * dy) * 2.2)
			a = clampf(a, 0.0, 1.0)
			a = smoothstep(0.22, 1.0, a) * 0.55
			img.set_pixel(x, y, Color(1.0, 0.94, 0.86, a))
	return ImageTexture.create_from_image(img)

func build_clouds(rng: RandomNumberGenerator) -> Node3D:
	var root := Node3D.new()
	root.name = "Clouds"
	var texs: Array[ImageTexture] = [_make_cloud_texture(101), _make_cloud_texture(202), _make_cloud_texture(303)]
	for i in 14:
		var sp := Sprite3D.new()
		sp.texture = texs[i % texs.size()]
		sp.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		sp.shaded = false
		sp.double_sided = true
		sp.modulate = Color(1.0, 0.92, 0.82, rng.randf_range(0.45, 0.65))
		var width := rng.randf_range(70.0, 130.0)
		sp.pixel_size = width / 256.0
		var ang := rng.randf() * TAU
		var rad := rng.randf_range(60.0, 300.0)
		sp.position = Vector3(cos(ang) * rad, rng.randf_range(58.0, 100.0), sin(ang) * rad)
		sp.set_meta("drift", rng.randf_range(0.5, 1.1))
		root.add_child(sp)
	return root
