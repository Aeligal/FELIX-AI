"""The camera model: a tiny CenterNet-style detector for a 320x240 camera frame.
Output grid 80x60 (stride 4). Per cell:
  heatmap  3 classes: ball, robot_blue, robot_red       (a peak = an object centre; the TEAM is part of the class)
  wh       box width, height in pixels (log)
  off      sub-cell centre offset
  head     cos, sin of the robot's heading relative to the camera (robots only)
  rng      log range in metres
"""
import torch, torch.nn as nn, torch.nn.functional as F

W, H, STRIDE = 320, 240, 4
CLASSES = ["ball", "robot_blue", "robot_red"]


def cbr(i, o, s=1):
    return nn.Sequential(nn.Conv2d(i, o, 3, s, 1, bias=False), nn.BatchNorm2d(o), nn.ReLU(inplace=True))


class Res(nn.Module):
    def __init__(self, c):
        super().__init__()
        self.a, self.b = cbr(c, c), nn.Sequential(nn.Conv2d(c, c, 3, 1, 1, bias=False), nn.BatchNorm2d(c))

    def forward(self, x):
        return F.relu(x + self.b(self.a(x)))


class CamNetV1(nn.Module):
    def __init__(self, w=1.0):
        super().__init__()
        c1, c2, c3, c4 = [int(c * w) for c in (16, 32, 64, 96)]
        self.s1 = cbr(3, c1, 2)                                   # 160x120
        self.s2 = nn.Sequential(cbr(c1, c2, 2), Res(c2))          # 80x60
        self.s3 = nn.Sequential(cbr(c2, c3, 2), Res(c3))          # 40x30
        self.s4 = nn.Sequential(cbr(c3, c4, 2), Res(c4))          # 20x15
        self.l4, self.l3 = nn.Conv2d(c4, c3, 1), nn.Conv2d(c3, c2, 1)
        self.fuse3, self.fuse2 = cbr(c3, c3), cbr(c2, c2)
        self.trunk = cbr(c2, 48)
        self.hm = nn.Conv2d(48, 3, 1)
        self.reg = nn.Conv2d(48, 2 + 2 + 2 + 1, 1)   # wh(2) off(2) head(2) rng(1)
        nn.init.constant_(self.hm.bias, -2.19)

    def forward(self, x):
        x = self.s1(x)
        f2 = self.s2(x)
        f3 = self.s3(f2)
        f4 = self.s4(f3)
        p3 = self.fuse3(f3 + F.interpolate(self.l4(f4), size=f3.shape[-2:], mode="nearest"))
        p2 = self.fuse2(f2 + F.interpolate(self.l3(p3), size=f2.shape[-2:], mode="nearest"))
        t = self.trunk(p2)
        r = self.reg(t)
        return self.hm(t), r[:, 0:2], r[:, 2:4], r[:, 4:6], r[:, 6:7]


def preprocess(u8):
    """uint8 [B,H,W,3] RGB numpy/torch -> float [B,3,H,W] in 0..1"""
    x = torch.as_tensor(u8).permute(0, 3, 1, 2).float() / 255.0
    return x


@torch.no_grad()
def decode(out, thr=0.3, k=40):
    """Network output -> per frame a list of detections (dicts), like a Limelight neural detector result."""
    hm, wh, off, head, rng = out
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
            ox, oy = off[b, 0, y, x].item(), off[b, 1, y, x].item()
            bw, bh = wh[b, 0, y, x].exp().item(), wh[b, 1, y, x].exp().item()
            cx, cy = (x + ox) * STRIDE, (y + oy) * STRIDE
            hc, hs = head[b, 0, y, x].item(), head[b, 1, y, x].item()
            dets.append({"cls": c, "name": CLASSES[c], "score": s, "cx": cx, "cy": cy, "w": bw, "h": bh,
                         "rel_heading": float(torch.atan2(torch.tensor(hs), torch.tensor(hc))) if c else 0.0,
                         "range": rng[b, 0, y, x].exp().item()})
        res.append(dets)
    return res


class CamNet(nn.Module):
    """The light detector (~0.22 M parameters, ~190 M multiply-adds per 320x240 frame): about twice as fast to train as V1."""
    def __init__(self, w=1.0):
        super().__init__()
        c1, c2, c3, c4 = [int(c * w) for c in (16, 32, 64, 96)]
        self.s1 = cbr(3, c1, 2)                                              # 160x120
        self.s2 = cbr(c1, c2, 2)                                             # 80x60
        self.s3 = nn.Sequential(cbr(c2, c3, 2), cbr(c3, c3))                 # 40x30
        self.s4 = nn.Sequential(cbr(c3, c4, 2), cbr(c4, c4))                 # 20x15
        self.l4, self.l3 = nn.Conv2d(c4, c3, 1), nn.Conv2d(c3, c2, 1)
        self.trunk = cbr(c2, 32)
        self.hm = nn.Conv2d(32, 3, 1)
        self.reg = nn.Conv2d(32, 7, 1)                                       # wh(2) off(2) head(2) rng(1)
        nn.init.constant_(self.hm.bias, -2.19)

    def forward(self, x):
        f2 = self.s2(self.s1(x))
        f3 = self.s3(f2)
        f4 = self.s4(f3)
        p3 = f3 + F.interpolate(self.l4(f4), size=f3.shape[-2:], mode="nearest")
        p2 = f2 + F.interpolate(self.l3(p3), size=f2.shape[-2:], mode="nearest")
        t = self.trunk(p2)
        r = self.reg(t)
        return self.hm(t), r[:, 0:2], r[:, 2:4], r[:, 4:6], r[:, 6:7]
