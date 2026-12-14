## Scripted opponents with clearly different styles, so F.E.L.I.X. meets teams that are worth telling apart
## (scout.gd gives it their profile during the match). Like meco_style_brain.gd, a fixed strategy picks the
## behaviour and the same coded skills (felix_pilot.gd) do it: same robots, same sensors, only the plan differs.
##   defence  robots 2 and 3 defend all TELEOP; robot 1 collects and scores
##   hoard    robots 2 and 3 push the NEUTRAL ZONE balls to their side all TELEOP; robot 1 collects and scores
##   cycle    all three make short, fast trips: a few balls, score, again; nobody defends
##   zone     nobody leaves its own side: robots 1 and 2 live off the DEPOT / OUTPOST, robot 3 pulls balls in
## All of them: AUTO = score the preload then collect; END GAME = climb, and score what is held in the last seconds.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")
const Meco = preload("res://scripts/meco_style_brain.gd")

enum { COLLECT, SCORE, CLIMB, DEFEND, HERD, REFILL }
const STYLES := ["defence", "hoard", "cycle", "zone"]
const SOON := 4.0            # s: its HUB turns active this soon, so head for the ring now
const LOADED := 12           # FUEL worth a trip (cycle: SHORT_LOAD)
const SHORT_LOAD := 4
const LANES := [-0.6, 0.0, 0.6]


## The 7 numbers felix_pilot.decide() takes: one score per behaviour (the chosen one 1, the rest 0) and the lane.
static func choose(style: String, core, r, remembered_balls: float, sees_ball: bool) -> PackedFloat32Array:
	var a: String = r.alliance
	var held: int = r.held.size()
	var active_soon: bool = core.hub_active(a, core.t + (8.0 if style == "cycle" else SOON))
	var load: int = mini(SHORT_LOAD if style == "cycle" else LOADED, r.capacity)
	var b := COLLECT
	if r.climb_levels > 0 and core.time_left() < Meco.CLIMB_AT:
		b = CLIMB
	elif held > 0 and core.time_left() < Meco.DUMP_AT:
		b = SCORE
	elif core.t < Rules.AUTO_END:
		b = SCORE if held > 0 else COLLECT
	elif held >= r.capacity or (held >= load and active_soon):
		b = SCORE
	elif style == "defence" and r.number != 1:
		b = DEFEND
	elif style == "hoard" and r.number != 1:
		b = HERD
	elif style == "zone":
		b = HERD if r.number == 3 else REFILL
	elif not sees_ball and remembered_balls < 1.0:
		b = REFILL
	var out := PackedFloat32Array([0, 0, 0, 0, 0, 0, LANES[r.number - 1] / 2.0])
	out[b] = 1.0
	return out


## One decision for robot `index` (its FelixObs is refreshed as F.E.L.I.X.'s would be).
static func decide(style: String, core, obs, index: int) -> PackedFloat32Array:
	if style == "meco":
		return Meco.decide(core, obs, index)
	obs.observe(core)
	var mem := 0.0
	for v in obs.ball_mem:
		mem += v
	return choose(style, core, core.robots[index], mem, obs.nearest_ball != Vector2.INF)
