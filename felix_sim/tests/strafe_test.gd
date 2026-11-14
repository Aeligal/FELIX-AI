## Strafing (slide sideways without turning; the wheels steer 360 degrees):
##   godot --headless --path felix_sim --script res://tests/strafe_test.gd
extends SceneTree

const Config = preload("res://scripts/config.gd")
const SimCore = preload("res://scripts/sim_core.gd")
const AiProtocol = preload("res://scripts/ai_protocol.gd")

const ROOM := "######################\n#....................#\n#....................#\n#.........S..........#\n#....................#\n#...................G#\n######################\n"

var checks := 0
var fails := 0


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _core() -> SimCore:
	var c := SimCore.new()
	_check(c.load_level_text(ROOM) == "", "test room loads")
	c.reset(1)
	return c


func _initialize() -> void:
	var step_s := Config.TICK_DT * Config.TICKS_PER_STEP
	# Strafe right: moves along the robot's right side, heading unchanged, at STRAFE_FACTOR x max speed.
	var c := _core()
	var h: float = c.heading
	var p0: Vector2 = c.pos
	c.step(0.0, 0.0, 1.0)
	var d: Vector2 = c.pos - p0
	var right := Vector2(-sin(h), cos(h))
	_check(c.heading == h, "strafing does not turn")
	_check(absf(d.dot(right) - Config.STRAFE_FACTOR * Config.MAX_FORWARD_SPEED * step_s) < 1e-3, "strafe +1 slides right at the strafe speed")
	_check(absf(d.dot(Vector2(cos(h), sin(h)))) < 1e-3, "strafing does not move forward")
	# Strafe left is the mirror image.
	c = _core()
	p0 = c.pos
	c.step(0.0, 0.0, -1.0)
	_check((c.pos - p0).dot(right) < -1.0, "strafe -1 slides left")
	# Forward + strafe together never exceeds max speed.
	c = _core()
	p0 = c.pos
	c.step(1.0, 0.0, 1.0)
	_check(absf((c.pos - p0).length() - Config.MAX_FORWARD_SPEED * step_s) < 1e-3, "forward + strafe capped at max speed")
	# Without strafe: exactly the old motion (2-value actions unchanged).
	var a := _core()
	var b := _core()
	for k in 20:
		a.step(0.7, 0.3)
		b.step(0.7, 0.3, 0.0)
	_check(a.pos == b.pos and a.heading == b.heading, "no strafe = the old motion")
	# Sliding into a wall is a wall hit.
	c = _core()
	var hit := false
	for k in 400:
		var r: Dictionary = c.step(0.0, 0.0, 1.0)
		if r.done:
			hit = r.event == "wall_hit"
			break
	_check(hit, "strafing into a wall is a wall hit")
	# save / load keeps the strafe speed.
	c = _core()
	c.step(0.0, 0.0, 0.8)
	var st: Dictionary = c.save_state()
	c.step(0.0, 0.0, -1.0)
	c.load_state(st)
	_check(absf(c.strafe_speed - 0.8 * Config.STRAFE_FACTOR * Config.MAX_FORWARD_SPEED) < 1e-6, "save/load keeps the strafe speed")
	# Protocol: 2 actions by default; a hello with "action_size":3 switches to [forward, turn, strafe].
	c = _core()
	var p := AiProtocol.new(c)
	var hello = JSON.parse_string(p.handle_line('{"cmd":"hello"}').reply)
	_check(int(hello.action_size) == 2, "default: 2 actions")
	hello = JSON.parse_string(p.handle_line('{"cmd":"hello","action_size":3}').reply)
	_check(hello.get("ok", false) and int(hello.action_size) == 3, "hello can ask for 3 actions")
	p.handle_line('{"cmd":"reset","seed":1}')
	var r1 = JSON.parse_string(p.handle_line('{"cmd":"step","action":[0,0,1]}').reply)
	_check(r1.has("obs") and c.strafe_speed > 0.0, "step with 3 actions strafes")
	_check(JSON.parse_string(p.handle_line('{"cmd":"step","action":[0,0]}').reply).has("error"), "2 actions after asking for 3 is an error")
	_check(JSON.parse_string(p.handle_line('{"cmd":"hello","action_size":4}').reply).has("error"), "action_size 4 is an error")
	hello = JSON.parse_string(p.handle_line('{"cmd":"hello","action_size":2}').reply)
	_check(int(hello.action_size) == 2, "hello can go back to 2 actions")
	# Dodge practice start: in a moving wall's path, clear of walls; standing still is usually hit.
	var MazeGenerator = load("res://scripts/maze_generator.gd")
	var placed := 0
	var hit_if_still := 0
	var clean := true
	for k in 12:
		var core = MazeGenerator.generate(4242 + k, 2, "moving").core
		core.start_dodge = true
		core.reset(4242 + k)
		if core.pos == core.start_position():
			continue
		placed += 1
		clean = clean and not core.circle_hits_wall(core.pos, Config.ROBOT_RADIUS) and not core.movers.hits_circle(core.pos, Config.ROBOT_RADIUS)
		for t in 60:
			var r: Dictionary = core.step(0.0, 0.0, 0.0)
			if r.done:
				hit_if_still += 1 if r.event == "wall_hit" else 0
				break
	_check(placed >= 9, "dodge start found in most moving mazes (%d of 12)" % placed)
	_check(clean, "dodge start touches no wall")
	_check(hit_if_still * 10 >= placed * 6, "standing still at a dodge start is usually hit (%d of %d)" % [hit_if_still, placed])
	var plain := SimCore.new()
	plain.load_level_text(ROOM)
	plain.start_dodge = true
	plain.reset(1)
	_check(plain.pos == plain.start_position(), "no moving walls: normal start")
	var pd := AiProtocol.new(_core())
	_check(JSON.parse_string(pd.handle_line('{"cmd":"reset","seed":1,"start_dodge":1}').reply).has("error"), "start_dodge must be true/false")
	print("== %d checks, %d failures ==" % [checks, fails])
	quit(1 if fails > 0 else 0)
