"""Path predictor for unseen robots:  python train_predictor.py TRACKS_GLOB OUT_MODEL.txt [--epochs N]
Input (10, alliance frame): x, y, vx, vy, cos h, sin h, age/6, t/160, own HUB active, other HUB active.
Output: displacement after `age` s (dx, dy)/8 m. Saved in the felix-mlp text format (tanh), read by scripts/vision/predictor.gd."""
import glob, sys, time, numpy as np, torch, torch.nn as nn

L, Wd, MAXT = 16.54, 8.07, 160.0
ap = sys.argv
files = sorted(glob.glob(ap[1])); out = ap[2]
epochs = int(ap[ap.index("--epochs") + 1]) if "--epochs" in ap else 30
rows = np.concatenate([np.loadtxt(f, delimiter=",") for f in files])
print("rows", len(rows), "files", len(files))
m, i, t, x, y, vx, vy, h, team, ho, hp = rows.T
key = m * 10 + i
order = np.lexsort((t, key)); rows = rows[order]
m, i, t, x, y, vx, vy, h, team, ho, hp = rows.T
key = m * 10 + i
# frame: red sees the field rotated 180 degrees
red = team == 1
fx = np.where(red, L - x, x); fy = np.where(red, Wd - y, y)
fvx = np.where(red, -vx, vx); fvy = np.where(red, -vy, vy)
fh = np.where(red, h + np.pi, h)
rng = np.random.RandomState(0)
# samples: for each row, 3 random ages 0.2..6 s while the same robot continues in the same match
idx_by = {}
starts = np.flatnonzero(np.r_[True, key[1:] != key[:-1]]); ends = np.r_[starts[1:], len(key)]
X, Y = [], []
for s, e in zip(starts, ends):
    n = e - s
    for k in range(s, e, 1):
        for _ in range(2):
            age = rng.uniform(0.2, 6.0)
            j = k + int(round(age / 0.2))
            if j >= e:
                continue
            # the tracker's velocity is noisy: perturb
            nv = rng.randn(2) * 0.25
            X.append([fx[k] / L * 2 - 1, fy[k] / Wd * 2 - 1, (fvx[k] + nv[0]) / 4.5, (fvy[k] + nv[1]) / 4.5, np.cos(fh[k] + rng.randn() * 0.15), np.sin(fh[k] + rng.randn() * 0.15),
                      (j - k) * 0.2 / 6.0, t[k] / MAXT, ho[k], hp[k]])
            Y.append([(fx[j] - fx[k]) / 8.0, (fy[j] - fy[k]) / 8.0])
X = torch.tensor(np.array(X), dtype=torch.float32); Y = torch.tensor(np.array(Y), dtype=torch.float32)
print("samples", len(X))
nv = len(X) // 20
Xv, Yv, X, Y = X[:nv], Y[:nv], X[nv:], Y[nv:]
net = nn.Sequential(nn.Linear(10, 32), nn.Tanh(), nn.Linear(32, 32), nn.Tanh(), nn.Linear(32, 2), nn.Tanh())
opt = torch.optim.Adam(net.parameters(), 3e-3)
# the baseline the network has to beat: velocity that fades (what the world model does without it)
def baseline(Xb):
    age = Xb[:, 6] * 6.0; tau = 1.6
    v = Xb[:, 2:4] * 4.5
    return v * (tau * (1 - torch.exp(-age / tau))).unsqueeze(1) / 8.0
for ep in range(epochs):
    perm = torch.randperm(len(X))
    for s in range(0, len(X), 512):
        b = perm[s:s + 512]
        loss = ((net(X[b]) - Y[b]) ** 2).mean()
        opt.zero_grad(); loss.backward(); opt.step()
    if ep % 5 == 4 or ep == epochs - 1:
        with torch.no_grad():
            e_net = ((net(Xv) - Yv).norm(dim=1) * 8).mean().item(); e_base = ((baseline(Xv) - Yv).norm(dim=1) * 8).mean().item()
            e_zero = (Yv.norm(dim=1) * 8).mean().item()
        print(f"epoch {ep + 1}  held-out mean error: network {e_net:.2f} m   fading velocity {e_base:.2f} m   standing still {e_zero:.2f} m", flush=True)
with torch.no_grad():
    params = []
    for l in net:
        if isinstance(l, nn.Linear):
            params += l.weight.flatten().tolist() + l.bias.flatten().tolist()
with open(out, "w") as f:
    f.write("felix-mlp 1\nlayers 4\n10 32 32 2\nactivation tanh\nparams %d\n" % len(params))
    f.write(" ".join("%.9g" % p for p in params) + "\n")
json_out = out + ".report.txt"
open(json_out, "w").write(f"samples {len(X)} held-out error network {e_net:.3f} m, fading velocity {e_base:.3f} m, standing still {e_zero:.3f} m\n")
print("saved", out)
