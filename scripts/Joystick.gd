class_name Joystick
extends Control
## 虚拟摇杆的纯视觉层：状态由 HUD 统一路由输入后写入，这里只负责画。

const BASE_R := 78.0
const KNOB_R := 34.0

var active := false
var center := Vector2.ZERO ## 本地坐标
var value := Vector2.ZERO ## 归一化方向，y 向下为正

func _ready() -> void:
	mouse_filter = MOUSE_FILTER_IGNORE

func set_state(local_center: Vector2, v: Vector2) -> void:
	active = true
	center = local_center
	value = v
	queue_redraw()

func clear_state() -> void:
	active = false
	value = Vector2.ZERO
	queue_redraw()

func _draw() -> void:
	var c := center if active else size * 0.5
	var base_alpha := 0.16 if active else 0.08
	draw_circle(c, BASE_R, Color(1, 1, 1, base_alpha))
	draw_arc(c, BASE_R, 0, TAU, 48, Color(1, 1, 1, 0.32), 2.0)
	if active:
		var knob := c + value * BASE_R
		draw_circle(knob, KNOB_R, Color(1, 1, 1, 0.30))
		draw_arc(knob, KNOB_R, 0, TAU, 40, Color(1, 1, 1, 0.55), 2.0)
