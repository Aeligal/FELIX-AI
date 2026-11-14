"""Which detection threshold gives the best held-out F1?   python -m camnet.sweep_thr DATA_DIR MODEL.pt [--val 400] [--threads 2]"""
import argparse, numpy as np, torch
from .model import CamNet
from .data import Frames
from .evaluate import evaluate

ap = argparse.ArgumentParser()
ap.add_argument("data"); ap.add_argument("model")
ap.add_argument("--val", type=int, default=400); ap.add_argument("--threads", type=int, default=2)
a = ap.parse_args()
torch.set_num_threads(a.threads)
ck = torch.load(a.model, map_location="cpu", weights_only=False)
net = CamNet(ck.get("width", 1.0)); net.load_state_dict(ck["net"]); net.eval()
n = len(Frames(a.data))
val = np.random.RandomState(0).permutation(n)[:a.val]      # the same held-out frames train.py scores
ds = Frames(a.data, val)
for thr in (0.1, 0.15, 0.2, 0.25, 0.3, 0.4, 0.5):
    r = evaluate(net, ds, thr=thr)
    print(f"thr {thr:.2f}  F1 {r['f1']:.3f}  ball P {r['ball']['p']:.2f} R {r['ball']['r']:.2f}  robot P {r['robot']['p']:.2f} R {r['robot']['r']:.2f}  team {r['team_acc']:.2f}", flush=True)

# where does it miss?  recall by range for the default threshold, and a few annotated frames (green = truth, red = detections)
r = evaluate(net, ds, thr=0.3)
print("recall by range:", {k: round(v, 2) for k, v in r["recall_by_range"].items()})
print("calibration recall (ball):", [round(v, 2) for v in r["calib"]["recall"]["ball"]], " (robot):", [round(v, 2) for v in r["calib"]["recall"]["robot"]])
import cv2, os
from .model import preprocess, decode
os.makedirs("diag", exist_ok=True)
with torch.no_grad():
    for k in range(12):
        img = ds[k][0]
        det = decode(net(preprocess(img[None])), 0.3)[0]
        im = np.ascontiguousarray(img.numpy()[:, :, ::-1])
        for o in ds.lab[ds.idx[k]]["objects"]:
            b = [int(v) for v in o["box"]]; cv2.rectangle(im, (b[0], b[1]), (b[2], b[3]), (0, 255, 0), 1)
        for d in det:
            cv2.rectangle(im, (int(d["cx"] - d["w"] / 2), int(d["cy"] - d["h"] / 2)), (int(d["cx"] + d["w"] / 2), int(d["cy"] + d["h"] / 2)), (0, 0, 255), 1)
        cv2.imwrite(f"diag/v{k:02d}.png", cv2.resize(im, None, fx=2, fy=2, interpolation=cv2.INTER_NEAREST))
