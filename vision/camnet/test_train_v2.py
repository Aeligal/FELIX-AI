"""python -m camnet.test_train_v2 (from vision/): the schedule restart of train_v2.py."""
from .train_v2 import restart

st = {"best": 0.667, "epoch": 825, "spent": 39600.0, "pack": [["frames.npy", 10]]}
assert restart(st, [["frames.npy", 10]], 39600.0) == (0.667, 0, 0.0, True), "same frames: new schedule, best kept"
assert restart(st, [["frames.npy", 99]], 39600.0) == (-1.0, 0, 0.0, True), "new frames: best starts over"
assert restart({**st, "spent": 100.0}, [["frames.npy", 10]], 39600.0) == (0.667, 825, 100.0, False), "budget left: plain resume"
assert restart({k: v for k, v in st.items() if k != "pack"}, [["frames.npy", 10]], 39600.0)[0] == -1.0, "old state without pack"
print("train_v2 restart: 4 checks ok")
