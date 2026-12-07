# Camera model v2: common items (plan, 2026-12-07)

Goal: one camera model that finds the objects any FRC game is likely to use, so a new game needs a config line, not
a new model. Part of the general F.E.L.I.X. (see progress.md, "general then specialize").

## Today (v1)
3 classes (ball, blue robot, red robot), ~0.2 M parameters, 320x240, trained only on renders of the 2026 field.
Held-out F1 0.27 (ball 0.19); far balls (> 3 m) missed. Classes are fixed in `vision/camnet/model.py`,
`frc_sim/scripts/vision/labels.gd`.

## Design: shape + colour, not one class per game piece
| Output | Values | Why |
|---|---|---|
| class | sphere, cone, cube/box, ring (torus), cylinder/pipe, robot, (person: later, needs real photos) | covers every FRC game piece since 2016 (power cell, cargo, cone, cube, note, coral, algae, fuel...) |
| colour | dominant hue + saturation + brightness (regressed) | "yellow sphere" vs "teal sphere" without a new class |
| size | real size in metres (regressed) | a 15 cm ball and a 40 cm ball are different game pieces |
| team | blue / red bumper (robots) | as in v1 |
| heading, range | as in v1 | FELIX's world model needs them |
A game file then says "game piece = sphere, yellow, 0.15 m". v1 keeps working untouched (v2 = new files and class list).

## Data
1. Synthetic (main source): the 3D field + a procedural spawner of the 5 shapes in random sizes, colours, materials,
   counts, plus clutter (other shapes in wrong colours), random lighting, exposure, blur and webcam noise (the LifeCam
   augmentation from Dec 1). Labels are exact (analytic, as labels.gd does now).
2. Public FRC datasets (Roboflow Universe: 2023 cones/cubes, 2024 notes, 2025 coral/algae, robots): real images from
   robot cameras. Needs a free Roboflow account / API key (owner). Licence checked per dataset; never published.
3. Our own real frames: iPhone (cropped and scaled to the LifeCam view) and the LifeCam. A few hundred labelled frames
   per object = the honest held-out test and the final fine-tune.

## Model
Same CenterNet design, wider (about 0.5-1 M parameters), new heads (class, colour, size). Must still run on the Pi 4:
speed measured before it is accepted.

## Steps and time (estimates)
| # | Step | Time |
|---|---|---|
| 1 | v2 class list + labels (labels.gd) + model heads (model.py, data.py) | 1 day |
| 2 | Procedural object spawner + randomisation in the 3D field | 1-2 days |
| 3 | Render ~50k labelled frames | a few hours (machine time) |
| 4 | Train v2 (Mac GPU, MPS; the laptop CPU is busy with driver PPO) | overnight |
| 5 | Import public FRC datasets, convert labels, mixed training | 1 day (+ owner: Roboflow key) |
| 6 | Real held-out set (iPhone / LifeCam) + fine-tune | 1 day after capture |
| 7 | Pi 4 speed test; emulator calibration for v2 | half a day |
First v2 model: about 1-1.5 weeks.

**Status 2026-12-07: step 1 done.** `frc_sim/scripts/vision/labels_v2.gd` (items + v1 balls/robots in v2 classes;
check: `tests/labels_v2_test.gd`, 0 failed), `vision/camnet/v2.py` (CamNetV2 w=1.5, 0.49 M parameters, targets, loss,
decode, per-class evaluation; `python -m camnet.v2` round-trip selftest ok), `vision/camnet/train_v2.py` (Mac GPU / MPS;
smoke run on 400 converted v1 frames: loss 8.8 -> 3.3 in 4 min, no detections yet - far too little data, as expected).
Correction: that smoke run used `data/cap26`, which is blank frames (see gen_data.sh), so its "no detections" says nothing.

**Status 2026-12-07 evening: step 2 done, steps 3-4 running on the Mac.** `field_3d.gd set_items` draws the 5 shapes
(random colour, roughness, some metal); `main3d.gd --capture N --v2` scatters 6-20 items per scene (75% inside a
camera's view, 20% grey/white/black), randomises lighting, labels with labels_v2 (about 1.4 items per frame, plus the
game's balls and robots). Mac rendering fixed: since Godot 4.7 the read-back needs `await frame_post_draw` (frames were
floor only), and a covered window renders at ~1 frame per few s, so captures use a small always-on-top window
(~48 frames/s). `vision/train_v2_mac.sh`: 5 x 10k frames -> pack -> train_v2 600 min on MPS (log: vision/logs/train_v2.out).

## Measures (nothing counts until measured)
Per class: precision / recall / F1 on synthetic held-out frames AND on real frames, recall by distance bin, colour and
size error. Gate: real-frame F1 per class >= v1's ball F1 (0.19) to start, then raised.
