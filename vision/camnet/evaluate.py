"""Held-out scoring of the detector against the ground-truth labels: precision / recall / F1 per kind, error sizes,
recall by range, and how often the team is right."""
import numpy as np, torch
from .model import preprocess, decode

RANGE_BINS = [0, 1.5, 3, 4.5, 6, 9]
CAL_BINS = [0, 1.5, 3, 4.5, 6, 7.5, 9]


def match(dets, objs):
    """Greedy match (same kind of object: ball vs robot): a detection is right if its centre is within max(3 px, 40% of the box)."""
    used, pairs = set(), []
    for d in sorted(dets, key=lambda d: -d["score"]):
        best, bd = None, 1e9
        for j, o in enumerate(objs):
            if j in used or (o["cls"] > 0) != (d["cls"] > 0):
                continue
            ox, oy = (o["box"][0] + o["box"][2]) / 2, (o["box"][1] + o["box"][3]) / 2
            dist = np.hypot(d["cx"] - ox, d["cy"] - oy)
            lim = max(3.0, 0.4 * max(o["box"][2] - o["box"][0], o["box"][3] - o["box"][1]))
            if dist < lim and dist < bd:
                best, bd = j, dist
        if best is not None:
            used.add(best)
            pairs.append((d, objs[best], bd))
    return pairs, used


@torch.no_grad()
def evaluate(net, ds, thr=0.3, bs=64, limit=None):
    net.eval()
    tp = {"ball": 0, "robot": 0}; fp = {"ball": 0, "robot": 0}; fn = {"ball": 0, "robot": 0}
    team_ok = team_n = 0
    cerr, herr, rerr = [], [], []
    hit = np.zeros(len(RANGE_BINS) - 1); tot = np.zeros(len(RANGE_BINS) - 1)
    khit = {k: np.zeros(len(CAL_BINS) - 1) for k in ('ball', 'robot')}; ktot = {k: np.zeros(len(CAL_BINS) - 1) for k in ('ball', 'robot')}
    frames = 0; team_wrong = 0
    n = len(ds) if limit is None else min(limit, len(ds))
    for s in range(0, n, bs):
        items = [ds[k] for k in range(s, min(n, s + bs))]
        img = torch.stack([it[0] for it in items])
        dets = decode(net(preprocess(img)), thr)
        for k, dl in enumerate(dets):
            frames += 1
            objs = ds.lab[ds.idx[s + k]]["objects"]
            pairs, used = match(dl, objs)
            for kind in ("ball", "robot"):
                tp[kind] += sum(1 for d, o, _ in pairs if (o["cls"] > 0) == (kind == "robot"))
                fp[kind] += sum(1 for d in dl if (d["cls"] > 0) == (kind == "robot")) - sum(1 for d, o, _ in pairs if (o["cls"] > 0) == (kind == "robot"))
            for j, o in enumerate(objs):
                kind = "robot" if o["cls"] else "ball"
                if j not in used:
                    fn[kind] += 1
                cb = np.searchsorted(CAL_BINS, o["range"], side="right") - 1
                if 0 <= cb < len(CAL_BINS) - 1:
                    ktot[kind][cb] += 1; khit[kind][cb] += j in used
                b = np.searchsorted(RANGE_BINS, o["range"], side="right") - 1
                if 0 <= b < len(hit):
                    tot[b] += 1; hit[b] += j in used
            for d, o, dist in pairs:
                cerr.append(dist)
                rerr.append(abs(d["range"] - o["range"]) / o["range"] * 100)
                if o["cls"]:
                    team_n += 1; team_ok += d["cls"] == o["cls"]
                    dh = abs((d["rel_heading"] - o["rel_heading"] + np.pi) % (2 * np.pi) - np.pi)
                    herr.append(np.degrees(dh))
    def prf(k):
        p = tp[k] / max(tp[k] + fp[k], 1); r = tp[k] / max(tp[k] + fn[k], 1)
        return {"p": p, "r": r, "f1": 2 * p * r / max(p + r, 1e-9)}
    ball, robot = prf("ball"), prf("robot")
    fpr = (fp['ball'] + fp['robot']) / max(frames, 1)
    return {"ball": ball, "robot": robot, "f1": 0.5 * (ball["f1"] + robot["f1"]), "team_acc": team_ok / max(team_n, 1),
            "centre_px": float(np.mean(cerr)) if cerr else 99.0, "heading_deg": float(np.median(herr)) if herr else 180.0,
            "calib": {"recall": {k: [float(khit[k][i] / max(ktot[k][i], 1)) for i in range(len(CAL_BINS) - 1)] for k in khit}, "centre_px": float(np.median(cerr)) if cerr else 3.0,
                      "range_pct": (float(np.median(rerr)) / 100.0 if rerr else 0.2), "heading_deg": float(np.median(herr)) * 1.48 if herr else 30.0,
                      "team_err": 1.0 - team_ok / max(team_n, 1), "false_pos": float(min(fpr, 1.0))},
            "range_pct": float(np.median(rerr)) if rerr else 100.0,
            "recall_by_range": {f"{RANGE_BINS[i]}-{RANGE_BINS[i+1]}m": float(hit[i] / max(tot[i], 1)) for i in range(len(hit))}}
