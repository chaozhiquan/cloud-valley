class_name HUD
extends CanvasLayer
## 界面层：开屏（实景背景+标题+署名+轻点开始）、虚拟摇杆、触摸转视角、隐藏界面按钮。
## 开屏未点之前：摇杆不显示、输入不路由，玩家不能移动（相机由 Main 做极缓慢环视）。

signal game_started

var player: Player
var started := false

var _joy: Joystick
var _splash: Control
var _prompt: Label
var _hide_btn: Button
var _ui_hidden := false
var _breath_tween: Tween

var _joy_touch := -99 ## -99=无；触摸 index 或 -2=鼠标
var _joy_origin := Vector2.ZERO
var _look_touches: Dictionary = {}

func _ready() -> void:
	_joy = Joystick.new()
	_joy.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_joy.position = Vector2(28, -248)
	_joy.size = Vector2(220, 220)
	_joy.visible = false # 开屏开始后才显示
	add_child(_joy)
	_build_splash()
	_build_hide_button()

# ---------------------------------------------------------------- 开屏
func _build_splash() -> void:
	_splash = Control.new()
	_splash.set_anchors_preset(Control.PRESET_FULL_RECT)
	_splash.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_splash)
	_splash.gui_input.connect(_on_splash_input)
	var title := Label.new()
	title.text = "云栖谷"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.set_anchors_preset(Control.PRESET_TOP_WIDE)
	title.offset_top = 128
	title.add_theme_font_size_override("font_size", 118)
	title.add_theme_color_override("font_color", Color(1, 0.98, 0.94))
	title.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.45))
	title.add_theme_constant_override("shadow_offset_x", 3)
	title.add_theme_constant_override("shadow_offset_y", 3)
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_splash.add_child(title)
	var credit := Label.new()
	credit.text = "出品：小Q × Muse"
	credit.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	credit.set_anchors_preset(Control.PRESET_TOP_WIDE)
	credit.offset_top = 286
	credit.add_theme_font_size_override("font_size", 30)
	credit.add_theme_color_override("font_color", Color(1, 1, 1, 0.88))
	credit.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.4))
	credit.add_theme_constant_override("shadow_offset_x", 2)
	credit.add_theme_constant_override("shadow_offset_y", 2)
	credit.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_splash.add_child(credit)
	_prompt = Label.new()
	_prompt.text = "轻点任意位置开始游戏"
	_prompt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_prompt.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	_prompt.offset_top = -196
	_prompt.offset_bottom = -156
	_prompt.add_theme_font_size_override("font_size", 34)
	_prompt.add_theme_color_override("font_color", Color(1, 1, 1, 0.95))
	_prompt.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.45))
	_prompt.add_theme_constant_override("shadow_offset_x", 2)
	_prompt.add_theme_constant_override("shadow_offset_y", 2)
	_prompt.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_splash.add_child(_prompt)
	# 提示语呼吸明暗
	_prompt.modulate.a = 0.5
	_breath_tween = create_tween().set_loops()
	_breath_tween.tween_property(_prompt, "modulate:a", 1.0, 1.05)
	_breath_tween.tween_property(_prompt, "modulate:a", 0.5, 1.05)

func _on_splash_input(event: InputEvent) -> void:
	if started:
		return
	var go := false
	if event is InputEventScreenTouch and (event as InputEventScreenTouch).pressed:
		go = true
	elif event is InputEventMouseButton:
		var b := event as InputEventMouseButton
		if b.pressed and b.button_index == MOUSE_BUTTON_LEFT:
			go = true
	if go:
		_start_game()

func _start_game() -> void:
	started = true
	if _breath_tween and _breath_tween.is_valid():
		_breath_tween.kill()
	var tw := create_tween()
	tw.tween_property(_splash, "modulate:a", 0.0, 0.8)
	tw.tween_callback(func() -> void:
		_splash.visible = false
		_splash.mouse_filter = Control.MOUSE_FILTER_IGNORE)
	if not _ui_hidden:
		_joy.visible = true
	game_started.emit()

# ---------------------------------------------------------------- 隐藏界面按钮
func _build_hide_button() -> void:
	_hide_btn = Button.new()
	_hide_btn.text = "隐藏"
	_hide_btn.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_hide_btn.offset_left = -118
	_hide_btn.offset_right = -22
	_hide_btn.offset_top = 20
	_hide_btn.offset_bottom = 66
	_hide_btn.add_theme_font_size_override("font_size", 24)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0.30)
	sb.corner_radius_top_left = 12
	sb.corner_radius_top_right = 12
	sb.corner_radius_bottom_left = 12
	sb.corner_radius_bottom_right = 12
	_hide_btn.add_theme_stylebox_override("normal", sb)
	_hide_btn.add_theme_stylebox_override("hover", sb)
	_hide_btn.add_theme_stylebox_override("pressed", sb)
	_hide_btn.add_theme_color_override("font_color", Color(1, 1, 1, 0.9))
	_hide_btn.pressed.connect(_toggle_ui)
	add_child(_hide_btn)

func _toggle_ui() -> void:
	_ui_hidden = not _ui_hidden
	_joy.visible = (not _ui_hidden) and started
	if _ui_hidden:
		_joy_touch = -99
		_joy.clear_state()
		_feed(Vector2.ZERO, 0.0)
	_hide_btn.text = "显示" if _ui_hidden else "隐藏"
	_hide_btn.modulate.a = 0.35 if _ui_hidden else 1.0

# ---------------------------------------------------------------- 输入路由
func _feed(v: Vector2, s: float) -> void:
	if player:
		player.move_input = v
		player.move_strength = s

func _in_joy_zone(pos: Vector2) -> bool:
	if _ui_hidden or not started:
		return false
	return Rect2(_joy.global_position, _joy.size).grow(14).has_point(pos)

func _in_btn_zone(pos: Vector2) -> bool:
	return Rect2(_hide_btn.global_position, _hide_btn.size).has_point(pos)

func _update_joy(pos: Vector2) -> void:
	var off := pos - _joy_origin
	if off.length() > Joystick.BASE_R:
		off = off.normalized() * Joystick.BASE_R
	var v := off / Joystick.BASE_R
	_joy.set_state(_joy_origin - _joy.global_position, v)
	_feed(v, v.length())

func _release_joy() -> void:
	_joy_touch = -99
	_joy.clear_state()
	_feed(Vector2.ZERO, 0.0)

func _input(event: InputEvent) -> void:
	if not started:
		return # 开屏阶段不路由任何移动/视角输入
	if event is InputEventScreenTouch:
		var t := event as InputEventScreenTouch
		if t.pressed:
			if _joy_touch == -99 and _in_joy_zone(t.position):
				_joy_touch = t.index
				_joy_origin = t.position
				_update_joy(t.position)
			elif not _in_btn_zone(t.position):
				_look_touches[t.index] = t.position
		else:
			if t.index == _joy_touch:
				_release_joy()
			_look_touches.erase(t.index)
	elif event is InputEventScreenDrag:
		var d := event as InputEventScreenDrag
		if d.index == _joy_touch:
			_update_joy(d.position)
		elif _look_touches.has(d.index):
			if player:
				player.add_look(d.position - (_look_touches[d.index] as Vector2))
			_look_touches[d.index] = d.position
	elif event is InputEventMouseButton:
		var b := event as InputEventMouseButton
		if b.button_index == MOUSE_BUTTON_LEFT:
			if b.pressed:
				if _joy_touch == -99 and _in_joy_zone(b.position):
					_joy_touch = -2
					_joy_origin = b.position
					_update_joy(b.position)
				elif not _in_btn_zone(b.position):
					_look_touches[-2] = b.position
			else:
				if _joy_touch == -2:
					_release_joy()
				_look_touches.erase(-2)
	elif event is InputEventMouseMotion:
		var m := event as InputEventMouseMotion
		if _joy_touch == -2:
			_update_joy(m.position)
		elif _look_touches.has(-2):
			if player:
				player.add_look(m.position - (_look_touches[-2] as Vector2))
			_look_touches[-2] = m.position
