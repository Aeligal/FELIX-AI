## A random FRC robot, as a robot profile (the format of assets/robots/*.json, for robot.gd apply_profile).
## FELIX_ROBOT=random (ai_match.gd): F.E.L.I.X.'s robots get a different one every match, so the model stays able to
## drive whatever robot the team builds (owner 2026-12-09: the real robot is not built yet, keep F.E.L.I.X. flexible).
## FELIX_ROBOT=random:NAME: one match in four uses assets/robots/NAME.json instead, so it keeps that robot too.
## Ranges: what FRC robots of 2026 field (a 24-30 in frame, 3.5-5.2 m/s swerve, short or long shooters, turret or not,
## no climber up to LEVEL 3, intake at the front or the back), and the cameras teams mount (a tag camera tilted up,
## a game-piece camera on the intake side tilted down; or one default camera).
extends RefCounted

const IN := 0.0254


static func profile(rng: RandomNumberGenerator) -> Dictionary:
	var back := rng.randf() < 0.35
	var spec := {
		"max_speed": rng.randf_range(3.5, 5.2),
		"max_accel": rng.randf_range(5.0, 11.0),
		"max_turn": rng.randf_range(2.5, 7.0),
		"half_size": (rng.randf_range(24.0, 30.0) / 2.0 + 3.5) * IN,
		"shot_rate": rng.randf_range(2.0, 10.0),
		"max_shot_range": rng.randf_range(2.0, 6.0),
		"turret": rng.randf() < 0.3,
		"climb_levels": [0, 1, 2, 3][_pick(rng, [0.3, 0.2, 0.2, 0.3])],
		"capacity": rng.randi_range(15, 45),
		"intake_interval": rng.randf_range(0.15, 0.5),
	}
	var layout := {"intake_back": back, "cameras": []}
	if rng.randf() >= 0.3:
		var tag_back := rng.randf() < 0.25
		var ball_back := back if rng.randf() < 0.85 else not back
		layout.cameras = [_camera(rng, "tag_camera", ["tags", "robots"], tag_back, -35.0, 5.0),
			_camera(rng, "ball_camera", ["balls", "robots"], ball_back, -5.0, 25.0)]   # the ball camera last
	return {"from_code": spec, "layout": layout}


## A camera on the front or back edge of the frame; pitch_deg > 0 looks down (camera_spec.gd).
static func _camera(rng: RandomNumberGenerator, name: String, sees: Array, back: bool, pitch_lo: float, pitch_hi: float) -> Dictionary:
	var c := {"name": name, "sees": sees,
		"mount_forward": rng.randf_range(0.25, 0.42) * (-1.0 if back else 1.0),
		"mount_side": rng.randf_range(-0.15, 0.15),
		"mount_yaw_deg": 180.0 if back else 0.0,
		"mount_height": rng.randf_range(0.2, 0.7),
		"pitch_deg": rng.randf_range(pitch_lo, pitch_hi)}
	if rng.randf() < 0.5:
		c["focal_px"] = rng.randf_range(160.0, 420.0)   # 320 px wide: about 90 to 42 degrees across
	return c


static func _pick(rng: RandomNumberGenerator, weights: Array) -> int:
	var x := rng.randf()
	for i in weights.size():
		x -= weights[i]
		if x < 0.0:
			return i
	return weights.size() - 1
