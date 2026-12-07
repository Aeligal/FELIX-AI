"""Camera model v2: common items as SHAPE + COLOUR + SIZE (vision/COMMON_ITEMS_PLAN.md). v1 (model.py, train.py) unchanged.
Labels come from frc_sim/scripts/vision/labels_v2.gd. Output grid 80x60 (stride 4). Per cell:
  heatmap  7 classes: sphere, cone, box, ring, pipe, robot_blue, robot_red
  wh(2) off(2)       box size (log px), sub-cell centre offset
  head(2)            cos, sin of a robot's heading relative to the camera (robots only)
  rng(1)             log range in metres
  col(4)             cos(2 pi hue), sin(2 pi hue), saturation, value of an item (items only; hue is circular)
  size(1)            log real size in metres (items: labels_v2.gd's meaning per shape; robots: bumper width)
"""
import numpy as np, torch, torch.nn as nn, torch.nn.functional as F
from .model import W, H, STRIDE, cbr, preprocess
from .data import gaussian

CLASSES = ["sphere", "cone", "box", "ring", "pipe", "robot_blue", "robot_red"]
NC = len(CLASSES)
ROBOT = 5            # classes >= ROBOT are robots
NREG = 12


def is_robot(o):
    return o["cls"] >= ROBOT


class CamNetV2(nn.Module):
    """CamNet (model.py) with 7 classes and the colour / size heads; w=1.5 is about 0.5 M parameters."""
    def __init__(self, w=1.5):
        super().__init__()
        c1, c2, c3, c4 = [int(c * w) for c in (16, 32, 64, 96)]
        self.s1 = cbr(3, c1, 2)
        self.s2 = cbr(c1, c2, 2)
        self.s3 = nn.Sequential(cbr(c2, c3, 2), cbr(c3, c3))
        self.s4 = nn.Sequential(cbr(c3, c4, 2), cbr(c4, c4))
        self.l4, self.l3 = nn.Conv2d(c4, c3, 1), nn.Conv2d(c3, c2, 1)
        self.trunk = cbr(c2, 48)
        self.hm = nn.Conv2d(48, NC, 1)
        self.reg = nn.Conv2d(48, NREG, 1)
        nn.init.constant_(self.hm.bias, -2.19)

    def forward(self, x):
        f2 = self.s2(self.s1(x))
        f3 = self.s3(f2)
        f4 = self.s4(f3)
        p3 = f3 + F.interpolate(self.l4(f4), size=f3.shape[-2:], mode="nearest")
        p2 = f2 + F.interpolate(self.l3(p3), size=f2.shape[-2:], mode="nearest")
        t = self.trunk(p2)
        return self.hm(t), self.reg(t)


def targets(objs, flip=False, ox=0, oy=0, cw=W, ch=H):
    """Targets for the crop [ox, ox+cw) x [oy, oy+ch) of the (possibly mirrored) frame:
    hm [NC], reg [NREG], mask (any object), rmask (robots: heading), imask (items: colour)."""
    gw, gh = cw // STRIDE, ch // STRIDE
    hm = np.zeros((NC, gh, gw), np.float32)
    reg = np.zeros((NREG, gh, gw), np.float32)
    mask = np.zeros((gh, gw), np.float32)
    rmask = np.zeros((gh, gw), np.float32)
    imask = np.zeros((gh, gw), np.float32)
    for o in sorted(objs, key=lambda o: -o["range"]):   # near objects last: they win a shared cell
        x0, y0, x1, y1 = o["box"]
        if flip:
            x0, x1 = W - x1, W - x0
        cx, cy = ((x0 + x1) / 2 - ox) / STRIDE, ((y0 + y1) / 2 - oy) / STRIDE
        ix, iy = int(cx), int(cy)
        if not (0 <= cx < gw and 0 <= cy < gh):
            continue
        bw, bh = max(x1 - x0, 1.0), max(y1 - y0, 1.0)
        gaussian(hm[o["cls"]], ix, iy, max(0.5, min(bw, bh) / STRIDE / 2.5))
        hm[o["cls"], iy, ix] = 1.0
        rh = -o["rel_heading"] if flip else o["rel_heading"]
        h, s, v = o.get("color", [0.0, 0.0, 0.0])
        reg[:, iy, ix] = [np.log(bw), np.log(bh), cx - ix, cy - iy, np.cos(rh), np.sin(rh), np.log(max(o["range"], 0.1)),
                          np.cos(2 * np.pi * h), np.sin(2 * np.pi * h), s, v, np.log(max(o.get("size", 0.1), 0.01))]
        mask[iy, ix] = 1
        rmask[iy, ix] = 1 if is_robot(o) else 0
        imask[iy, ix] = 0 if is_robot(o) else 1
    return hm, reg, mask, rmask, imask


def gpu_photometric(img):
    """Frames' brightness / contrast / colour balance / sensor noise, per image, on the device (uint8 NHWC in and out):
    the same random ranges as data.py, for when the CPU cannot keep up with the GPU (Colab has 2 cores)."""
    n, dev = img.shape[0], img.device
    x = img.float()
    x = x * torch.empty(n, 1, 1, 1, device=dev).uniform_(0.75, 1.25) + torch.empty(n, 1, 1, 1, device=dev).uniform_(-20, 20)
    x = x * torch.empty(n, 1, 1, 3, device=dev).uniform_(0.9, 1.1)
    x = x + torch.randn_like(x) * torch.empty(n, 1, 1, 1, device=dev).uniform_(0, 6)
    return x.clamp_(0, 255).to(torch.uint8)


def focal(pred, gt):
    p = pred.sigmoid().clamp(1e-4, 1 - 1e-4)
    pos = gt.eq(1).float()
    pl = torch.log(p) * (1 - p) ** 2 * pos
    nl = torch.log(1 - p) * p ** 2 * (1 - gt) ** 4 * (1 - pos)
    return -(pl.sum() + nl.sum()) / pos.sum().clamp(min=1)


def loss_fn(out, hm, reg, mask, rmask, imask):
    ph, pr = out
    l_hm = focal(ph, hm)
    def l1(a, b, m):
        return (F.l1_loss(pr[:, a:b], reg[:, a:b], reduction="none") * m.unsqueeze(1)).sum() / m.sum().clamp(min=1)
    l_wh, l_off, l_rng = l1(0, 2, mask), l1(2, 4, mask), l1(6, 7, mask)
    l_col, l_size = l1(7, 11, imask), l1(11, 12, mask)
    hn = F.normalize(pr[:, 4:6], dim=1)
    l_head = ((1 - (hn * reg[:, 4:6]).sum(1)) * rmask).sum() / rmask.sum().clamp(min=1)
    total = l_hm + 0.1 * l_wh + l_off + 0.5 * l_rng + 0.5 * l_head + 0.5 * l_col + 0.5 * l_size
    return total, [x.item() for x in (l_hm, l_wh, l_off, l_rng, l_head, l_col, l_size)]


@torch.no_grad()
def decode(out, thr=0.3, k=60):
    """Network output -> per frame a list of detections: class name, score, box, heading (robots), range,
    colour [hue, sat, value] (items) and real size in metres."""
    hm, reg = out
    hm = hm.sigmoid()
    keep = (F.max_pool2d(hm, 3, 1, 1) == hm).float() * hm
    B, C, h, w = keep.shape
    res = []
    for b in range(B):
        sc, idx = keep[b].reshape(-1).topk(k)
        dets = []
        for s, i in zip(sc.tolist(), idx.tolist()):
            if s < thr:
                break
            c, rem = divmod(i, h * w)
            y, x = divmod(rem, w)
            r = reg[b, :, y, x].tolist()
            hue = (np.arctan2(r[8], r[7]) / (2 * np.pi)) % 1.0
            dets.append({"cls": c, "name": CLASSES[c], "score": s, "cx": (x + r[2]) * STRIDE, "cy": (y + r[3]) * STRIDE,
                         "w": float(np.exp(r[0])), "h": float(np.exp(r[1])),
                         "rel_heading": float(np.arctan2(r[5], r[4])) if c >= ROBOT else 0.0,
                         "range": float(np.exp(r[6])), "color": [float(hue), r[9], r[10]], "size": float(np.exp(r[11]))})
        res.append(dets)
    return res


def match(dets, objs):
    """Greedy match of the same class: right if the centre is within max(3 px, 40% of the box)."""
    used, pairs = set(), []
    for d in sorted(dets, key=lambda d: -d["score"]):
        best, bd = None, 1e9
        for j, o in enumerate(objs):
            if j in used or o["cls"] != d["cls"]:
                continue
            ox, oy = (o["box"][0] + o["box"][2]) / 2, (o["box"][1] + o["box"][3]) / 2
            dist = np.hypot(d["cx"] - ox, d["cy"] - oy)
            if dist < max(3.0, 0.4 * max(o["box"][2] - o["box"][0], o["box"][3] - o["box"][1])) and dist < bd:
                best, bd = j, dist
        if best is not None:
            used.add(best)
            pairs.append((d, objs[best], bd))
    return pairs, used


@torch.no_grad()
def evaluate(net, ds, thr=0.3, bs=64, limit=None):
    """Held-out report: precision / recall / F1 per class (mean F1 over classes present), hue error (deg), size and
    range error (%), recall by range."""
    net.eval()
    tp, fp, fn = np.zeros(NC), np.zeros(NC), np.zeros(NC)
    hue_err, size_err, rng_err = [], [], []
    bins = [0, 1.5, 3, 4.5, 6, 9]
    hit, tot = np.zeros(len(bins) - 1), np.zeros(len(bins) - 1)
    n = len(ds) if limit is None else min(limit, len(ds))
    for s in range(0, n, bs):
        batch = [ds[k] for k in range(s, min(n, s + bs))]
        dev = next(net.parameters()).device
        dets = decode(tuple(o.float().cpu() for o in net(preprocess(torch.stack([b[0] for b in batch]).to(dev)))), thr)
        for k, dl in enumerate(dets):
            objs = ds.lab[ds.idx[s + k]]["objects"]
            pairs, used = match(dl, objs)
            for d in dl:
                fp[d["cls"]] += 1
            for d, o, _ in pairs:
                tp[o["cls"]] += 1
                fp[o["cls"]] -= 1
                rng_err.append(abs(d["range"] - o["range"]) / o["range"] * 100)
                size_err.append(abs(d["size"] - o["size"]) / max(o["size"], 0.01) * 100)
                if not is_robot(o) and o["color"][1] > 0.2:
                    hue_err.append(abs((d["color"][0] - o["color"][0] + 0.5) % 1.0 - 0.5) * 360)
            for j, o in enumerate(objs):
                fn[o["cls"]] += j not in used
                b = np.searchsorted(bins, o["range"], side="right") - 1
                if 0 <= b < len(hit):
                    tot[b] += 1
                    hit[b] += j in used
    per = {}
    for c in range(NC):
        p, r = tp[c] / max(tp[c] + fp[c], 1), tp[c] / max(tp[c] + fn[c], 1)
        per[CLASSES[c]] = {"p": float(p), "r": float(r), "f1": float(2 * p * r / max(p + r, 1e-9)), "n": int(tp[c] + fn[c])}
    present = [v["f1"] for v in per.values() if v["n"] > 0]
    med = lambda v: float(np.median(v)) if v else 999.0
    return {"f1": float(np.mean(present)) if present else 0.0, "classes": per, "hue_deg": med(hue_err), "size_pct": med(size_err),
            "range_pct": med(rng_err), "recall_by_range": {f"{bins[i]}-{bins[i+1]}m": float(hit[i] / max(tot[i], 1)) for i in range(len(hit))}}


def selftest():
    """Targets -> decode round trip on synthetic labels (no training): every object comes back with its class, box
    centre, colour and size."""
    objs = [{"cls": 0, "box": [100, 100, 120, 120], "range": 2.0, "rel_heading": 0.0, "color": [0.14, 0.95, 1.0], "size": 0.15},
            {"cls": 3, "box": [200, 150, 260, 170], "range": 3.0, "rel_heading": 0.0, "color": [0.07, 0.9, 0.9], "size": 0.36},
            {"cls": 6, "box": [10, 60, 90, 140], "range": 4.0, "rel_heading": 1.0, "color": [0, 0, 0], "size": 0.86}]
    hm, reg, mask, rmask, imask = targets(objs)
    logit = torch.from_numpy(np.where(hm == 1.0, 10.0, -10.0)).unsqueeze(0).float()
    dets = decode((logit, torch.from_numpy(reg).unsqueeze(0)), thr=0.5)[0]
    assert len(dets) == 3, dets
    for o in objs:
        d = next(d for d in dets if d["cls"] == o["cls"])
        cx, cy = (o["box"][0] + o["box"][2]) / 2, (o["box"][1] + o["box"][3]) / 2
        assert abs(d["cx"] - cx) < 1e-3 and abs(d["cy"] - cy) < 1e-3, (d, o)
        assert abs(d["size"] - o["size"]) < 1e-3 and abs(d["range"] - o["range"]) < 1e-3, (d, o)
        if not is_robot(o):
            assert abs(d["color"][0] - o["color"][0]) < 1e-3 and abs(d["color"][1] - o["color"][1]) < 1e-3, (d, o)
        else:
            assert abs(d["rel_heading"] - o["rel_heading"]) < 1e-3, (d, o)
    net = CamNetV2()
    out = net(torch.zeros(2, 3, H, W))
    assert out[0].shape == (2, NC, H // STRIDE, W // STRIDE) and out[1].shape == (2, NREG, H // STRIDE, W // STRIDE)
    loss, parts = loss_fn(out, *(torch.from_numpy(a).unsqueeze(0).repeat(2, *([1] * a.ndim)) for a in targets(objs)))
    assert torch.isfinite(loss), parts
    print(f"v2 selftest ok: {sum(p.numel() for p in net.parameters())} parameters, loss parts {[round(p, 3) for p in parts]}")


if __name__ == "__main__":
    selftest()
