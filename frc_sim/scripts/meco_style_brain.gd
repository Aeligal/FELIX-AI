## A scripted opponent in the style of MECO Robotics' AutoDrive, written by DRIFT from the ideas in AutoDrive's
## public README (no AutoDrive code is used: it has no license). It is NOT MECO's model.
## Like AutoDrive, a deterministic strategy picks the objective and a planner drives: here the strategy replaces
## F.E.L.I.X.'s network and feeds the same coded skills (felix_pilot.gd), so a match against F.E.L.I.X. compares
## strategy only, with the same robots, skills and sensors (felix_obs.gd).
## Strategy (expected yield of the next minutes):
##   END GAME: climb; last DUMP_AT s: score whatever it holds. AUTO: score the preload, then collect.
##   Full, or loaded enough with its HUB active within SOON s: score (wait at the ring for the shift).
##   Its HUB inactive (the opponents' active): robot 3 defends the opponents' best scorer, 1 and 2 collect.
##   Nothing seen or remembered to collect: refill at the DEPOT / OUTPOST.
## Lanes spread the three robots across the field (number 1 / 2 / 3).
extends RefCounted

const Rules = preload("res://scripts/rules.gd")

enum { COLLECT, SCORE, CLIMB, DEFEND, HERD, REFILL }
static var SOON := 4.0           # s: its HUB turns active this soon, so head for the ring now
static var LOADED := 12          # FUEL: worth a trip once the HUB is (about to be) active
const CLIMB_AT := 22.0       # s left
const DUMP_AT := 15.0        # s left: anything held is worth more scored than carried
static var DEFENDER := 3
const LANES := [-0.6, 0.0, 0.6]


## The 7 numbers felix_pilot.decide() takes: one score per behaviour (the chosen one 1, the rest 0) and the lane.
static func choose(core, r, remembered_balls: float, sees_ball: bool) -> PackedFloat32Array:
	var a: String = r.alliance
	var b := COLLECT
	var loaded: bool = r.held.size() >= mini(LOADED, r.capacity)
	if r.climb_levels > 0 and core.time_left() < CLIMB_AT:
		b = CLIMB
	elif r.held.size() > 0 and core.time_left() < DUMP_AT:
		b = SCORE
	elif core.t < Rules.AUTO_END:
		b = SCORE if r.held.size() > 0 else COLLECT
	elif r.held.size() >= r.capacity or (loaded and core.hub_active(a, core.t + SOON)):
		b = SCORE
	elif r.number == DEFENDER and not core.hub_active(a, core.t + SOON):
		b = DEFEND
	elif not sees_ball and remembered_balls < 1.0:
		b = REFILL
	var out := PackedFloat32Array([0, 0, 0, 0, 0, 0, LANES[r.number - 1] / 2.0])
	out[b] = 1.0
	return out


## One decision for robot `index` (its FelixObs is refreshed as F.E.L.I.X.'s would be).
static func decide(core, obs, index: int) -> PackedFloat32Array:
	obs.observe(core)
	var mem := 0.0
	for v in obs.ball_mem:
		mem += v
	return choose(core, core.robots[index], mem, obs.nearest_ball != Vector2.INF)
