# Videos

Screen recordings of F.E.L.I.X. learning, in order. File names: number, recording date, original name.

| # | File | Recorded | Original name | Size |
|---|---|---|---|---|
| 1 | `01_2026-10-13_training-001a.mov` | Oct 13, 2026 | Training001a | 30.5 MB |
| 2 | `02_2026-10-13_training-001b_first-success.mov` | Oct 13, 2026 | Training001b - 1st Success | 7.5 MB |
| 3 | `03_2026-10-14_training-002a.mov` | Oct 14, 2026 | Training002a | 3.7 MB |
| 4 | `04_2026-10-14_training-002b.mov` | Oct 14, 2026 | Training002b | 1.5 MB |
| 5 | `05_2026-10-14_training-002c.mov` | Oct 14, 2026 | Training002c | 3.1 MB |
| 6 | `06_2026-10-15_training-003_no-gps.mov` | Oct 15, 2026 | training003 (NoGPS) | 5.0 MB |
| 7 | `07_2026-10-15_no-gps_fast.mov` | Oct 15, 2026 | NoGps - fast | 5.2 MB |
| 8 | `08_2026-10-19_frc-strategist_round43.mp4` | Oct 19, 2026 | Phase 2, first FRC milestone | 7.0 MB |
| 9 | `09_2026-10-20_frc-round620.mp4` | Oct 20, 2026 | Phase 2, after the first full night | 7.0 MB |

Recordings 1-7 are from phase 1 (maze navigation). Recordings 6 and 7 are labelled "no GPS": F.E.L.I.X. driving with its
own map instead of the route guide. Each video caption says what changed.

## Phase 2 (FRC 2026 REBUILT, self-play)

Rendered from the simulator with `tools/mac/record_match_video.sh MODEL OUT.mp4 [SEED]` (a full 2:40 match, all 6
robots driven by the same F.E.L.I.X. champion, 30 fps).

- **8 - round 43 (Oct 19, 2026):** first milestone under the harder rules (fixed short-range shooter, stop to
  shoot, slower intake, no climbing) and the new driving that adapts to other robots. At this point the champion
  beat the scripted drivers in 96% of 28 progress-check matches (334 - 224 at round 30, 328 - 229 at round 40).
  The match shown (seed 7000003) ends 295 - 341.
- **9 - round 620 (Oct 20, 2026):** after the first night under the harder rules. Against the scripted drivers:
  459.5 - 233.4 over 28 fixed matches (100% wins; round 43 was 334 - 224). Robots cycle collect -> score with almost
  no teammate contact. The match shown (seed 7000003, all 6 robots this champion) ends 349 - 465.
- **12 - FELIX vs MECO-style (Dec 13, 2026):** BLUE is the camera-trained champion (Nov 5); RED is the MECO-style
  scripted strategy (built by DRIFT from public ideas, not MECO's model) on the same coded skills. FELIX won all 30
  fixed matches (seeds 7000001-7000030, average 375 - 309, margins +18 to +112). The match shown (seed 7000022) ends
  435 - 328. 60 fps, `OPPONENT=meco FPS=60` in the recording script.
- **13 - the camera model dashboard (Dec 13, 2026):** `main3d.tscn -- --demo --single --vision emu`: what each of
  the six cameras sees, the detections, AprilTags, the tracks and the live accuracy, with the 3D match in the corner
  (all six robots FELIX). First 66 s of the match, 1920x1080, 60 fps.
