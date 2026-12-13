# F.E.L.I.X. vision: the camera model

A separate brain from FELIX's strategist. Each robot has one Limelight-style camera (320x240, 91 deg, front, 42 cm up, 12 deg down).
The camera model turns frames into numbers (what, which team, where, which way it faces, how far); a world model keeps tracks of
robots (also the ones it cannot see right now, with predicted paths); FELIX's network reads those numbers and picks its behaviour.

```
3D game (frc_sim, Godot)            camera brain (Python, vision/camnet)        world model + FELIX (Godot)
 6 SubViewport cameras  --frames-->  neural detector (ball, blue/red robot,  --> tracks, velocity, heading, predicted path,
 real render of the field            heading, range) + AprilTag 36h11 +          uncertainty -> FELIX's 142 inputs
                                     tag pose (botpose, PnP)
```

| Piece | Where |
|---|---|
| 3D field, robots, 504 balls, 24 AprilTags (approximate layout), cameras | `frc_sim/scripts/vision/field_3d.gd`, `camera_spec.gd`, `tag_layout.gd` |
| Ground-truth labels (same maths as the renderer, analytic occlusion) | `frc_sim/scripts/vision/labels.gd` |
| Detector (CenterNet-style, ~0.2 M params), training, held-out scoring | `vision/camnet/{model,data,train,evaluate}.py` |
| Camera brain server (detector + AprilTags + botpose + timings) | `vision/camnet/brain.py` |
| Emulator (no rendering; misses/noise measured from the trained detector) | `frc_sim/scripts/vision/emulator.gd`, `vision/calibrate_emulator.py` |
| World model: tracks, prediction of unseen robots | `frc_sim/scripts/vision/world_model.gd`, `predictor.gd` |
| Learned path predictor (off unless `FELIX_PREDICTOR=1`: the trained one ignored time and speed, doubled the ghost tracks and took 3/4 of the simulation time; `frc_sim/tests/tracking_test.gd` measures it) | `vision/predictor/train_predictor.py` |
| Two-window demo | `frc_sim/scripts/vision/demo3d.gd` |

Why an emulator: FELIX trains by evolution on thousands of headless matches; headless Godot cannot render. The emulator gives the same
output format as the real camera model, with its measured recall by range, position/range/heading noise and team mistakes. The demo
runs the real thing (rendered frames -> Python -> numbers -> FELIX).

Commands: see `GETTING_STARTED.md`.
