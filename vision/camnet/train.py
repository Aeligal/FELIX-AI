"""Train the camera model:  python -m camnet.train DATA_DIR OUT.pt [--minutes M] [--threads N] [--resume]
Saves OUT.pt whenever the held-out score improves, and prints a held-out report every epoch."""
import argparse, json, os, time, numpy as np, torch, torch.nn.functional as F
from .model import CamNet, preprocess, decode
from .data import Frames
from .evaluate import evaluate


def focal(pred, gt):
    p = pred.sigmoid().clamp(1e-4, 1 - 1e-4)
    pos = gt.eq(1).float()
    neg = 1 - pos
    pl = torch.log(p) * (1 - p) ** 2 * pos
    nl = torch.log(1 - p) * p ** 2 * (1 - gt) ** 4 * neg
    n = pos.sum().clamp(min=1)
    return -(pl.sum() + nl.sum()) / n


def loss_fn(out, hm, reg, mask, rmask):
    ph, wh, off, head, rng = out
    l_hm = focal(ph, hm)
    m = mask.unsqueeze(1)
    n = mask.sum().clamp(min=1)
    l_wh = (F.l1_loss(wh, reg[:, 0:2], reduction="none") * m).sum() / n
    l_off = (F.l1_loss(off, reg[:, 2:4], reduction="none") * m).sum() / n
    l_rng = (F.l1_loss(rng, reg[:, 6:7], reduction="none") * m).sum() / n
    hn = F.normalize(head, dim=1)
    nr = rmask.sum().clamp(min=1)
    l_head = ((1 - (hn * reg[:, 4:6]).sum(1)) * rmask).sum() / nr
    return l_hm + 0.1 * l_wh + l_off + 0.5 * l_rng + 0.5 * l_head, [l_hm.item(), l_wh.item(), l_off.item(), l_rng.item(), l_head.item()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data"); ap.add_argument("out")
    ap.add_argument("--minutes", type=float, default=30); ap.add_argument("--threads", type=int, default=0)
    ap.add_argument("--workers", type=int, default=2); ap.add_argument("--bs", type=int, default=32)
    ap.add_argument("--lr", type=float, default=2e-3); ap.add_argument("--resume", action="store_true")
    ap.add_argument("--init", default=""); ap.add_argument("--val", type=int, default=600); ap.add_argument("--width", type=float, default=1.0)
    ap.add_argument("--webcam", action="store_true", help="extra USB-webcam augmentation")
    a = ap.parse_args()
    if a.threads:
        torch.set_num_threads(a.threads)
    full = Frames(a.data)
    n = len(full)
    rs = np.random.RandomState(0)
    perm = rs.permutation(n)
    val_idx, tr_idx = perm[:a.val], perm[a.val:]
    tr = Frames(a.data, tr_idx, augment=True, webcam=a.webcam)
    va = Frames(a.data, val_idx)
    dl = torch.utils.data.DataLoader(tr, batch_size=a.bs, shuffle=True, num_workers=a.workers, drop_last=True, persistent_workers=a.workers > 0)
    net = CamNet(a.width)
    best, epoch, spent = -1.0, 0, 0.0
    state = a.out + ".state"
    opt = torch.optim.AdamW(net.parameters(), lr=a.lr, weight_decay=1e-4)
    if a.init and not (a.resume and os.path.exists(state)):
        net.load_state_dict(torch.load(a.init, map_location="cpu", weights_only=False)["net"])
        print(f"started from the weights of {a.init}")
    if a.resume and os.path.exists(state):
        st = torch.load(state, weights_only=False)
        net.load_state_dict(st["net"]); opt.load_state_dict(st["opt"]); best, epoch, spent = st["best"], st["epoch"], st["spent"]
        print(f"resumed at epoch {epoch}, best {best:.3f}")
    t_start = time.time() - spent
    total = a.minutes * 60
    steps_per_epoch = len(dl)
    while time.time() - t_start < total:
        net.train()
        tl, k, t0 = 0.0, 0, time.time()
        for img, hm, reg, mask, rmask in dl:
            frac = min((time.time() - t_start) / total, 1.0)
            for g in opt.param_groups:
                g["lr"] = a.lr * (0.5 * (1 + np.cos(np.pi * frac)) * 0.97 + 0.03) * min(1.0, (epoch * steps_per_epoch + k + 1) / 200)
            loss, parts = loss_fn(net(preprocess(img)), hm, reg, mask, rmask)
            opt.zero_grad(); loss.backward(); opt.step()
            tl += loss.item(); k += 1
            if time.time() - t_start > total:
                break
        epoch += 1
        rep = evaluate(net, va)
        score = rep["f1"]
        print(f"epoch {epoch}  loss {tl / max(k, 1):.3f}  {time.time() - t0:.0f}s | held-out F1 {rep['f1']:.3f} (ball {rep['ball']['f1']:.3f} robot {rep['robot']['f1']:.3f} team ok {rep['team_acc']:.3f}) "
              f"centre err {rep['centre_px']:.2f}px heading err {rep['heading_deg']:.1f}deg range err {rep['range_pct']:.1f}%", flush=True)
        if score > best:
            best = score
            torch.save({"net": net.state_dict(), "width": a.width, "arch": "light", "report": rep, "epoch": epoch}, a.out)
            json.dump(rep, open(a.out + ".report.json", "w"), indent=1)
        torch.save({"net": net.state_dict(), "opt": opt.state_dict(), "best": best, "epoch": epoch, "spent": time.time() - t_start}, state)
    print("done, best held-out F1", best)


if __name__ == "__main__":
    main()
