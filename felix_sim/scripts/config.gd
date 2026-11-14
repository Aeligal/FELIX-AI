## Every tunable number of the game lives here, in one place.
## Change a value here and both human mode and AI mode use it.
extends RefCounted

# --- World geometry -------------------------------------------------------
const CELL_SIZE := 32.0          # pixels per level cell
const ROBOT_RADIUS := 10.0       # pixels
const LEVELS_DIR := "res://levels"   # levelNN.txt files, found automatically
const LEVEL_PATH := "res://levels/level01.txt"   # default level (tests, fallback)
const MAX_LEVEL_WIDTH := 40      # cells
const MAX_LEVEL_HEIGHT := 24     # cells

# --- Robot motion (forward + turn, like the real drivetrain) -------------
const MAX_FORWARD_SPEED := 110.0 # px/s at forward = +1
const REVERSE_FACTOR := 0.5      # reverse is half speed
const MAX_TURN_RATE := 2.5       # rad/s at turn = +/-1; positive = clockwise on screen
# Strafing (2026-10-16): the wheels steer 360 degrees (swerve drive), so the robot can also slide
# sideways without turning. strafe = +1 slides right at STRAFE_FACTOR x max speed (like D in WASD).
# Moving forward and sideways together never exceeds MAX_FORWARD_SPEED.
const STRAFE_FACTOR := 0.5       # sideways at half speed, like reverse

# --- Timing ---------------------------------------------------------------
const CONTROL_HZ := 20           # one step() = one control decision
const TICKS_PER_STEP := 3        # integration ticks per step (3 x 1/60 s)
const TICK_DT := 1.0 / 60.0

# --- Observation ----------------------------------------------------------
const OBS_SIZE := 11
const ACTION_SIZE := 2          # [forward, turn]; a client may ask for 3 in hello: [forward, turn, strafe]
const ACTION_SIZE_STRAFE := 3
const RAY_ANGLES_DEG: Array[float] = [-90.0, -60.0, -30.0, 0.0, 30.0, 60.0, 90.0]
const RAY_MAX_CELLS := 6.0       # rays report distance / (6 cells)
const WAYPOINT_LOOKAHEAD_CELLS := 2.0

# --- Navigation field (used for waypoint + path distance) -----------------
const NAV_SUBDIV := 4            # each cell is split into 4x4 sub-cells
const NAV_CLEARANCE := 18.0      # px: sub-cells closer than this to a wall are avoided

# --- Episodes and reward --------------------------------------------------
const START_JITTER_DEG := 10.0   # reset(seed) adds +/- this to the start heading
const MAX_EPISODE_STEPS := 600   # AI episodes are truncated after this
const REWARD_PROGRESS := 1.0     # per cell of shortest-path distance gained
const REWARD_GOAL := 10.0
const REWARD_WALL := -5.0
const REWARD_TIME := -0.01       # every step

# --- Network --------------------------------------------------------------
const PROTOCOL_VERSION := 1
const DEFAULT_PORT := 9090
const DEFAULT_BIND := "0.0.0.0"

# --- Random maze generator (maze_generator.gd) ------------------------------
# width: corridor width in cells (walls between corridors are 1 cell);
# cols x rows: corridor blocks (map = cols*(width+1)+1 by rows*(width+1)+1 cells);
# straight: chance the carving keeps going straight (high = long corridors,
# low = zig-zags); route: min/max blocks from S to G (keeps every route short
# enough for MAX_EPISODE_STEPS); dead_ends: chance each side branch is kept.
const MAZE_DIFFICULTIES: Array[Dictionary] = [
	{"name": "Easy", "width": 3, "cols": 5, "rows": 4, "straight": 0.8, "route": [4, 8], "dead_ends": 0.0},
	{"name": "Medium", "width": 3, "cols": 7, "rows": 5, "straight": 0.6, "route": [6, 12], "dead_ends": 0.3},
	{"name": "Narrow", "width": 2, "cols": 8, "rows": 6, "straight": 0.5, "route": [8, 16], "dead_ends": 0.5},
	{"name": "Hard", "width": 2, "cols": 11, "rows": 7, "straight": 0.35, "route": [12, 22], "dead_ends": 0.8},
	{"name": "Expert", "width": 2, "cols": 13, "rows": 7, "straight": 0.2, "route": [16, 28], "dead_ends": 1.0},
]

# --- Moving walls (movers.gd) -------------------------------------------------
# Level files describe them in ';mover' lines (see levels/moving/README.md).
const MOVING_LEVELS_DIR := "res://levels/moving"
const MOVER_MAX_SPEED_CELLS := 1.6     # cells/s; the robot reverses at 1.72 cells/s, so it can always back away
const MOVER_MIN_TURN_SECONDS := 1.0    # a random wall picks a new random direction after 1..3 s,
const MOVER_MAX_TURN_SECONDS := 3.0    # and whenever it would leave its zone or touch a wall
const MOVING_WALL_MESSAGE := "Ouch! A moving wall hit you. Back to the start."

# Observation version 2 (asked for by the client in hello): the 11 values of
# version 1 + 7 "ray rates": how fast each ray's distance changes,
# rate = (ray now - ray one step ago) x RAY_RATE_SCALE, clamped to -1..1
# (negative = something is getting closer).
const OBS_SIZE_V2 := 18
# Observation version 3: version 2 + the nearest moving wall within TRACK_RANGE_CELLS
# (like a camera that detects and tracks an obstacle): seen (0/1), where its nearest
# point is (ahead, right; / range), and its velocity (ahead, right; / MOVER_MAX_SPEED).
const OBS_SIZE_V3 := 23
const TRACK_RANGE_CELLS := 4.0
# Observation version 4 (2026-10-16): version 3 + 3 REAR rays (the robot backs up a lot and could
# not see behind it) + a short MEMORY: the robot's own past readings from MEMORY_DELAYS steps ago
# (1 s and 3 s): its 10 rays, its speed and the tracked moving wall (5 values) as seen then.
# A plain feed-forward network then knows how things were changing (e.g. a moving wall that was
# blocking the corridor 3 s ago and is leaving).
const REAR_RAY_ANGLES_DEG: Array[float] = [135.0, 180.0, -135.0]
const MEMORY_DELAYS: Array[int] = [20, 60]
const MEMORY_SIZE := 16                 # 10 rays + speed + 5 tracked-wall values, per delay
const OBS_SIZE_V4 := 23 + 3 + 2 * 16    # 58
const RAY_RATE_SCALE := 20.0
# Observation version 5 (2026-10-17): version 4 + a TWO-LAYER MEMORY (sim_core.gd, object_tracker.gd).
# Layer 1, short sensor history: the robot's own motion now (sideways speed, turn) and at 0.5 / 1 / 2 s
# ago (where it was relative to where it is now, its heading change, its forward / sideways / turn
# commands then) + its 10 rays 0.5 s ago. Layer 2, predictive working memory (6 s): the 2 most relevant
# tracked moving things: confidence, seen now?, where, how they move, where they will be in 1 s, and
# when / how close they will come. With version 5 the robot's own route planner (sensed guide) plans
# with layer 2's predictions too (sensed_map.gd, `tracker`).
const HISTORY_DELAYS: Array[int] = [10, 20, 40]   # steps: 0.5 s, 1 s, 2 s
const HISTORY_SCALE_PX := 4.0 * CELL_SIZE         # positions in the history: / 4 cells
const TRACKED_OBJECTS := 2
const TRACK_VALUES := 12
const OBS_SIZE_V5 := OBS_SIZE_V4 + 2 + 3 * 6 + 10 + TRACKED_OBJECTS * TRACK_VALUES   # 112

# Random mazes with moving walls: simple layouts, 4-cell-wide corridors.
# patrols / randoms: how many predictable / random moving walls; speed in cells/s.
const MOVING_DIFFICULTIES: Array[Dictionary] = [
	{"name": "Moving 1", "width": 4, "cols": 5, "rows": 3, "straight": 0.8, "route": [3, 6], "dead_ends": 0.0,
		"patrols": 2, "randoms": 0, "speed": 1.0},
	{"name": "Moving 2", "width": 4, "cols": 6, "rows": 4, "straight": 0.7, "route": [4, 8], "dead_ends": 0.0,
		"patrols": 2, "randoms": 1, "speed": 1.2},
	{"name": "Moving 3", "width": 4, "cols": 7, "rows": 4, "straight": 0.6, "route": [5, 10], "dead_ends": 0.2,
		"patrols": 3, "randoms": 2, "speed": 1.5},
]

# --- Difficulty score (levels/LEVELS.md) ----------------------------------
# score = route length (cells) + 3 x turns + 5 x dead-end branches
const SCORE_PER_TURN := 3
const SCORE_PER_DEAD_END := 5
# A dead-end branch is a region of floor at least this many extra cells away
# from the shortest route (going in and coming back out), i.e. about 6 cells deep.
const DEAD_END_MIN_DETOUR := 12
const DEAD_END_REGION_DETOUR := 9  # cells with a detour above this form the region

# --- Settings file ----------------------------------------------------------
const SETTINGS_PATH := "user://felix_settings.cfg"

# --- Human mode messages --------------------------------------------------
const WALL_MESSAGE := "Ouch! You hit a wall. Back to the start."
const WALL_MESSAGE_SECONDS := 1.5
const GOAL_RESET_SECONDS := 2.0
