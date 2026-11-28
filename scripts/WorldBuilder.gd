class_name WorldBuilder
extends RefCounted
## 程序化构建整个世界：地形/湖水/植被/岩石/花丛/云。全部代码生成，无外部素材。

const SEG := 160 ## 地形分段数（161x161 顶点 ≈ 26k 顶点 / 51k 三角）
const TREE_PINE_COUNT := 190
const TREE_LEAF_COUNT := 130
const ROCK_COUNT := 80
const FLOWER_COUNT := 420

var tree_positions: Array[Vector3] = []

var _mat_vc: StandardMaterial3D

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

# ---------------------------------------------------------------- 网格工具
## 把一个图元网格（可带缩放/平移/顶点色）追加进累积数组
func _append_mesh(arrays: Dictionary, src: Mesh, xf: Transform3D, tint: Color) -> void:
	var sa := src.surface_get_arrays(0)
	var sv: PackedVector3Array = sa[Mesh.ARRAY_VERTEX]
	var sn: PackedVector3Array = sa[Mesh.ARRAY_NORMAL]
	var si: PackedInt32Array = sa[Mesh.ARRAY_INDEX]
	var base: int = arrays["v"].size()
	var nb := xf.basis.inverse().transposed()
	for k in sv.size():
		arrays["v"].append(xf * sv[k])
		arrays["n"].append((nb * sn[k]).normalized())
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

func _cyl(top_r: float, bot_r: float, h: float, segs: int) -> CylinderMesh:
	var c := CylinderMesh.new()
	c.top_radius = top_r
	c.bottom_radius = bot_r
	c.height = h
	c.radial_segments = segs
	c.rings = 1
	return c

func _xf(pos: Vector3, scale := Vector3.ONE, rot_y := 0.0) -> Transform3D:
	return Transform3D(Basis(Vector3.UP, rot_y).scaled(scale), pos)

# ---------------------------------------------------------------- 树/石/花 网格
func make_pine_mesh() -> ArrayMesh:
	var a := _new_arrays()
	var trunk := Color(0.24, 0.16, 0.10)
	var g1 := Color(0.16, 0.38, 0.14)
	var g2 := Color(0.19, 0.43, 0.16)
	var g3 := Color(0.24, 0.50, 0.19)
	_append_mesh(a, _cyl(0.13, 0.24, 1.8, 6), _xf(Vector3(0, 0.9, 0)), trunk)
	_append_mesh(a, _cyl(0.0, 1.9, 2.6, 8), _xf(Vector3(0, 2.8, 0)), g1)
	_append_mesh(a, _cyl(0.0, 1.45, 2.2, 8), _xf(Vector3(0, 3.9, 0)), g2)
	_append_mesh(a, _cyl(0.0, 0.95, 1.9, 8), _xf(Vector3(0, 5.0, 0)), g3)
	return _finish_mesh(a)

func make_leaf_mesh() -> ArrayMesh:
	var a := _new_arrays()
	var trunk := Color(0.24, 0.16, 0.10)
	var g1 := Color(0.26, 0.48, 0.18)
	var g2 := Color(0.31, 0.54, 0.21)
	_append_mesh(a, _cyl(0.15, 0.26, 2.3, 6), _xf(Vector3(0, 1.15, 0)), trunk)
	var s1 := SphereMesh.new()
	s1.radius = 1.6
	s1.height = 2.6
	s1.radial_segments = 8
	s1.rings = 4
	_append_mesh(a, s1, _xf(Vector3(0, 3.6, 0)), g1)
	var s2 := SphereMesh.new()
	s2.radius = 1.1
	s2.height = 1.9
	s2.radial_segments = 7
	s2.rings = 3
	_append_mesh(a, s2, _xf(Vector3(0.95, 2.9, 0.3)), g2)
	_append_mesh(a, s2, _xf(Vector3(-0.85, 3.0, -0.4)), g2)
	return _finish_mesh(a)

func make_rock_mesh() -> ArrayMesh:
	var a := _new_arrays()
	var s := SphereMesh.new()
	s.radius = 1.0
	s.height = 1.7
	s.radial_segments = 7
	s.rings = 4
	var sa := s.surface_get_arrays(0)
	var sv: PackedVector3Array = sa[Mesh.ARRAY_VERTEX]
	var sn: PackedVector3Array = sa[Mesh.ARRAY_NORMAL]
	var si: PackedInt32Array = sa[Mesh.ARRAY_INDEX]
	# 按位置哈希扰动顶点，做成不规则石块
	for k in sv.size():
		var v := sv[k]
		var hsh := sin(v.x * 12.9898 + v.y * 78.233 + v.z * 37.719) * 43758.5453
		var f: float = 0.82 + (hsh - floor(hsh)) * 0.42
		a["v"].append(Vector3(v.x * f, v.y * f * 0.72, v.z * f))
		a["n"].append(sn[k])
		a["c"].append(Color(0.46, 0.45, 0.43))
	for k in si.size():
		a["i"].append(si[k])
	return _finish_mesh(a)

func make_flower_dot_mesh() -> ArrayMesh:
	# 单颗小花点：低多边形小球，靠成簇数量取胜，不用底座
	var a := _new_arrays()
	var s := SphereMesh.new()
	s.radius = 0.055
	s.height = 0.11
	s.radial_segments = 5
	s.rings = 2
	_append_mesh(a, s, _xf(Vector3.ZERO), Color(1, 1, 1))
	return _finish_mesh(a)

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

func scatter(hf: HeightField, rng: RandomNumberGenerator) -> Node3D:
	var root := Node3D.new()
	root.name = "Vegetation"
	tree_positions.clear()

	# --- 树 ---
	var pine_xf: Array[Transform3D] = []
	var pine_col: Array[Color] = []
	var leaf_xf: Array[Transform3D] = []
	var leaf_col: Array[Color] = []
	var placed := 0
	var attempts := 0
	var want := TREE_PINE_COUNT + TREE_LEAF_COUNT
	while placed < want and attempts < want * 60:
		attempts += 1
		var x := rng.randf_range(-185.0, 185.0)
		var z := rng.randf_range(-185.0, 185.0)
		var h := hf.height_at(x, z)
		if h < 1.3 or h > 27.0:
			continue
		if hf.slope_at(x, z) > 0.30:
			continue
		if Vector2(x - HeightField.SPAWN_POS.x, z - HeightField.SPAWN_POS.y).length() < 11.0:
			continue
		# 观景走廊内不种树，保证出生点视线
		var st := hf.segment_t(x, z)
		if st > 0.02 and st < 0.98 and hf.segment_dist(x, z) < 15.0:
			continue
		var is_pine := placed < TREE_PINE_COUNT
		var sc := rng.randf_range(0.85, 1.55) if is_pine else rng.randf_range(0.8, 1.4)
		var t := Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * sc), Vector3(x, h - 0.12, z))
		var tint := Color(rng.randf_range(0.85, 1.08), rng.randf_range(0.9, 1.1), rng.randf_range(0.8, 1.0))
		if is_pine:
			pine_xf.append(t)
			pine_col.append(tint)
		else:
			leaf_xf.append(t)
			leaf_col.append(tint)
		tree_positions.append(Vector3(x, h, z))
		placed += 1
	root.add_child(_make_multimesh(make_pine_mesh(), pine_xf, pine_col, true))
	root.add_child(_make_multimesh(make_leaf_mesh(), leaf_xf, leaf_col, true))

	# --- 岩石 ---
	var rock_xf: Array[Transform3D] = []
	var rock_col: Array[Color] = []
	attempts = 0
	placed = 0
	while placed < ROCK_COUNT and attempts < ROCK_COUNT * 60:
		attempts += 1
		var x := rng.randf_range(-190.0, 190.0)
		var z := rng.randf_range(-190.0, 190.0)
		var h := hf.height_at(x, z)
		if h < 0.4 or h > 45.0:
			continue
		if hf.slope_at(x, z) > 0.62:
			continue
		var s := Vector3(rng.randf_range(0.5, 2.3), rng.randf_range(0.4, 1.4), rng.randf_range(0.5, 2.3))
		rock_xf.append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(s), Vector3(x, h - 0.25 * s.y, z)))
		var g := rng.randf_range(0.75, 1.05)
		rock_col.append(Color(g, g, g))
		placed += 1
	root.add_child(_make_multimesh(make_rock_mesh(), rock_xf, rock_col, true))

	# --- 花丛（无底座：小花点直接撒在草地上，成簇、单颗小、数量密） ---
	var dot_xf: Array[Transform3D] = []
	var dot_col: Array[Color] = []
	var palette: Array[Color] = [Color(1.0, 0.45, 0.62), Color(1.0, 0.85, 0.30), Color(1.0, 1.0, 1.0), Color(0.72, 0.52, 1.0), Color(1.0, 0.60, 0.35)]
	attempts = 0
	var clusters := 0
	while clusters < 58 and attempts < 58 * 60:
		attempts += 1
		var near_lake := clusters % 3 != 0
		var cx := HeightField.LAKE_CENTER.x if near_lake else HeightField.SPAWN_POS.x
		var cz := HeightField.LAKE_CENTER.y if near_lake else HeightField.SPAWN_POS.y
		var ang := rng.randf() * TAU
		var rad := rng.randf_range(24.0, 54.0) if near_lake else rng.randf_range(5.0, 36.0)
		var ccx := cx + cos(ang) * rad
		var ccz := cz + sin(ang) * rad
		if absf(ccx) > 190.0 or absf(ccz) > 190.0:
			continue
		var ch := hf.height_at(ccx, ccz)
		if ch < 0.8 or ch > 22.0 or hf.slope_at(ccx, ccz) > 0.20:
			continue
		clusters += 1
		var col := palette[rng.randi() % palette.size()]
		var in_cluster := rng.randi_range(14, 22)
		for k in in_cluster:
			var fx := ccx + rng.randf_range(-1.7, 1.7)
			var fz := ccz + rng.randf_range(-1.7, 1.7)
			var fh := hf.height_at(fx, fz)
			if fh < 0.6 or hf.slope_at(fx, fz) > 0.24:
				continue
			var sc := rng.randf_range(0.7, 1.3)
			var t := Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * sc), Vector3(fx, fh + 0.045, fz))
			dot_xf.append(t)
			dot_col.append(col.lerp(Color.WHITE, rng.randf_range(0.15, 0.35)))
	var dot_mm := _make_multimesh(make_flower_dot_mesh(), dot_xf, dot_col, false)
	root.add_child(dot_mm)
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
