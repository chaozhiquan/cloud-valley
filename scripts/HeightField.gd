class_name HeightField
extends RefCounted
## 全场共用的高度函数：地形网格、碰撞、植被散布、出生点都查这里，保证一致。
## v4 地形：一谷三境 + 一座主峰——中央花原、东北松林坡、东南弯月湖、西北主峰。

const SIZE := 400.0 ## 地形边长（米）
const HALF := 200.0
const WATER_Y := 0.0
const LAKE_CENTER := Vector2(48.0, 58.0) ## 弯月湖主体圆心
const LAKE_CUT := Vector2(78.0, 32.0) ## 咬出弯月缺口的圆心
const PEAK_POS := Vector2(-128.0, -118.0)
const PEAK_H := 60.0
const PINE_HILL := Vector2(118.0, -92.0)
const SPAWN_POS := Vector2(-44.0, 6.0)
const SPAWN_FLAT_H := 10.5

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

## 弯月湖水域场：0=陆地，1=湖心（主圆减去缺口圆）
func lake_field(x: float, z: float) -> float:
	var d1 := Vector2(x - LAKE_CENTER.x, z - LAKE_CENTER.y).length()
	var d2 := Vector2(x - LAKE_CUT.x, z - LAKE_CUT.y).length()
	var f1 := smoothstep(46.0, 30.0, d1)
	var f2 := smoothstep(38.0, 24.0, d2)
	return clampf(f1 - f2, 0.0, 1.0)

func height_at(x: float, z: float) -> float:
	var d := Vector2(x, z).length()
	# 基础缓坡草原
	var h := _noise.get_noise_2d(x, z) * 4.5 + 5.5
	# 边缘远山（谷地围合）
	var rim := smoothstep(125.0, 196.0, d)
	var rim_var := 0.65 + 0.55 * (_rim_noise.get_noise_2d(x, z) * 0.5 + 0.5)
	h += rim * rim * 40.0 * rim_var
	# 主峰：宽肩 + 主锥 + 平顶观景台
	var dp := Vector2(x - PEAK_POS.x, z - PEAK_POS.y).length()
	h += exp(-pow(dp / 95.0, 2.0)) * 18.0
	h += exp(-pow(dp / 56.0, 2.0)) * 46.0
	var top_flat := smoothstep(17.0, 7.0, dp)
	h = lerpf(h, PEAK_H, top_flat * 0.90)
	# 松林坡：东北向的宽缓高地
	var dh := Vector2(x - PINE_HILL.x, z - PINE_HILL.y).length()
	h += exp(-pow(dh / 74.0, 2.0)) * 15.0
	# 观景谷道：出生点→湖面压一条缓降谷地，保证开屏视线能看到湖
	var seg := segment_t(x, z)
	var d_seg := segment_dist(x, z)
	var floor_h := lerpf(10.8, -1.6, pow(seg, 1.1))
	if h > floor_h:
		h = lerpf(h, floor_h, smoothstep(30.0, 10.0, d_seg))
	# 弯月湖盆
	var lf := lake_field(x, z)
	h = lerpf(h, -4.6, lf * 0.96)
	# 出生点平台（花原西缘的小块平整）
	var sp_d := Vector2(x - SPAWN_POS.x, z - SPAWN_POS.y).length()
	var flat := smoothstep(16.0, 6.0, sp_d)
	h = lerpf(h, SPAWN_FLAT_H, flat * 0.88)
	# 细节起伏（湖底不加）
	h += _detail.get_noise_2d(x, z) * 0.4 * (1.0 - lf)
	return h

## 出生点→湖面线段的投影参数（0=出生点，1=湖心；旧走廊 API，保留兼容）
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
	var grass_a := Color(0.11, 0.30, 0.09)
	var grass_b := Color(0.20, 0.40, 0.11)
	var rock := Color(0.42, 0.40, 0.38)
	var snow := Color(0.93, 0.94, 0.97)
	var c: Color
	if h < 0.45:
		c = sand
	else:
		c = grass_a.lerp(grass_b, n)
		c = c.lerp(sand, smoothstep(1.4, 0.45, h)) # 近岸沙带渐变
	# 陡坡露岩
	c = c.lerp(rock, smoothstep(0.32, 0.55, slope))
	# 高山积雪（主峰顶部，主峰高 60）
	var snow_line := 45.0 + _color_noise.get_noise_2d(x * 0.4, z * 0.4) * 4.0
	if h > snow_line:
		c = c.lerp(snow, smoothstep(snow_line, snow_line + 6.0, h) * smoothstep(0.5, 0.25, slope))
	# 轻微整体明暗变化，避免大面积纯色
	var v := 0.94 + 0.10 * (_detail.get_noise_2d(x * 0.6, z * 0.6) * 0.5 + 0.5)
	return Color(c.r * v, c.g * v, c.b * v)
