class_name HeightField
extends RefCounted
## 全场共用的高度函数：地形网格、碰撞、植被散布、出生点都查这里，保证一致。

const SIZE := 400.0 ## 地形边长（米）
const HALF := 200.0
const WATER_Y := 0.0
const LAKE_CENTER := Vector2(30.0, 40.0)
const SPAWN_POS := Vector2(-70.0, -60.0)
const SPAWN_FLAT_H := 23.0

var _noise: FastNoiseLite
var _rim_noise: FastNoiseLite
var _detail: FastNoiseLite
var _color_noise: FastNoiseLite

func _init() -> void:
	_noise = FastNoiseLite.new()
	_noise.seed = 20261128
	_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_noise.frequency = 0.006
	_noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	_noise.fractal_octaves = 4
	_rim_noise = FastNoiseLite.new()
	_rim_noise.seed = 9182
	_rim_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_rim_noise.frequency = 0.004
	_rim_noise.fractal_octaves = 3
	_detail = FastNoiseLite.new()
	_detail.seed = 777
	_detail.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_detail.frequency = 0.045
	_detail.fractal_octaves = 2
	_color_noise = FastNoiseLite.new()
	_color_noise.seed = 31337
	_color_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_color_noise.frequency = 0.02
	_color_noise.fractal_octaves = 3

func height_at(x: float, z: float) -> float:
	var d := Vector2(x, z).length()
	# 基础丘陵
	var h := _noise.get_noise_2d(x, z) * 13.0 + 11.0
	# 边缘远山
	var rim := smoothstep(105.0, 195.0, d)
	var rim_var := 0.65 + 0.55 * (_rim_noise.get_noise_2d(x, z) * 0.5 + 0.5)
	h += rim * rim * 46.0 * rim_var
	# 观景谷道：从出生点向湖面压出一条缓降的谷地，保证视线通透（顶面须低于视线线）
	var seg := segment_t(x, z)
	var d_seg := segment_dist(x, z)
	var floor_h := lerpf(17.0, 0.0, seg) + 2.0
	if h > floor_h:
		h = lerpf(h, floor_h, smoothstep(46.0, 18.0, d_seg))
	# 湖盆
	var lake_d := Vector2(x - LAKE_CENTER.x, z - LAKE_CENTER.y).length()
	var basin := smoothstep(88.0, 20.0, lake_d)
	h = lerpf(h, -5.0, basin * 0.94)
	# 出生点观景台（小块平整）
	var sp_d := Vector2(x - SPAWN_POS.x, z - SPAWN_POS.y).length()
	var flat := smoothstep(30.0, 9.0, sp_d)
	h = lerpf(h, SPAWN_FLAT_H, flat * 0.88)
	# 细节起伏（湖底不加）
	h += _detail.get_noise_2d(x, z) * 0.45 * (1.0 - basin)
	return h

## 出生点→湖面线段的投影参数（0=出生点，1=湖心）
func segment_t(x: float, z: float) -> float:
	var a := SPAWN_POS
	var b := LAKE_CENTER
	var ab := b - a
	var t := (Vector2(x, z) - a).dot(ab) / ab.length_squared()
	return clampf(t, 0.0, 1.0)

func segment_dist(x: float, z: float) -> float:
	var t := segment_t(x, z)
	var p := SPAWN_POS + (LAKE_CENTER - SPAWN_POS) * t
	return Vector2(x, z).distance_to(p)

func normal_at(x: float, z: float) -> Vector3:
	var e := 0.6
	var hl := height_at(x - e, z)
	var hr := height_at(x + e, z)
	var hd := height_at(x, z - e)
	var hu := height_at(x, z + e)
	return Vector3(hl - hr, 2.0 * e, hd - hu).normalized()

## 坡度：0=平地，1=垂直
func slope_at(x: float, z: float) -> float:
	return 1.0 - normal_at(x, z).y

func color_at(x: float, z: float) -> Color:
	var h := height_at(x, z)
	var slope := slope_at(x, z)
	var n := _color_noise.get_noise_2d(x, z) * 0.5 + 0.5
	var sand := Color(0.72, 0.58, 0.36)
	var grass_a := Color(0.16, 0.38, 0.13)
	var grass_b := Color(0.30, 0.50, 0.15)
	var rock := Color(0.42, 0.40, 0.38)
	var snow := Color(0.93, 0.94, 0.97)
	var c: Color
	if h < 0.45:
		c = sand
	else:
		c = grass_a.lerp(grass_b, n)
		c = c.lerp(sand, smoothstep(1.4, 0.45, h)) # 近岸沙带渐变（收窄）
	# 陡坡露岩
	c = c.lerp(rock, smoothstep(0.32, 0.55, slope))
	# 高山积雪（带坡度限制+噪声破碎边缘）
	var snow_line := 56.0 + _color_noise.get_noise_2d(x * 0.4, z * 0.4) * 5.0
	if h > snow_line:
		c = c.lerp(snow, smoothstep(snow_line, snow_line + 7.0, h) * smoothstep(0.5, 0.25, slope))
	# 轻微整体明暗变化，避免大面积纯色
	var v := 0.94 + 0.10 * (_detail.get_noise_2d(x * 0.6, z * 0.6) * 0.5 + 0.5)
	return Color(c.r * v, c.g * v, c.b * v)
