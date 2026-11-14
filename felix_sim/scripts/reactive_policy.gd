## Teacher for imitation learning on moving walls: the scripted baseline, but
## it backs off when something straight ahead (rays -30, 0, +30 degrees) is
## within 1.6 cells AND getting closer. It only uses the 18 observation values
## (version 2), so a network can copy it exactly.
extends RefCounted

const Scripted = preload("res://scripts/scripted_policy.gd")


static func act(obs: Array) -> Array:
	for i in [2, 3, 4]:
		if obs[i] * 6.0 < 1.6 and obs[11 + i] < -0.15:
			return [-1.0, 0.0]
	return Scripted.act(obs.slice(0, 11))
