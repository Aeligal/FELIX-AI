"""python -m camnet.test_split_lens (from vision/): held-out frames split by scene, and the lens-distortion augmentation."""
import numpy as np
from .data import scene_key, split_by_scene, distort, W, H
from .train_v2 import SPLIT, resumed_best

# --- split by scene: no scene has frames on both sides
lab = [{"file": f"s311_{i:06d}_0.png", "src": 0, "scene": i // 20} for i in range(500)]       # 25 scenes of 20 frames
lab += [{"file": f"s311_{i:06d}_0.png", "src": 1, "scene": i // 20} for i in range(500)]      # same numbers, another folder
assert scene_key(lab[0], 0) != scene_key(lab[500], 500), "scene 0 of two capture folders = two scenes"
tr, va = split_by_scene(lab, 120)
assert len(tr) + len(va) == 1000 and not set(tr) & set(va)
assert 120 <= len(va) < 160, "about the asked number held out"
assert not {scene_key(lab[i], i) for i in tr} & {scene_key(lab[i], i) for i in va}, "a scene on both sides of the split"
assert list(va) == list(split_by_scene(lab, 120)[1]), "the split is the same on every run (resume compares like with like)"
old = [{"objects": []} for _ in range(1000)]                                                  # a pack made before scenes were kept
tr, va = split_by_scene(old, 120)
assert len(va) >= 120 and not {i // 200 for i in tr} & {i // 200 for i in va}, "old pack: blocks of consecutive frames"

# --- a new split means the old best score does not compare
assert resumed_best({"best": 0.667}) == -1.0, "state from the random-frame split: best starts over"
assert resumed_best({"best": 0.667, "split": SPLIT}) == 0.667

# --- lens distortion: the box follows the object
img = np.zeros((H, W, 3), np.uint8)
x0, y0, x1, y1 = 250, 170, 290, 210                                                           # a white square near a corner
img[y0:y1, x0:x1] = 255
o = {"cls": 0, "box": [x0, y0, x1, y1], "range": 3.0}
for a in (0.25, -0.05):                                                                       # barrel, pincushion
    d, objs = distort(img, [o], a, 0.0, 0.0, 0.0)
    assert d.shape == img.shape and len(objs) == 1
    ys, xs = np.nonzero(d[:, :, 0] > 127)
    seen = [xs.min(), ys.min(), xs.max() + 1, ys.max() + 1]
    err = max(abs(p - q) for p, q in zip(seen, objs[0]["box"]))
    assert err <= 2.0, f"k={a}: box {objs[0]['box']} vs pixels {seen}"
    assert objs[0]["box"] != o["box"], "a corner object moves under distortion"
    assert o["box"] == [x0, y0, x1, y1], "the label passed in is not changed"
d, objs = distort(img, [o], 0.0, 0.0, 0.0, 0.0)
assert np.array_equal(d, img) and objs[0]["box"] == o["box"], "no distortion: same frame"
d, objs = distort(img, [{"cls": 0, "box": [300, 220, 319, 239], "range": 2.0}], 0.3, 0.0, 0.0, 0.0)
assert objs == [] or (objs[0]["box"][2] <= W and objs[0]["box"][3] <= H), "boxes stay inside the frame"
print("split by scene + lens distortion: checks ok")
