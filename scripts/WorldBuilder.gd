class_name WorldBuilder
extends RefCounted
## 世界构建 v4：地形网格（顶点色）+ 弯月湖水面 + 3DGarden 自然包分区散布 + 云。
## 分区：中央花原（草毯/花丛/阔叶树）、东北松林坡（松林+林下）、东南弯月湖（湖畔）、
## 西北主峰（雪松/岩石）。植被全部走 MultiMesh + 风吹顶点着色器；树与石带体积碰撞。

const GARDEN := "res://assets/models/3dgarden/"

static var lite_mode := false ## 截图快速模式：关植被投影（软件渲染太慢），正式运行不受影响

var tree_positions: Array[Vector3] = [] ## 碰撞校验/调试用
var density_meshes: Array[MultiMesh] = [] ## 画质设置：可按比例增减实例数的植被（草/花）
var density_full: Array[int] = []
var shadow_nodes: Array[MultiMeshInstance3D] = [] ## 画质设置：可开关投影的树木节点

# ---------------------------------------------------------------- 地形
func build_terrain(hf: HeightField) -> MeshInstance3D:
	var seg := 160
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	for iz in seg + 1:
		for ix in seg + 1:
			var x := -HeightField.HALF + ix * (HeightField.SIZE / seg)
			var z := -HeightField.HALF + iz * (HeightField.SIZE / seg)
			verts.append(Vector3(x, hf.height_at(x, z), z))
			normals.append(hf.normal_at(x, z))
			colors.append(hf.color_at(x, z))
	for iz in seg:
		for ix in seg:
			var a := iz * (seg + 1) + ix
			var b := a + 1
			var c := a + seg + 1
			var d := c + 1
			indices.append_array([a, b, c, b, d, c]) # 绕序：自上而下顺时针为正面，反了会被剔除/射线不中
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.95
	mat.metallic = 0.0
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.name = "Terrain"
	# 碰撞：与可见网格同一份三角面（HeightMapShape3D 缩放后射线/碰撞只覆盖 1/4 象限，实测弃用）
	var faces := PackedVector3Array()
	faces.resize(indices.size())
	for k in indices.size():
		faces[k] = verts[indices[k]]
	var cshape := ConcavePolygonShape3D.new()
	cshape.set_faces(faces)
	var col := CollisionShape3D.new()
	col.shape = cshape
	var body := StaticBody3D.new()
	body.name = "TerrainBody"
	body.add_child(col)
	mi.add_child(body)
	return mi

# ---------------------------------------------------------------- 水面（弯月湖）
func build_water() -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = "Water"
	var plane := PlaneMesh.new()
	plane.size = Vector2(130.0, 130.0)
	plane.subdivide_width = 48
	plane.subdivide_depth = 48
	mi.mesh = plane
	mi.position = Vector3(HeightField.LAKE_CENTER.x, HeightField.WATER_Y, HeightField.LAKE_CENTER.y)
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode diffuse_lambert, specular_disabled;
uniform vec4 shallow_color : source_color = vec4(0.15, 0.46, 0.60, 1.0);
uniform vec4 deep_color : source_color = vec4(0.02, 0.21, 0.40, 1.0);
varying vec2 wpos;
void vertex() {
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wpos = wp.xz;
	VERTEX.y += sin(wp.x * 0.32 + TIME * 1.25) * 0.045 + cos(wp.z * 0.27 + TIME * 0.9) * 0.045;
}
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float vnoise(vec2 p) {
	vec2 i = floor(p); vec2 f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
void fragment() {
	float n = vnoise(wpos * 0.55 + vec2(TIME * 0.22, TIME * 0.13)) * 0.65
		+ vnoise(wpos * 1.7 - vec2(TIME * 0.16, 0.0)) * 0.35;
	vec3 col = mix(shallow_color.rgb, deep_color.rgb, smoothstep(0.15, 0.70, n));
	float sparkle = smoothstep(0.93, 1.0, vnoise(wpos * 3.4 + vec2(TIME * 0.7, -TIME * 0.5)));
	col += sparkle * 0.18;
	ALBEDO = col;
	ROUGHNESS = 0.55;
}
"""
	var smat := ShaderMaterial.new()
	smat.shader = shader
	mi.material_override = smat
	return mi

# ---------------------------------------------------------------- 3DGarden 模型工具
static var _wind_shader: Shader = null

## 带风吹动画的材质：按归一化高度加权摆动，相位取世界坐标（整片草原过阵风）；着色器对象全场共享，只编译一次
func _wind_material(tex: Texture2D, height_m: float, amp: float, power: float) -> ShaderMaterial:
	if _wind_shader == null:
		_wind_shader = Shader.new()
		_wind_shader.code = """
shader_type spatial;
render_mode diffuse_lambert, specular_disabled, cull_disabled;
uniform sampler2D atlas : source_color, filter_linear_mipmap;
uniform float height_m = 1.0;
uniform float sway_amp = 0.1;
uniform float sway_pow = 1.5;
void vertex() {
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float yn = clamp(VERTEX.y / height_m, 0.0, 1.0);
	float w = pow(yn, sway_pow);
	float ph = wp.x * 0.33 + wp.z * 0.27;
	float gust = sin(TIME * 0.8 + wp.x * 0.045 + wp.z * 0.032) * 0.5 + 0.5;
	float sw = sin(TIME * 1.6 + ph) * 0.6 + sin(TIME * 2.9 + ph * 1.7) * 0.4;
	vec2 dir = vec2(0.8, 0.6);
	VERTEX.xz += dir * (sw * sway_amp * w * (0.35 + 0.65 * gust));
	VERTEX.y -= abs(sw) * sway_amp * 0.25 * w;
}
void fragment() {
	vec4 tex = texture(atlas, UV);
	ALBEDO = tex.rgb * COLOR.rgb;
	ROUGHNESS = 0.9;
	SPECULAR = 0.0;
}
"""
	var m := ShaderMaterial.new()
	m.shader = _wind_shader
	m.set_shader_parameter("atlas", tex)
	m.set_shader_parameter("height_m", height_m)
	m.set_shader_parameter("sway_amp", amp)
	m.set_shader_parameter("sway_pow", power)
	return m

## 加载模型：返回 {mesh, tex, height}（网格取自实例化场景的第一个 MeshInstance3D）
func _load_model(file: String) -> Dictionary:
	var ps := load(GARDEN + file) as PackedScene
	if ps == null:
		return {}
	var inst := ps.instantiate()
	var found := _first_mesh_instance(inst)
	if found == null:
		inst.free()
		return {}
	var mi := found as MeshInstance3D
	var mesh := mi.mesh
	var tex: Texture2D = null
	if mesh.get_surface_count() > 0:
		var sm := mesh.surface_get_material(0)
		if sm is StandardMaterial3D:
			tex = (sm as StandardMaterial3D).albedo_texture
	var aabb := mesh.get_aabb()
	var out := {"mesh": mesh, "tex": tex, "height": aabb.size.y, "aabb": aabb}
	inst.free()
	return out

func _first_mesh_instance(n: Node) -> MeshInstance3D:
	if n is MeshInstance3D:
		return n as MeshInstance3D
	for c in n.get_children():
		var r := _first_mesh_instance(c)
		if r:
			return r
	return null

## 一组同模型实例 → 一个 MultiMesh 节点（shadow=true 时投真实阴影，仅树木开；density=true 的登记给画质设置缩放）
func _make_multimesh(model: Dictionary, transforms: Array, amp: float, power: float, shadow: bool = false, density: bool = false) -> MultiMeshInstance3D:
	if model.is_empty() or transforms.is_empty():
		return null
	var mesh := model["mesh"] as ArrayMesh
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = transforms.size()
	for i in transforms.size():
		mm.set_instance_transform(i, transforms[i])
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.custom_aabb = AABB(Vector3(-280, -60, -280), Vector3(560, 200, 560)) # 实例遍布全图，关掉按单体 AABB 的错误剔除
	if model["tex"] != null:
		mmi.material_override = _wind_material(model["tex"], float(model["height"]), amp, power)
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if (shadow and not lite_mode) else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if density:
		density_meshes.append(mm)
		density_full.append(transforms.size())
	if shadow:
		shadow_nodes.append(mmi)
	return mmi

func _xf(pos: Vector3, rot_y: float, s: float) -> Transform3D:
	return Transform3D(Basis(Vector3.UP, rot_y).scaled(Vector3(s, s, s)), pos)

# ---------------------------------------------------------------- 散布主入口
func scatter(hf: HeightField, rng: RandomNumberGenerator) -> Node3D:
	var root := Node3D.new()
	root.name = "Scatter"
	tree_positions.clear()
	var body := StaticBody3D.new()
	body.name = "VegBody"
	root.add_child(body)
	var counts := {"grass": 0, "trees": 0, "pines": 0, "rocks": 0}
	_scatter_grass(hf, rng, root, counts)
	_scatter_blades(hf, rng, root)
	_scatter_flowers(hf, rng, root)
	_scatter_meadow_trees(hf, rng, root, body, counts)
	_scatter_pine_forest(hf, rng, root, body, counts)
	_scatter_peak(hf, rng, root, body, counts)
	_scatter_shore(hf, rng, root, body, counts)
	print("SCATTER v4 grass=", counts["grass"], " trees=", counts["trees"], " pines=", counts["pines"], " rocks=", counts["rocks"], " total_trees=", tree_positions.size())
	return root

# ---------------------------------------------------------------- 程序化细草叶（一根一根的草，素材包里没有，自己生成）
const BLADE_SHADER := """
shader_type spatial;
render_mode cull_disabled, diffuse_lambert, specular_disabled;
uniform float sway_amp = 0.055;
varying float jitter;
void vertex() {
	jitter = INSTANCE_CUSTOM.r;
	float w = pow(clamp(VERTEX.y / 0.55, 0.0, 1.0), 1.5);
	vec4 wp = MODEL_MATRIX * vec4(VERTEX, 1.0);
	float ph = wp.x * 0.33 + wp.z * 0.41;
	float t = TIME * 1.35;
	float sway = (sin(t + ph) + 0.5 * sin(t * 2.17 + ph * 1.3)) * sway_amp * w;
	VERTEX.x += sway;
	VERTEX.z += sway * 0.6;
}
void fragment() {
	vec3 base = mix(vec3(0.09, 0.26, 0.06), vec3(0.14, 0.33, 0.08), jitter);
	vec3 tip = mix(vec3(0.34, 0.57, 0.19), vec3(0.44, 0.64, 0.23), jitter);
	ALBEDO = mix(base, tip, UV.y);
	ROUGHNESS = 1.0;
}
"""

var _blade_mesh: ArrayMesh
var _blade_mat: ShaderMaterial

## 一丛细草叶：7 根收尖的叶面（双面），UV.y = 高度比例（着色器做根深尖浅渐变+风摆权重）
func _build_blade_mesh(rng: RandomNumberGenerator) -> ArrayMesh:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()
	var vi := 0
	for b in 7:
		var yaw := rng.randf() * TAU
		var dir := Vector2(cos(yaw), sin(yaw))
		var side := Vector2(-dir.y, dir.x)
		var cx := dir.x * rng.randf_range(0.0, 0.055)
		var cz := dir.y * rng.randf_range(0.0, 0.055)
		var h := rng.randf_range(0.36, 0.58)
		var w0 := 0.030
		var bend := rng.randf_range(0.10, 0.30) * h
		var base := Vector3(cx, 0, cz)
		var tipc := base + Vector3(dir.x * bend, h, dir.y * bend)
		verts.append(base + Vector3(side.x * w0, 0, side.y * w0))
		uvs.append(Vector2(0, 0))
		verts.append(base - Vector3(side.x * w0, 0, side.y * w0))
		uvs.append(Vector2(1, 0))
		verts.append(tipc + Vector3(side.x * 0.004, 0, side.y * 0.004))
		uvs.append(Vector2(0, 1))
		verts.append(tipc - Vector3(side.x * 0.004, 0, side.y * 0.004))
		uvs.append(Vector2(1, 1))
		idx.append_array([vi, vi + 1, vi + 2, vi + 1, vi + 3, vi + 2])
		vi += 4
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh

func _scatter_blades(hf: HeightField, rng: RandomNumberGenerator, root: Node3D) -> void:
	if _blade_mesh == null:
		_blade_mesh = _build_blade_mesh(rng)
		var sh := Shader.new()
		sh.code = BLADE_SHADER
		_blade_mat = ShaderMaterial.new()
		_blade_mat.shader = sh
	var target := 55000
	var list: Array = []
	var jitters: Array[float] = []
	var guard := 0
	while list.size() < target and guard < target * 6:
		guard += 1
		var x := rng.randf_range(-188.0, 188.0)
		var z := rng.randf_range(-188.0, 188.0)
		if not _grass_ok(hf, x, z):
			continue
		# 中央草甸加密、远山稀疏（性能与观感平衡）
		var dm := Vector2(x + 15.0, z - 15.0).length()
		if dm > 105.0 and rng.randf() > 0.42:
			continue
		list.append(_xf(Vector3(x, hf.height_at(x, z) - 0.02, z), rng.randf() * TAU, rng.randf_range(1.0, 1.7)))
		jitters.append(rng.randf())
	if list.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _blade_mesh
	mm.instance_count = list.size()
	for i in list.size():
		mm.set_instance_transform(i, list[i])
		mm.set_instance_custom_data(i, Color(jitters[i], 0, 0))
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = _blade_mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.custom_aabb = AABB(Vector3(-280, -60, -280), Vector3(560, 200, 560))
	root.add_child(mmi)
	density_meshes.append(mm)
	density_full.append(list.size())

func _grass_ok(hf: HeightField, x: float, z: float) -> bool:
	var h := hf.height_at(x, z)
	if h < 0.7 or h > 40.0:
		return false
	if hf.slope_at(x, z) > 0.30:
		return false
	if hf.lake_field(x, z) > 0.03:
		return false
	if Vector2(x - HeightField.SPAWN_POS.x, z - HeightField.SPAWN_POS.y).length() < 5.0:
		return false
	return true

func _scatter_grass(hf: HeightField, rng: RandomNumberGenerator, root: Node3D, counts: Dictionary) -> void:
	var variants := ["grass-01", "grass-03", "grass-05", "grass-07", "grass-09", "grass-11", "grass-13"]
	var per := 2400
	for v in variants:
		var model := _load_model(v + ".glb")
		if model.is_empty():
			continue
		var list: Array = []
		var tries := 0
		while list.size() < per and tries < per * 4:
			tries += 1
			var x := rng.randf_range(-196.0, 196.0)
			var z := rng.randf_range(-196.0, 196.0)
			if not _grass_ok(hf, x, z):
				continue
			var h := hf.height_at(x, z)
			if h > 20.0 and rng.randf() > lerpf(0.5, 0.08, (h - 20.0) / 20.0):
				continue
			var dh := Vector2(x - HeightField.PINE_HILL.x, z - HeightField.PINE_HILL.y).length()
			if dh < 80.0 and rng.randf() > 0.45:
				continue
			var s := rng.randf_range(1.5, 2.3)
			list.append(_xf(Vector3(x, h - 0.03, z), rng.randf() * TAU, s))
		var node := _make_multimesh(model, list, 0.10, 1.5, false, true)
		if node:
			root.add_child(node)
			counts["grass"] += list.size()

func _scatter_flowers(hf: HeightField, rng: RandomNumberGenerator, root: Node3D) -> void:
	var centers: Array[Vector2] = []
	var guard := 0
	while centers.size() < 120 and guard < 4000:
		guard += 1
		var x := rng.randf_range(-170.0, 170.0)
		var z := rng.randf_range(-170.0, 170.0)
		if rng.randf() < 0.6: # 花海向中央草甸集中，不再全图均摊
			var ca := rng.randf() * TAU
			var cr := sqrt(rng.randf()) * 85.0
			x = -15.0 + cos(ca) * cr
			z = 15.0 + sin(ca) * cr
		var h := hf.height_at(x, z)
		if h < 0.8 or h > 14.0 or hf.slope_at(x, z) > 0.20 or hf.lake_field(x, z) > 0.03:
			continue
		if Vector2(x - HeightField.SPAWN_POS.x, z - HeightField.SPAWN_POS.y).length() < 11.0:
			continue
		centers.append(Vector2(x, z))
	var variants := ["flower-01", "flower-02", "flower-03", "flower-04"]
	for v in variants:
		var model := _load_model(v + ".glb")
		if model.is_empty():
			continue
		var list: Array = []
		for c in centers:
			if rng.randf() > 0.65:
				continue
			var n := rng.randi_range(10, 18)
			for i in n:
				var a := rng.randf() * TAU
				var r := sqrt(rng.randf()) * rng.randf_range(2.5, 6.5)
				var x := c.x + cos(a) * r
				var z := c.y + sin(a) * r
				if not _grass_ok(hf, x, z):
					continue
				list.append(_xf(Vector3(x, hf.height_at(x, z) - 0.02, z), rng.randf() * TAU, rng.randf_range(1.1, 1.6)))
		var node := _make_multimesh(model, list, 0.08, 1.5, false, true)
		if node:
			root.add_child(node)

func _add_tree(body: StaticBody3D, model: Dictionary, pos: Vector3, rot_y: float, s: float, trunk_r: float, list: Array) -> void:
	list.append(_xf(pos, rot_y, s))
	tree_positions.append(pos)
	var cs := CollisionShape3D.new()
	var cyl := CylinderShape3D.new()
	cyl.radius = trunk_r * s
	cyl.height = 2.4 * s
	cs.shape = cyl
	cs.position = pos + Vector3(0, 1.2 * s, 0)
	body.add_child(cs)

func _scatter_meadow_trees(hf: HeightField, rng: RandomNumberGenerator, root: Node3D, body: StaticBody3D, counts: Dictionary) -> void:
	var variants := ["tree-06", "tree-01", "tree-02", "tree-04", "pack-tree-02", "pack-tree-03"]
	var spots: Array[Vector3] = []
	var guard := 0
	while spots.size() < 150 and guard < 6000:
		guard += 1
		var cx := rng.randf_range(-180.0, 180.0)
		var cz := rng.randf_range(-180.0, 180.0)
		var ch := hf.height_at(cx, cz)
		if ch < 0.8 or ch > 16.0 or hf.slope_at(cx, cz) > 0.22 or hf.lake_field(cx, cz) > 0.03:
			continue
		if Vector2(cx - HeightField.PINE_HILL.x, cz - HeightField.PINE_HILL.y).length() < 78.0:
			continue
		if Vector2(cx - HeightField.SPAWN_POS.x, cz - HeightField.SPAWN_POS.y).length() < 13.0:
			continue
		if hf.segment_dist(cx, cz) < 13.0 and hf.segment_t(cx, cz) > 0.1 and hf.segment_t(cx, cz) < 0.97:
			continue # 观景谷道两侧不种树，别挡出生点看湖的视线
		var n := rng.randi_range(2, 5)
		for i in n:
			var a := rng.randf() * TAU
			var r := sqrt(rng.randf()) * 7.0
			var x := cx + cos(a) * r
			var z := cz + sin(a) * r
			var h := hf.height_at(x, z)
			if h < 0.8 or hf.slope_at(x, z) > 0.25 or hf.lake_field(x, z) > 0.03:
				continue
			spots.append(Vector3(x, h - 0.05, z))
	for v in variants:
		var model := _load_model(v + ".glb")
		if model.is_empty():
			continue
		var list: Array = []
		for p in spots:
			if rng.randf() > 0.30:
				continue
			_add_tree(body, model, p, rng.randf() * TAU, rng.randf_range(0.9, 1.5), 0.35, list)
		var node := _make_multimesh(model, list, 0.05, 2.2, true)
		if node:
			root.add_child(node)
			counts["trees"] += list.size()

func _scatter_pine_forest(hf: HeightField, rng: RandomNumberGenerator, root: Node3D, body: StaticBody3D, counts: Dictionary) -> void:
	var variants := ["pine-05", "pine-08", "pine-01", "pine-03", "pine-06", "pine-07", "pine-09", "pine-13"]
	var spots: Array[Vector3] = []
	var guard := 0
	while spots.size() < 520 and guard < 9000:
		guard += 1
		var x := rng.randf_range(-190.0, 196.0)
		var z := rng.randf_range(-196.0, 190.0)
		var dh := Vector2(x - HeightField.PINE_HILL.x, z - HeightField.PINE_HILL.y).length()
		if dh > 105.0:
			continue
		if dh > 78.0 and rng.randf() > 0.35:
			continue
		var h := hf.height_at(x, z)
		if h < 0.8 or hf.slope_at(x, z) > 0.34 or hf.lake_field(x, z) > 0.03:
			continue
		spots.append(Vector3(x, h - 0.05, z))
	for v in variants:
		var model := _load_model(v + ".glb")
		if model.is_empty():
			continue
		var list: Array = []
		for p in spots:
			if rng.randf() > 0.22:
				continue
			_add_tree(body, model, p, rng.randf() * TAU, rng.randf_range(1.0, 1.7), 0.30, list)
		var node := _make_multimesh(model, list, 0.045, 2.4, true)
		if node:
			root.add_child(node)
			counts["pines"] += list.size()
	_scatter_props(hf, rng, root, ["pack-plant-01", "pack-plant-03", "plant-01", "plant-02", "plant-03", "bramble"], 130, func(x: float, z: float) -> bool:
		return Vector2(x - HeightField.PINE_HILL.x, z - HeightField.PINE_HILL.y).length() < 95.0)
	_scatter_logs(hf, rng, root)

func _scatter_logs(hf: HeightField, rng: RandomNumberGenerator, root: Node3D) -> void:
	for v in ["wood-log-01", "wood-log-02", "tree-trunk"]:
		var model := _load_model(v + ".glb")
		if model.is_empty():
			continue
		var list: Array = []
		var placed := 0
		var guard := 0
		while placed < 16 and guard < 600:
			guard += 1
			var x := HeightField.PINE_HILL.x + rng.randf_range(-85.0, 85.0)
			var z := HeightField.PINE_HILL.y + rng.randf_range(-85.0, 85.0)
			var h := hf.height_at(x, z)
			if h < 0.8 or hf.slope_at(x, z) > 0.3 or hf.lake_field(x, z) > 0.03:
				continue
			list.append(_xf(Vector3(x, h - 0.02, z), rng.randf() * TAU, rng.randf_range(1.0, 1.5)))
			placed += 1
		var node := _make_multimesh(model, list, 0.0, 1.0)
		if node:
			root.add_child(node)

func _scatter_peak(hf: HeightField, rng: RandomNumberGenerator, root: Node3D, body: StaticBody3D, counts: Dictionary) -> void:
	var snow_spots: Array[Vector3] = []
	var guard := 0
	while snow_spots.size() < 64 and guard < 4000:
		guard += 1
		var x := HeightField.PEAK_POS.x + rng.randf_range(-70.0, 70.0)
		var z := HeightField.PEAK_POS.y + rng.randf_range(-70.0, 70.0)
		var h := hf.height_at(x, z)
		if h < 38.0 or hf.slope_at(x, z) > 0.38:
			continue
		if Vector2(x - HeightField.PEAK_POS.x, z - HeightField.PEAK_POS.y).length() < 12.0:
			continue
		snow_spots.append(Vector3(x, h - 0.05, z))
	for v in ["pine-10", "pine-11", "pine-12"]:
		var model := _load_model(v + ".glb")
		if model.is_empty():
			continue
		var list: Array = []
		for p in snow_spots:
			if rng.randf() > 0.45:
				continue
			_add_tree(body, model, p, rng.randf() * TAU, rng.randf_range(0.9, 1.3), 0.30, list)
		var node := _make_multimesh(model, list, 0.04, 2.4, true)
		if node:
			root.add_child(node)
			counts["pines"] += list.size()
	_scatter_rocks(hf, rng, root, body, counts, 110, func(x: float, z: float, h: float) -> bool:
		return hf.slope_at(x, z) > 0.33 and h > 1.0)

func _scatter_shore(hf: HeightField, rng: RandomNumberGenerator, root: Node3D, body: StaticBody3D, counts: Dictionary) -> void:
	_scatter_props(hf, rng, root, ["plant-01", "plant-02", "plant-03", "pack-plant-02", "pack-plant-04"], 90, func(x: float, z: float) -> bool:
		var h := hf.height_at(x, z)
		return h > 0.45 and h < 2.0 and hf.lake_field(x, z) < 0.25)
	_scatter_rocks(hf, rng, root, body, counts, 34, func(x: float, z: float, h: float) -> bool:
		return h > 0.6 and h < 18.0 and hf.slope_at(x, z) < 0.3 and hf.lake_field(x, z) < 0.05)
	for v in ["small-wood-pile", "long-wood-pile"]:
		var model := _load_model(v + ".glb")
		if model.is_empty():
			continue
		var list: Array = []
		var anchor := Vector2(66.0, 44.0)
		for i in 2:
			var x := anchor.x + rng.randf_range(-9.0, 9.0)
			var z := anchor.y + rng.randf_range(-9.0, 9.0)
			var h := hf.height_at(x, z)
			if h < 0.7:
				continue
			list.append(_xf(Vector3(x, h - 0.02, z), rng.randf() * TAU, rng.randf_range(1.0, 1.3)))
		var node := _make_multimesh(model, list, 0.0, 1.0)
		if node:
			root.add_child(node)

## 通用小件散布（无碰撞）：zone_fn(x,z)->bool 决定可放区域
func _scatter_props(hf: HeightField, rng: RandomNumberGenerator, root: Node3D, variants: Array, total: int, zone_fn: Callable) -> void:
	for v in variants:
		var model := _load_model(v + ".glb")
		if model.is_empty():
			continue
		var list: Array = []
		var target := int(total * rng.randf_range(0.7, 1.0) / variants.size()) + 4
		var guard := 0
		while list.size() < target and guard < target * 30:
			guard += 1
			var x := rng.randf_range(-195.0, 195.0)
			var z := rng.randf_range(-195.0, 195.0)
			if not zone_fn.call(x, z):
				continue
			var h := hf.height_at(x, z)
			if h < 0.5 or hf.slope_at(x, z) > 0.35 or hf.lake_field(x, z) > 0.05:
				continue
			list.append(_xf(Vector3(x, h - 0.03, z), rng.randf() * TAU, rng.randf_range(0.9, 1.5)))
		var node := _make_multimesh(model, list, 0.07, 1.6)
		if node:
			root.add_child(node)

func _scatter_rocks(hf: HeightField, rng: RandomNumberGenerator, root: Node3D, body: StaticBody3D, counts: Dictionary, total: int, zone_fn: Callable) -> void:
	var variants := ["rock-01", "rock-02-2", "rock-03", "rock-04", "rock-05", "rock-06"]
	var spots: Array[Vector3] = []
	var guard := 0
	while spots.size() < total and guard < total * 60:
		guard += 1
		var x := rng.randf_range(-196.0, 196.0)
		var z := rng.randf_range(-196.0, 196.0)
		var h := hf.height_at(x, z)
		if not zone_fn.call(x, z, h):
			continue
		if Vector2(x - HeightField.SPAWN_POS.x, z - HeightField.SPAWN_POS.y).length() < 8.0:
			continue
		spots.append(Vector3(x, h, z))
	for v in variants:
		var model := _load_model(v + ".glb")
		if model.is_empty():
			continue
		var list: Array = []
		for p in spots:
			if rng.randf() > 0.24:
				continue
			var s := rng.randf_range(1.0, 2.6)
			list.append(_xf(p + Vector3(0, -0.15 * s, 0), rng.randf() * TAU, s))
			var cs := CollisionShape3D.new()
			var sph := SphereShape3D.new()
			sph.radius = 0.75 * s
			cs.shape = sph
			cs.position = p + Vector3(0, 0.45 * s, 0)
			body.add_child(cs)
		var node := _make_multimesh(model, list, 0.0, 1.0)
		if node:
			root.add_child(node)
			counts["rocks"] += list.size()

# ---------------------------------------------------------------- 云
func build_clouds(rng: RandomNumberGenerator) -> Node3D:
	var root := Node3D.new()
	root.name = "Clouds"
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(1.0, 0.98, 0.95, 0.82)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	for i in 9:
		var cloud := Node3D.new()
		var puffs := rng.randi_range(3, 5)
		for p in puffs:
			var mi := MeshInstance3D.new()
			var sm := SphereMesh.new()
			sm.radius = rng.randf_range(6.0, 11.0)
			sm.height = sm.radius * 2.0
			sm.radial_segments = 12
			sm.rings = 6
			mi.mesh = sm
			mi.material_override = mat
			mi.position = Vector3(p * rng.randf_range(5.0, 8.0), rng.randf_range(-1.0, 1.0), rng.randf_range(-4.0, 4.0))
			mi.scale.y = 0.38
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			cloud.add_child(mi)
		cloud.position = Vector3(rng.randf_range(-320.0, 320.0), rng.randf_range(78.0, 105.0), rng.randf_range(-320.0, 320.0))
		cloud.set_meta("drift", rng.randf_range(0.5, 1.1))
		root.add_child(cloud)
	return root
