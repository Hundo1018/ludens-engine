# The #25 scenes of ludens-engine (docs/bench-mobile.md) in Godot 4, the same definitions as app/bench.mojo:
#   boxes: a static floor box (half 400 x 1 x 400 at y = -1) and n unit cubes (half 0.5, mass 1) in one layer on it,
#          a square grid of side ceil(sqrt(n)) at 1.2 m spacing, centres at y = 0.55;
#   stack: the floor and `boxes` cubes in one column with a 0.01 m gap, `ticks` ticks; the largest horizontal distance
#          any cube moved from its start.
# Fixed tick 1/60 s, gravity 9.81, each scene in a fresh physics space. Bodies go straight to PhysicsServer3D (no nodes); each frame their transforms are
# copied into one MultiMesh, the work app/bench.mojo calls the pose gather.
# With bench.json "sustain": [n, frames, seconds > 0], then runs that scene back to back for those seconds (#25).
# Reads res://bench.json; prints one line `LUDENS_GODOT {...}` and quits. scripts/phone_check.py writes the project.
extends Node3D

var cfg := {}
var space: RID
var shape: RID
var floor_shape: RID
var bodies: Array[RID] = []
var floor_body: RID
var mm: MultiMesh
var results := {}
var queue: Array = []
var current := {}
var ticks := 0
var phys_us: Array[float] = []
var gather_us: Array[float] = []
var frame_us: Array[float] = []
var last_frame := 0
var starts: Array[Vector3] = []
var worst := 0.0
var physics_end := 0
var physics_ran := false
var sustain_t0 := 0


func _ready() -> void:
	cfg = JSON.parse_string(FileAccess.get_file_as_string("res://bench.json"))
	shape = PhysicsServer3D.box_shape_create()
	PhysicsServer3D.shape_set_data(shape, Vector3(0.5, 0.5, 0.5))
	floor_shape = PhysicsServer3D.box_shape_create()
	PhysicsServer3D.shape_set_data(floor_shape, Vector3(400, 1, 400))
	mm = MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	var box := BoxMesh.new()
	box.size = Vector3.ONE
	mm.mesh = box
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	add_child(mmi)
	var cam := Camera3D.new()
	cam.position = Vector3(0, 40, 60)
	add_child(cam)
	cam.look_at(Vector3.ZERO)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	add_child(sun)
	results = {"engine": ProjectSettings.get_setting("physics/3d/physics_engine"), "godot": Engine.get_version_info().string,
		"os": OS.get_name(), "model": OS.get_model_name(), "processors": OS.get_processor_count(),
		"headless": DisplayServer.get_name() == "headless",
		"worker_threads": ProjectSettings.get_setting("threading/worker_pool/max_threads")}
	for n in cfg["n"]:
		queue.append({"kind": "boxes", "n": int(n[0]), "frames": int(n[1])})
	queue.append({"kind": "stack", "n": int(cfg["stack"][0]), "frames": int(cfg["stack"][1])})
	_next()


func _add_body(pos: Vector3, s: RID, mass: float, fixed: bool) -> RID:
	var b := PhysicsServer3D.body_create()
	PhysicsServer3D.body_set_mode(b, PhysicsServer3D.BODY_MODE_STATIC if fixed else PhysicsServer3D.BODY_MODE_RIGID)
	PhysicsServer3D.body_add_shape(b, s)
	if not fixed:
		PhysicsServer3D.body_set_param(b, PhysicsServer3D.BODY_PARAM_MASS, mass)
	PhysicsServer3D.body_set_state(b, PhysicsServer3D.BODY_STATE_TRANSFORM, Transform3D(Basis(), pos))
	PhysicsServer3D.body_set_space(b, space)
	return b


func _clear() -> void:
	for b in bodies:
		PhysicsServer3D.free_rid(b)
	bodies.clear()
	if floor_body.is_valid():
		PhysicsServer3D.free_rid(floor_body)
	if space.is_valid():
		PhysicsServer3D.space_set_active(space, false)
		PhysicsServer3D.free_rid(space)


func _next() -> void:
	_clear()
	# the sustained run (#25): the `sustain` scene back to back until its seconds have passed, one row per block
	var sus: Array = cfg.get("sustain", [0, 0, 0])
	if queue.is_empty() and float(sus[2]) > 0:
		if sustain_t0 == 0:
			sustain_t0 = Time.get_ticks_msec()
			results["sustained"] = []
		if Time.get_ticks_msec() - sustain_t0 < float(sus[2]) * 1000.0:
			queue.append({"kind": "boxes", "n": int(sus[0]), "frames": int(sus[1]), "sustain": true})
	if queue.is_empty():
		print("LUDENS_GODOT " + JSON.stringify(results))
		get_tree().quit()
		return
	current = queue.pop_front()
	ticks = 0
	phys_us.clear()
	gather_us.clear()
	frame_us.clear()
	starts.clear()
	worst = 0.0
	# each scene in a space of its own, so nothing of the one before (contacts, islands, sleep) carries over
	space = PhysicsServer3D.space_create()
	PhysicsServer3D.area_set_param(space, PhysicsServer3D.AREA_PARAM_GRAVITY, 9.81)
	PhysicsServer3D.area_set_param(space, PhysicsServer3D.AREA_PARAM_GRAVITY_VECTOR, Vector3(0, -1, 0))
	PhysicsServer3D.space_set_active(space, true)
	floor_body = _add_body(Vector3(0, -1, 0), floor_shape, 0.0, true)
	var n: int = current["n"]
	if current["kind"] == "boxes":
		var side := 1
		while side * side < n:
			side += 1
		var half := side * 0.6
		for i in n:
			bodies.append(_add_body(Vector3((i % side) * 1.2 - half, 0.55, (i / side) * 1.2 - half), shape, 1.0, false))
	else:
		for k in n:
			var p := Vector3(0, 0.5 + k * 1.01, 0)
			starts.append(p)
			bodies.append(_add_body(p, shape, 1.0, false))
	mm.instance_count = bodies.size()
	last_frame = Time.get_ticks_usec()


func _physics_process(_delta: float) -> void:
	if current.is_empty():
		return
	ticks += 1
	if current["kind"] == "stack":
		for i in bodies.size():
			var t: Transform3D = PhysicsServer3D.body_get_state(bodies[i], PhysicsServer3D.BODY_STATE_TRANSFORM)
			worst = max(worst, Vector2(t.origin.x, t.origin.z).length())
	if ticks >= int(current["frames"]) + 2:
		_finish()
		return
	# Godot runs the physics step after the _physics_process callbacks of the same tick, then _process: the time from
	# here to the next _process is the step (Performance's TIME_PHYSICS_PROCESS is refreshed only once a second)
	physics_ran = true
	physics_end = Time.get_ticks_usec()


func _process(_delta: float) -> void:
	if current.is_empty():
		return
	var now := Time.get_ticks_usec()
	if physics_ran and ticks > 2:
		phys_us.append(now - physics_end)
	physics_ran = false
	frame_us.append(now - last_frame)
	last_frame = now
	var t0 := Time.get_ticks_usec()
	for i in bodies.size():
		mm.set_instance_transform(i, PhysicsServer3D.body_get_state(bodies[i], PhysicsServer3D.BODY_STATE_TRANSFORM))
	gather_us.append(Time.get_ticks_usec() - t0)


func _mean(v: Array[float]) -> float:
	var t := 0.0
	for x in v:
		t += x
	return t / max(1, v.size())


func _median(v: Array[float]) -> float:
	if v.is_empty():
		return -1.0
	var s := v.duplicate()
	s.sort()
	return s[s.size() / 2]


func _p95(v: Array[float]) -> float:
	if v.is_empty():
		return -1.0
	var s := v.duplicate()
	s.sort()
	return s[int(s.size() * 0.95)]


func _finish() -> void:
	if current.get("sustain", false):
		results["sustained"].append({"t_s": (Time.get_ticks_msec() - sustain_t0) / 1000.0, "physics_ms": _median(phys_us) / 1000.0,
			"physics_ms_mean": _mean(phys_us) / 1000.0})
		current = {}
		_next()
		return
	var key := str(current["n"]) if current["kind"] == "boxes" else "stack"
	var r := {"ticks": ticks - 2, "physics_ms_p50": _median(phys_us) / 1000.0, "physics_ms_p95": _p95(phys_us) / 1000.0,
		"physics_ms_mean": _mean(phys_us) / 1000.0, "steps_timed": phys_us.size(),
		"gather_ms_p50": _median(gather_us) / 1000.0, "frame_ms_p50": _median(frame_us) / 1000.0, "frame_ms_p95": _p95(frame_us) / 1000.0}
	if current["kind"] == "stack":
		r["drift_um"] = int(round(worst * 1e6))
	results[key] = r
	current = {}
	_next()
