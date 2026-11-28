class_name Player
extends CharacterBody3D
## 第一人称漫步：重力贴地、摇杆移动（推幅定速）、触摸拖动转视角。

const WALK_SPEED := 4.0
const RUN_SPEED := 8.0
const EYE_HEIGHT := 1.62
const GRAVITY := 22.0

var yaw := 0.0
var pitch := 0.0
var _yaw_t := 0.0 ## 视角目标（输入写这里，实际角度每帧平滑追赶，去顿挫）
var _pitch_t := 0.0
var move_input := Vector2.ZERO ## 来自摇杆：x=右，y=后（屏幕下推为正）
var move_strength := 0.0
var locked := false ## 拾取动画等期间锁定移动输入
var speed_scale := 1.0 ## 外部效果倍率（Boss 笑声减速等）

var _head: Node3D
var camera: Camera3D

func _init() -> void:
	var shape := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.35
	cap.height = 1.7
	shape.shape = cap
	shape.position.y = 0.85
	add_child(shape)
	_head = Node3D.new()
	_head.position.y = EYE_HEIGHT
	add_child(_head)
	camera = Camera3D.new()
	camera.fov = 70.0
	camera.near = 0.08
	camera.far = 900.0
	_head.add_child(camera)
	floor_snap_length = 0.7
	floor_max_angle = deg_to_rad(55.0)

func setup(spawn: Vector3, look_target: Vector3) -> void:
	global_position = spawn
	var dir := (look_target - spawn)
	dir.y = 0.0
	yaw = atan2(-dir.x, -dir.z)
	pitch = -0.06
	_yaw_t = yaw
	_pitch_t = pitch
	_apply_look()

func _apply_look() -> void:
	rotation.y = yaw
	_head.rotation.x = pitch

func add_look(delta: Vector2) -> void:
	_yaw_t -= delta.x * 0.0038
	_pitch_t = clampf(_pitch_t - delta.y * 0.0038, deg_to_rad(-62.0), deg_to_rad(55.0))

func _physics_process(delta: float) -> void:
	# 视角平滑：实际角度指数追赶目标角度（跟手但不抖、不顿挫）
	var lk := 1.0 - exp(-24.0 * delta)
	yaw = lerp_angle(yaw, _yaw_t, lk)
	pitch = lerpf(pitch, _pitch_t, lk)
	_apply_look()
	if not is_on_floor():
		velocity.y -= GRAVITY * delta
	elif velocity.y < 0.0:
		velocity.y = -0.5
	var speed := WALK_SPEED * speed_scale
	if move_strength > 0.82:
		speed = lerpf(WALK_SPEED, RUN_SPEED, (move_strength - 0.82) / 0.18) * speed_scale
	var wish := Vector3.ZERO
	if locked:
		move_strength = 0.0
	elif move_strength > 0.04:
		var basis_yaw := Basis(Vector3.UP, yaw)
		wish = (basis_yaw * Vector3(move_input.x, 0.0, move_input.y)).normalized()
	# 移动平滑：水平速度指数逼近目标（起步/停步/变向不再一帧跳变）
	var ak := 1.0 - exp(-11.0 * delta)
	velocity.x = lerpf(velocity.x, wish.x * speed * minf(move_strength, 1.0), ak)
	velocity.z = lerpf(velocity.z, wish.z * speed * minf(move_strength, 1.0), ak)
	move_and_slide()
