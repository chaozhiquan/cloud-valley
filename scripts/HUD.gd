class_name HUD
extends CanvasLayer
## 界面层：开屏（实景背景+标题+署名+轻点开始）、虚拟摇杆、触摸转视角、隐藏界面按钮。
## 开屏未点之前：摇杆不显示、输入不路由，玩家不能移动（相机由 Main 做极缓慢环视）。

signal game_started
signal pickup_pressed
signal fire_down
signal fire_up
signal reload_pressed
signal inspect_pressed

var player: Player
var started := false

var _joy: Joystick
var _splash: Control
var _prompt: Label
var _hide_btn: Button
var _ui_hidden := false
var _breath_tween: Tween

var _pickup_btn: Button
var _fire_btn: Button
var _reload_btn: Button
var _inspect_btn: Button
var _ammo_label: Label
var _crosshair: Control
var _gun_mode := 0 ## 0=无 1=可拾取 2=持枪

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
	_build_gun_ui()
	_build_status_ui()

# ---------------------------------------------------------------- 枪械 UI
func _round_btn(text: String, size_px: int, right: float, bottom: float, alpha: float) -> Button:
	var b := Button.new()
	b.text = text
	b.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	b.offset_right = -right
	b.offset_left = -right - size_px
	b.offset_bottom = -bottom
	b.offset_top = -bottom - size_px
	b.add_theme_font_size_override("font_size", 26 if size_px >= 120 else 22)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, alpha)
	sb.corner_radius_top_left = size_px / 2
	sb.corner_radius_top_right = size_px / 2
	sb.corner_radius_bottom_left = size_px / 2
	sb.corner_radius_bottom_right = size_px / 2
	b.add_theme_stylebox_override("normal", sb)
	var sbp := StyleBoxFlat.new()
	sbp.bg_color = Color(0.25, 0.25, 0.25, alpha + 0.15)
	sbp.corner_radius_top_left = size_px / 2
	sbp.corner_radius_top_right = size_px / 2
	sbp.corner_radius_bottom_left = size_px / 2
	sbp.corner_radius_bottom_right = size_px / 2
	b.add_theme_stylebox_override("pressed", sbp)
	b.add_theme_stylebox_override("hover", sb)
	b.add_theme_color_override("font_color", Color(1, 1, 1, 0.95))
	b.visible = false
	add_child(b)
	return b

func _build_gun_ui() -> void:
	_pickup_btn = _round_btn("拾取", 150, 46, 186, 0.38)
	_pickup_btn.pressed.connect(func() -> void: pickup_pressed.emit())
	_fire_btn = _round_btn("开火", 150, 46, 186, 0.42)
	_fire_btn.button_down.connect(func() -> void: fire_down.emit())
	_fire_btn.button_up.connect(func() -> void: fire_up.emit())
	_reload_btn = _round_btn("换弹", 86, 216, 220, 0.34)
	_reload_btn.pressed.connect(func() -> void: reload_pressed.emit())
	_inspect_btn = _round_btn("检视", 86, 216, 320, 0.34)
	_inspect_btn.pressed.connect(func() -> void: inspect_pressed.emit())
	_ammo_label = Label.new()
	_ammo_label.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	_ammo_label.offset_left = -340
	_ammo_label.offset_right = -44
	_ammo_label.offset_top = -172
	_ammo_label.offset_bottom = -128
	_ammo_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_ammo_label.add_theme_font_size_override("font_size", 38)
	_ammo_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.95))
	_ammo_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.55))
	_ammo_label.add_theme_constant_override("shadow_offset_x", 2)
	_ammo_label.add_theme_constant_override("shadow_offset_y", 2)
	_ammo_label.visible = false
	add_child(_ammo_label)
	# 准星：中心点 + 四个短划（仅持枪时显示）
	_crosshair = Control.new()
	_crosshair.set_anchors_preset(Control.PRESET_FULL_RECT)
	_crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var cc := Color(1, 1, 1, 0.85)
	_mk_tick(Vector2(-3, -3), Vector2(6, 6), cc)
	_mk_tick(Vector2(-19, -1.5), Vector2(11, 3), cc)
	_mk_tick(Vector2(8, -1.5), Vector2(11, 3), cc)
	_mk_tick(Vector2(-1.5, -19), Vector2(3, 11), cc)
	_mk_tick(Vector2(-1.5, 8), Vector2(3, 11), cc)
	_crosshair.visible = false
	add_child(_crosshair)

func _mk_tick(off: Vector2, sz: Vector2, col: Color) -> void:
	var r := ColorRect.new()
	r.color = col
	r.set_anchors_preset(Control.PRESET_CENTER)
	r.offset_left = off.x
	r.offset_top = off.y
	r.offset_right = off.x + sz.x
	r.offset_bottom = off.y + sz.y
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_crosshair.add_child(r)

func set_gun_mode(m: int) -> void:
	if _gun_mode == m:
		_refresh_gun_ui()
		return
	_gun_mode = m
	_refresh_gun_ui()

func set_ammo(n: int) -> void:
	if _ammo_label:
		_ammo_label.text = "%d / ∞" % n

func _refresh_gun_ui() -> void:
	if not _pickup_btn:
		return
	var vis := started and not _ui_hidden
	_pickup_btn.visible = vis and _gun_mode == 1
	_fire_btn.visible = vis and _gun_mode == 2
	_reload_btn.visible = vis and _gun_mode == 2
	_inspect_btn.visible = vis and _gun_mode == 2
	_ammo_label.visible = vis and _gun_mode == 2
	_crosshair.visible = vis and _gun_mode == 2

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
	_refresh_gun_ui()
	_refresh_status_ui()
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
	_refresh_gun_ui()
	_refresh_status_ui()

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
	if Rect2(_hide_btn.global_position, _hide_btn.size).has_point(pos):
		return true
	for b in [_pickup_btn, _fire_btn, _reload_btn, _inspect_btn]:
		if b and b.visible and Rect2(b.global_position, b.size).has_point(pos):
			return true
	return false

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

# ---------------------------------------------------------------- Boss 与玩家状态 UI
var _boss_bar_wrap: VBoxContainer
var _boss_bar: ProgressBar
var _player_hp_wrap: HBoxContainer
var _player_hp_bar: ProgressBar
var _hint_label: Label
var _hint_tween: Tween
var _red_flash: ColorRect
var _vignette: TextureRect
var _fade_rect: ColorRect

func _bar_style(bar: ProgressBar, fill: Color, height_px: int) -> void:
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0, 0, 0, 0.45)
	bg.corner_radius_top_left = 6
	bg.corner_radius_top_right = 6
	bg.corner_radius_bottom_left = 6
	bg.corner_radius_bottom_right = 6
	var fg := StyleBoxFlat.new()
	fg.bg_color = fill
	fg.corner_radius_top_left = 6
	fg.corner_radius_top_right = 6
	fg.corner_radius_bottom_left = 6
	fg.corner_radius_bottom_right = 6
	bar.add_theme_stylebox_override("background", bg)
	bar.add_theme_stylebox_override("fill", fg)
	bar.custom_minimum_size = Vector2(bar.custom_minimum_size.x, height_px)
	bar.show_percentage = false

func _build_status_ui() -> void:
	# Boss 血条：顶部中央
	_boss_bar_wrap = VBoxContainer.new()
	_boss_bar_wrap.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_boss_bar_wrap.offset_left = -230
	_boss_bar_wrap.offset_right = 230
	_boss_bar_wrap.offset_top = 16
	_boss_bar_wrap.offset_bottom = 64
	var name_label := Label.new()
	name_label.text = "湖怪"
	name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	name_label.add_theme_font_size_override("font_size", 24)
	name_label.add_theme_color_override("font_color", Color(1, 0.95, 0.85, 0.98))
	name_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.6))
	name_label.add_theme_constant_override("shadow_offset_x", 2)
	name_label.add_theme_constant_override("shadow_offset_y", 2)
	_boss_bar_wrap.add_child(name_label)
	_boss_bar = ProgressBar.new()
	_boss_bar.min_value = 0
	_boss_bar.max_value = 40
	_boss_bar.value = 40
	_bar_style(_boss_bar, Color(0.88, 0.22, 0.20), 16)
	_boss_bar_wrap.add_child(_boss_bar)
	_boss_bar_wrap.visible = false
	add_child(_boss_bar_wrap)
	# 玩家血条：左下（摇杆上方）
	_player_hp_wrap = HBoxContainer.new()
	_player_hp_wrap.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_player_hp_wrap.offset_left = 30
	_player_hp_wrap.offset_right = 300
	_player_hp_wrap.offset_top = -300
	_player_hp_wrap.offset_bottom = -272
	var hp_label := Label.new()
	hp_label.text = "体力"
	hp_label.add_theme_font_size_override("font_size", 22)
	hp_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.92))
	hp_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.55))
	hp_label.add_theme_constant_override("shadow_offset_x", 2)
	hp_label.add_theme_constant_override("shadow_offset_y", 2)
	_player_hp_wrap.add_child(hp_label)
	_player_hp_bar = ProgressBar.new()
	_player_hp_bar.min_value = 0
	_player_hp_bar.max_value = 100
	_player_hp_bar.value = 100
	_player_hp_bar.custom_minimum_size = Vector2(190, 16)
	_bar_style(_player_hp_bar, Color(0.35, 0.85, 0.40), 16)
	_player_hp_wrap.add_child(_player_hp_bar)
	_player_hp_wrap.visible = false
	add_child(_player_hp_wrap)
	# 中央提示
	_hint_label = Label.new()
	_hint_label.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_hint_label.offset_left = -400
	_hint_label.offset_right = 400
	_hint_label.offset_top = 96
	_hint_label.offset_bottom = 140
	_hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint_label.add_theme_font_size_override("font_size", 30)
	_hint_label.add_theme_color_override("font_color", Color(1, 0.97, 0.88, 1))
	_hint_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.65))
	_hint_label.add_theme_constant_override("shadow_offset_x", 2)
	_hint_label.add_theme_constant_override("shadow_offset_y", 2)
	_hint_label.modulate.a = 0.0
	add_child(_hint_label)
	# 受击红闪
	_red_flash = ColorRect.new()
	_red_flash.color = Color(0.85, 0.10, 0.08, 0.0)
	_red_flash.set_anchors_preset(Control.PRESET_FULL_RECT)
	_red_flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_red_flash)
	# 减速暗角（径向渐变贴图，边缘压暗）
	_vignette = TextureRect.new()
	_vignette.texture = _make_vignette_texture()
	_vignette.set_anchors_preset(Control.PRESET_FULL_RECT)
	_vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vignette.modulate.a = 0.0
	add_child(_vignette)
	# 黑场（死亡复活转场）
	_fade_rect = ColorRect.new()
	_fade_rect.color = Color(0, 0, 0, 0)
	_fade_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_fade_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_fade_rect)

func _make_vignette_texture() -> Texture2D:
	var sz := 256
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var center := Vector2(sz, sz) * 0.5
	for y in sz:
		for x in sz:
			var d := Vector2(x, y).distance_to(center) / (sz * 0.52)
			var a := clampf((d - 0.55) / 0.45, 0.0, 1.0) * 0.55
			img.set_pixel(x, y, Color(0.05, 0.02, 0.08, a))
	return ImageTexture.create_from_image(img)

func show_boss_bar(max_hp: int) -> void:
	_boss_bar.max_value = max_hp
	_boss_bar.value = max_hp
	_boss_bar_wrap.visible = started and not _ui_hidden

func set_boss_hp(v: int) -> void:
	_boss_bar.value = v

func hide_boss_bar() -> void:
	_boss_bar_wrap.visible = false

func set_player_hp(v: int) -> void:
	_player_hp_bar.value = v

func show_hint(text: String, seconds: float) -> void:
	_hint_label.text = text
	if _hint_tween and _hint_tween.is_valid():
		_hint_tween.kill()
	_hint_tween = create_tween()
	_hint_tween.tween_property(_hint_label, "modulate:a", 1.0, 0.25)
	_hint_tween.tween_interval(seconds)
	_hint_tween.tween_property(_hint_label, "modulate:a", 0.0, 0.5)

func flash_red() -> void:
	var tw := create_tween()
	tw.tween_property(_red_flash, "color:a", 0.30, 0.05)
	tw.tween_property(_red_flash, "color:a", 0.0, 0.45)

func set_vignette(on: bool) -> void:
	var tw := create_tween()
	tw.tween_property(_vignette, "modulate:a", 1.0 if on else 0.0, 0.35)

func fade_black(alpha: float, dur: float) -> void:
	var tw := create_tween()
	tw.tween_property(_fade_rect, "color:a", alpha, dur)

func _refresh_status_ui() -> void:
	if _player_hp_wrap:
		_player_hp_wrap.visible = started and not _ui_hidden
	if _boss_bar_wrap and _boss_bar.value > 0 and _boss_bar_wrap.visible:
		_boss_bar_wrap.visible = started and not _ui_hidden

## 截图调试：跳过开屏
func debug_skip_splash() -> void:
	started = true
	_splash.visible = false
	_splash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_joy.visible = true
	_refresh_gun_ui()
	_refresh_status_ui()
