"""Measure the trained camera model on held-out frames and write the emulator's calibration (so FELIX trains on sensing as
good, and as bad, as the real camera model):  python calibrate_emulator.py PACK_DIR MODEL.pt OUT.json"""
import sys, json, numpy as np, torch
from camnet.model import CamNet
from camnet.data import Frames
from camnet.evaluate import evaluate
pack, mp, out = sys.argv[1:4]
ck = torch.load(mp, map_location="cpu", weights_only=False)
net = CamNet(ck.get("width", 1.0)); net.load_state_dict(ck["net"])
n = len(Frames(pack))
rs = np.random.RandomState(0); perm = rs.permutation(n)
ds = Frames(pack, perm[:600])                 # the same held-out frames train.py never trains on
rep = evaluate(net, ds)
cal = rep["calib"]
# the emulator's recall list covers 6 bins of 1.5 m; the sigma of the position noise is the median error (a bit more for spread)
cal["centre_px"] = max(cal["centre_px"] * 1.3, 0.5)
json.dump(cal, open(out, "w"), indent=1)
print(json.dumps({k: rep[k] for k in ("f1", "ball", "robot", "team_acc", "centre_px", "heading_deg", "range_pct", "recall_by_range")}, indent=1))
print("wrote", out)
