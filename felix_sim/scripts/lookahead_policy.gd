## Reference driver for levels with moving walls: the scripted baseline plus a
## look-ahead. Before each step it simulates the next HORIZON steps (moving
## walls included) on a snapshot of the simulation; if driving on as the
## scripted baseline would leads to a hit, it tries to wait, back off or slow
## down instead, and keeps the first option that stays safe.
##
## It peeks into the future (it is allowed to: it only exists to prove that a
## level CAN be solved - the fairness check of levels and generated mazes).
## The AI never gets this; it only sees its 11 (or 18) observation values.
extends RefCounted

const Scripted = preload("res://scripts/scripted_policy.gd")

const HORIZON := 20          # steps simulated ahead (1 s)
const HOLD := 6              # steps an alternative is held before driving on again


## Chooses the action for the current state of `core` (core is left unchanged).
## The simulation is deterministic, so when a look-ahead shows that driving on
## like the baseline is safe for HORIZON steps, the next steps really are those
## steps: the next look-ahead is only needed when that safe stretch runs low.
static func act(core) -> Array:
	var base: Array = Scripted.act(core.build_observation())
	if core.movers.count() == 0:
		return base
	var key := "lookahead_safe_until_%d" % core.episode_count
	if core.steps < int(core.get_meta(key, -1)) - HORIZON / 2:
		return base
	# Drive on / wait / back off / slow down / dodge left or right.
	var options: Array = [base, [0.0, base[1]], [0.0, 0.0], [-1.0, 0.0], [-1.0, base[1]], [0.4, base[1]],
		[0.6, -1.0], [0.6, 1.0]]
	var best: Array = options[0]
	var best_survived := -1
	var snap: Dictionary = core.save_state()
	for k in options.size():
		var opt: Array = options[k]
		var survived := _rollout(core, opt, k == 0)
		core.load_state(snap)
		if survived >= HORIZON:
			if k == 0:
				core.set_meta(key, core.steps + HORIZON)
			return opt
		if survived > best_survived:
			best_survived = survived
			best = opt
	return best


## Steps survived (up to HORIZON) when holding `opt` for HOLD steps, then driving like the
## baseline. With is_base, every step is the baseline's own choice (exactly what act() will do).
static func _rollout(core, opt: Array, is_base: bool) -> int:
	for i in HORIZON:
		var a: Array = opt if i < HOLD and not is_base else Scripted.act(core.build_observation())
		var r: Dictionary = core.step(a[0], a[1])
		if r.event == "wall_hit":
			return i
		if r.done or r.truncated:
			return HORIZON
	return HORIZON
