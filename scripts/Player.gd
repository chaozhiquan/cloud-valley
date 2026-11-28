class_name Player
extends CharacterBody3D
## 第一人称漫步：重力贴地、摇杆移动（推幅定速）、触摸拖动转视角。

const WALK_SPEED := 4.0
const RUN_SPEED := 8.0
const EYE_HEIGHT := 1.62
const GRAVITY := 22.0

var yaw := 0.0
var pitch := 0.0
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
	_apply_look()

func _apply_look() -> void:
	rotation.y = yaw
	_head.rotation.x = pitch

func add_look(delta: Vector2) -> void:
	yaw -= delta.x * 0.0042
	pitch = clampf(pitch - delta.y * 0.0042, deg_to_rad(-62.0), deg_to_rad(55.0))
	_apply_look()

func _physics_process(delta: float) -> void:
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
	velocity.x = wish.x * speed * minf(move_strength, 1.0)
	velocity.z = wish.z * speed * minf(move_strength, 1.0)
	move_and_slide()
