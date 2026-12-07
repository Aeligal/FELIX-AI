"""Frames + labels -> training targets. A dataset folder = PNGs + labels.jsonl (written by main3d.gd --capture)."""
import json, os, glob, numpy as np, cv2, torch
from .model import W, H, STRIDE

OW, OH = W // STRIDE, H // STRIDE


def pack(dirs, out):
    """PNG folders -> one uint8 memmap [N,H,W,3] RGB + a labels list (pickle-free json)."""
    rows = []
    for d in dirs:
        for l in open(os.path.join(d, "labels.jsonl")):
            r = json.loads(l)
            r["path"] = os.path.join(d, r["file"])
            rows.append(r)
    os.makedirs(out, exist_ok=True)
    mm = np.lib.format.open_memmap(os.path.join(out, "frames.npy"), "w+", np.uint8, (len(rows), H, W, 3))
    keep = []
    for i, r in enumerate(rows):
        im = cv2.imread(r["path"])
        mm[i] = im[:, :, ::-1]
        keep.append({"objects": r["objects"], "tags": r["tags"], "robot": r["robot"], "cam": r["cam"]})
    mm.flush()
    json.dump(keep, open(os.path.join(out, "labels.json"), "w"))
    print("packed", len(rows), "frames ->", out)


def gaussian(hm, cx, cy, r):
    OH, OW = hm.shape
    r = max(0, int(r))
    d = 2 * r + 1
    sigma = d / 6.0
    ys, xs = np.ogrid[-r:r + 1, -r:r + 1]
    g = np.exp(-(xs * xs + ys * ys) / (2 * sigma * sigma))
    x, y = int(cx), int(cy)
    l, rr = min(x, r), min(OW - x, r + 1)
    t, b = min(y, r), min(OH - y, r + 1)
    if l + rr <= 0 or t + b <= 0:
        return
    np.maximum(hm[y - t:y + b, x - l:x + rr], g[r - t:r + b, r - l:r + rr], out=hm[y - t:y + b, x - l:x + rr])


def targets(objs, flip=False, ox=0, oy=0, cw=W, ch=H):
    """Targets for the crop [ox, ox+cw) x [oy, oy+ch) of the (possibly mirrored) frame."""
    gw, gh = cw // STRIDE, ch // STRIDE
    hm = np.zeros((3, gh, gw), np.float32)
    reg = np.zeros((7, gh, gw), np.float32)   # wh(2) off(2) head(2) rng(1)
    mask = np.zeros((gh, gw), np.float32)
    rmask = np.zeros((gh, gw), np.float32)    # robots only (heading)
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
        reg[:, iy, ix] = [np.log(bw), np.log(bh), cx - ix, cy - iy, np.cos(rh), np.sin(rh), np.log(max(o["range"], 0.1))]
        mask[iy, ix] = 1
        rmask[iy, ix] = 1 if o["cls"] else 0
    return hm, reg, mask, rmask


def webcam_look(img):
    """Random USB-webcam degradations on a uint8 RGB crop: gamma, saturation, motion or focus blur, MJPEG compression."""
    f = img.astype(np.float32) / 255.0
    f = f ** np.random.uniform(0.7, 1.5)                                                   # exposure curve
    grey = f.mean(axis=2, keepdims=True)
    f = grey + (f - grey) * np.random.uniform(0.6, 1.3)                                    # saturation
    img = np.clip(f * 255.0, 0, 255).astype(np.uint8)
    r = np.random.rand()
    if r < 0.3:                                                                            # motion blur (robot turning / driving)
        k = np.random.randint(3, 10)
        ker = np.zeros((k, k), np.float32)
        ker[k // 2, :] = 1.0 / k
        ker = cv2.warpAffine(ker, cv2.getRotationMatrix2D((k / 2 - 0.5, k / 2 - 0.5), np.random.uniform(0, 180), 1.0), (k, k))
        img = cv2.filter2D(img, -1, ker / max(ker.sum(), 1e-6))
    elif r < 0.5:                                                                          # focus blur
        img = cv2.GaussianBlur(img, (0, 0), np.random.uniform(0.5, 1.5))
    if np.random.rand() < 0.8:                                                             # MJPEG artefacts
        ok, enc = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, int(np.random.randint(30, 90))])
        img = cv2.imdecode(enc, cv2.IMREAD_UNCHANGED)
    return np.ascontiguousarray(img)


class Frames(torch.utils.data.Dataset):
    def __init__(self, folder, idx=None, augment=False, webcam=False, targets_fn=None, is_robot=None, photometric=True):
        self.folder = folder
        self.targets_fn = targets_fn or targets                    # v2 (camnet/v2.py) passes its own
        self.is_robot = is_robot or (lambda o: o["cls"] > 0)
        self.webcam = webcam   # extra USB-webcam look (MJPEG stream): blur, JPEG artefacts, gamma, saturation
        self._x = None      # opened on first use, inside the worker (a memmap cannot be pickled to Windows worker processes)
        self._lab = None
        self.idx = np.arange(len(self.lab)) if idx is None else np.asarray(idx)
        self.augment = augment
        self.photometric = photometric   # False: brightness / colour / noise done on the GPU (camnet.v2.gpu_photometric)

    @property
    def x(self):
        if self._x is None:
            self._x = np.load(os.path.join(self.folder, "frames.npy"), mmap_mode="r")
        return self._x

    @property
    def lab(self):
        if self._lab is None:
            self._lab = json.load(open(os.path.join(self.folder, "labels.json")))
        return self._lab

    def __getstate__(self):
        d = dict(self.__dict__)
        d["_x"] = None
        d["_lab"] = None      # the big arrays are re-opened inside each worker, never pickled through the pipe
        return d

    def __len__(self):
        return len(self.idx)

    def __getitem__(self, k):
        i = self.idx[k]
        img = np.array(self.x[i])
        flip = False
        ox = oy = 0
        cw, ch = W, H
        if self.augment:
            flip = np.random.rand() < 0.5
            if flip:
                img = img[:, ::-1]
            # a 192x144 crop, centred on a random robot 60% of the time (robots are the rare class), else anywhere
            cw, ch = 192, 144
            objs = self.lab[i]["objects"]
            rob = [o for o in objs if self.is_robot(o)]
            if rob and np.random.rand() < 0.6:
                o = rob[np.random.randint(len(rob))]
                bx = (o["box"][0] + o["box"][2]) / 2
                bx = W - bx if flip else bx
                by = (o["box"][1] + o["box"][3]) / 2
                ox = int(np.clip(bx - cw / 2 + np.random.randint(-50, 50), 0, W - cw)) // 8 * 8
                oy = int(np.clip(by - ch / 2 + np.random.randint(-30, 30), 0, H - ch)) // 8 * 8
            else:
                ox = np.random.randint(0, (W - cw) // 8 + 1) * 8
                oy = np.random.randint(0, (H - ch) // 8 + 1) * 8
            img = img[oy:oy + ch, ox:ox + cw]
        if self.augment and self.photometric:
            img = img.astype(np.float32)
            img = img * np.random.uniform(0.75, 1.25) + np.random.uniform(-20, 20)           # contrast / brightness
            img = img * np.random.uniform(0.9, 1.1, 3)                                         # colour balance
            img = img + np.random.randn(*img.shape) * np.random.uniform(0, 6)                 # sensor noise
            img = np.clip(img, 0, 255).astype(np.uint8)
            if self.webcam:
                img = webcam_look(img)
        t = self.targets_fn(self.lab[i]["objects"], flip, ox, oy, cw, ch)
        return (torch.from_numpy(np.ascontiguousarray(img)),) + tuple(torch.from_numpy(a) for a in t)
