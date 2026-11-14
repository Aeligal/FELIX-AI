## FRC 2026 "REBUILT": field dimensions, match timing and scoring, from the 2026 Game Manual (sections 5-7).
## Units: metres, seconds. Field frame: x along the field from the BLUE alliance wall (x = 0) to the RED
## alliance wall (x = FIELD_LENGTH); y across it (0 .. FIELD_WIDTH), seen from above. The field is
## point-symmetric: red's elements are blue's rotated 180 degrees about the field centre.
## Values marked APPROX are not given in the manual text (only in the field drawings); see FIELD.md.
extends RefCounted

const IN := 0.0254   # metres per inch

# --- Field (manual 5.2) ------------------------------------------------------------------------
const FIELD_LENGTH := 651.2 * IN          # 16.54 m, alliance wall to alliance wall
const FIELD_WIDTH := 317.7 * IN           # 8.07 m, guardrail to guardrail
const CENTER := Vector2(FIELD_LENGTH / 2.0, FIELD_WIDTH / 2.0)
const ALLIANCE_ZONE_DEPTH := 158.6 * IN   # 4.03 m from the alliance wall; its edge is the ROBOT STARTING LINE

# HUB: 47 x 47 in, centred across the field, between two BUMPS; its near face is on the alliance zone edge.
const HUB_SIZE := 47.0 * IN
const HUB_CENTER_X := ALLIANCE_ZONE_DEPTH + HUB_SIZE / 2.0          # 4.63 m (blue)
const HUB_OPENING_RADIUS := 41.7 * IN / 2.0                         # hexagonal top opening, 41.7 in across
const HUB_OPENING_HEIGHT := 72.0 * IN                               # front edge 72 in (1.83 m) off the carpet
const HUB_EXITS := 4                                                # exits at the base, facing the NEUTRAL ZONE

# BUMPS (2 per alliance, either side of the HUB): 73.0 in wide (across), 44.4 in deep, 6.5 in tall.
const BUMP_WIDTH := 73.0 * IN
const BUMP_DEPTH := 44.4 * IN
# TRENCHES (2 per alliance, from the BUMP to the guardrail): 65.65 in wide, 47.0 in deep; the arm leaves
# 50.34 in x 22.25 in of clearance, so only ROBOTS at most 22.25 in tall drive under it.
const TRENCH_DEPTH := 47.0 * IN
const TRENCH_CLEAR_WIDTH := 50.34 * IN
const TRENCH_CLEAR_HEIGHT := 22.25 * IN

# TOWER (1 per alliance, in the alliance wall between DRIVER STATIONS 2 and 3): 49.25 in wide, 45.0 in deep.
const TOWER_WIDTH := 49.25 * IN
const TOWER_DEPTH := 45.0 * IN
const TOWER_CENTER_Y := FIELD_WIDTH / 2.0 + 34.5 * IN   # APPROX: halfway between DS2 (centre) and DS3
const RUNG_HEIGHTS := [27.0 * IN, 45.0 * IN, 63.0 * IN] # LOW, MID, HIGH

# DEPOT (1 per alliance, along the alliance wall): 42.0 in wide, 27.0 in deep, 24 FUEL.
const DEPOT_WIDTH := 42.0 * IN
const DEPOT_DEPTH := 27.0 * IN
const DEPOT_CENTER_Y := FIELD_WIDTH - 60.0 * IN          # APPROX: on the DS3 side, beyond the TOWER
# OUTPOST (1 per alliance, where the guardrail meets the alliance wall): the human player passes FUEL to
# robots through a 32.0 in opening at floor level; its chute holds about 25 (24 staged) FUEL.
const OUTPOST_OPENING := 32.0 * IN
const OUTPOST_CENTER_Y := 0.0 + 20.0 * IN                # APPROX: the DS1 corner

# NEUTRAL ZONE FUEL box: about 206.0 in (across) x 72.0 in (along), on the centre line.
const NEUTRAL_BOX := Vector2(72.0 * IN, 206.0 * IN)

# --- FUEL (manual 6.2) -------------------------------------------------------------------------
const FUEL_DIAMETER := 5.91 * IN          # 0.150 m
const FUEL_RADIUS := FUEL_DIAMETER / 2.0
const FUEL_TOTAL := 504
const FUEL_PER_DEPOT := 24
const FUEL_PER_OUTPOST := 24
const FUEL_PRELOAD_MAX := 8               # per ROBOT at the start (G303)

# --- ROBOTS (manual 8: R103-R107, R405) --------------------------------------------------------
const ROBOT_MAX_PERIMETER := 110.0 * IN   # frame perimeter (bumpers excluded)
const ROBOT_MAX_HEIGHT := 30.0 * IN
const ROBOT_MAX_EXTENSION := 12.0 * IN

# --- Match timing (manual 6.4), seconds from the start ---------------------------------------
const AUTO_END := 20.0
const TRANSITION_END := 30.0              # TELEOP starts with a 10 s TRANSITION SHIFT
const SHIFT_LENGTH := 25.0                # ALLIANCE SHIFTS 1-4
const ENDGAME_START := 130.0              # last 30 s
const MATCH_END := 160.0                  # 2:40
const AUTO_SCORING_GRACE := 3.0           # FUEL still counts for AUTO 3 s after AUTO ends
const INACTIVE_GRACE := 3.0               # a HUB still scores 3 s after it deactivates

# --- Points (manual 6.5) -----------------------------------------------------------------------
const FUEL_POINTS := 1                    # per FUEL in an ACTIVE HUB (AUTO and TELEOP)
const TOWER_AUTO_L1 := 15                 # max 2 ROBOTS per alliance
const TOWER_AUTO_L1_MAX_ROBOTS := 2
const TOWER_TELEOP := [10, 20, 30]        # LEVEL 1 / 2 / 3; one level per ROBOT in TELEOP
const MINOR_FOUL := 5                     # credited to the opponent
const MAJOR_FOUL := 15
const PIN_LIMIT := 3.0                    # G418: no PIN longer than 3 s
const RP_ENERGIZED := 100                 # FUEL in an active HUB
const RP_SUPERCHARGED := 360
const RP_TRAVERSAL := 50                  # TOWER points


## Which way an alliance attacks: +1 for blue (its wall at x = 0), -1 for red.
static func side(alliance: String) -> float:
	return 1.0 if alliance == "blue" else -1.0


## Blue-frame point mirrored for red (180 degree rotation about the field centre).
static func for_alliance(p: Vector2, alliance: String) -> Vector2:
	return p if alliance == "blue" else Vector2(FIELD_LENGTH - p.x, FIELD_WIDTH - p.y)


static func hub_center(alliance: String) -> Vector2:
	return for_alliance(Vector2(HUB_CENTER_X, FIELD_WIDTH / 2.0), alliance)


## True if x (a robot's nearest bumper edge) is inside that alliance's ALLIANCE ZONE.
static func in_alliance_zone(x: float, alliance: String) -> bool:
	return x <= ALLIANCE_ZONE_DEPTH if alliance == "blue" else x >= FIELD_LENGTH - ALLIANCE_ZONE_DEPTH
