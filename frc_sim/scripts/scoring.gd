## The scoring rules of this match. Default: 2026 REBUILT as frc_sim trains it (1 point per FUEL in an active HUB,
## 25 s ALLIANCE SHIFTS alternating, nothing for an inactive HUB, climbing off).
## FELIX_RULES=random (ai_match.gd): different rules every match, so F.E.L.I.X. learns to read the rules instead of
## memorising 2026's (owner 2026-12-09: keep F.E.L.I.X. flexible before the 2027 game exists). Only rules its
## behaviours can already play: points per piece, an AUTO bonus, how the HUBS open and close, a penalty for an
## inactive HUB, whether climbing counts and how much. Static, like piece.gd: one match per simulator at a time.
extends RefCounted

const Rules = preload("res://scripts/rules.gd")

static var PIECE_POINTS := Rules.FUEL_POINTS     # per piece in an active HUB
static var AUTO_MULT := 1                       # AUTO pieces count this many times
static var SHIFT_LENGTH := Rules.SHIFT_LENGTH   # s per ALLIANCE SHIFT (the HUBS alternate between 30 s and END GAME)
static var ALTERNATE := true                    # false: both HUBS stay open all match
static var INACTIVE_POINTS := 0                 # per piece in an inactive HUB (0 or -1)
static var CLIMB_ON := false                    # TOWER climbing counts (training default: off, game_core.gd)
static var TOWER_SCALE := 1.0                   # multiplies the TOWER points


static func use_default() -> void:
	PIECE_POINTS = Rules.FUEL_POINTS
	AUTO_MULT = 1
	SHIFT_LENGTH = Rules.SHIFT_LENGTH
	ALTERNATE = true
	INACTIVE_POINTS = 0
	CLIMB_ON = false
	TOWER_SCALE = 1.0


static func randomize(rng: RandomNumberGenerator) -> void:
	PIECE_POINTS = rng.randi_range(1, 5)
	AUTO_MULT = rng.randi_range(1, 3)
	SHIFT_LENGTH = rng.randf_range(10.0, 40.0)
	ALTERNATE = rng.randf() >= 0.3
	INACTIVE_POINTS = -1 if rng.randf() < 0.25 else 0
	CLIMB_ON = rng.randf() < 0.5
	TOWER_SCALE = rng.randf_range(0.5, 2.0)


static func tower_auto() -> int:
	return int(round(Rules.TOWER_AUTO_L1 * TOWER_SCALE))


static func tower_teleop(level: int) -> int:
	return int(round(Rules.TOWER_TELEOP[level - 1] * TOWER_SCALE))
