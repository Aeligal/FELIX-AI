## Hand-written baseline controller. It uses ONLY the observation vector,
## exactly like the AI does. The C++ ScriptedAgent is a line-by-line port.
## If this cannot reach the goal, the sim or the reward is wrong, not the AI.
extends RefCounted


static func act(obs: Array) -> Array[float]:
	# Bearing to the waypoint, in radians. Positive = waypoint is to the right.
	var bearing := atan2(obs[7], obs[8])
	var turn := clampf(2.0 * bearing, -1.0, 1.0)

	# Drive forward only when roughly facing the waypoint.
	var forward := 0.0
	if absf(bearing) < 0.35:
		forward = 1.0
	elif absf(bearing) < 1.0:
		forward = 0.4

	# Slow down when the front ray (index 3) sees a wall close ahead.
	var front_cells: float = obs[3] * 6.0
	if front_cells < 1.0:
		forward = minf(forward, 0.3)

	return [forward, turn]
