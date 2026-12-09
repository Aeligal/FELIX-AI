"""Train camera model v2 (camnet/v2.py):  python -m camnet.train_v2 DATA_DIR OUT.pt [--minutes M] [--device mps] [--resume]
DATA_DIR = a pack (pack_data.py) of frames labelled by labels_v2.gd. Saves OUT.pt whenever the held-out mean F1 improves."""
import argparse, json, os, time, numpy as np, torch
from .model import preprocess
from .data import Frames, split_by_scene
from . import v2

SPLIT = "scene-v1"   # how held-out frames are chosen; a checkpoint scored on another split has a best that does not compare


def resumed_best(st):
    """The best held-out F1 to beat after resuming: -1 when the state was scored on another split."""
    return st["best"] if st.get("split") == SPLIT else -1.0


def pack_id(data):
    """Which frames a checkpoint was trained on: the names and sizes of its files (a new render changes them)."""
    return sorted((f, os.path.getsize(os.path.join(data, f))) for f in os.listdir(data))


def restart(st, pack, budget_s):
    """(best, epoch, spent, fresh) after resuming state st. Budget used up: a new schedule (spent 0, warm-up again);
    on new frames the best score starts over too (the held-out frames changed, the old score does not compare)."""
    if st["spent"] < budget_s:
        return st["best"], st["epoch"], st["spent"], False
    return (st["best"] if st.get("pack") == pack else -1.0), 0, 0.0, True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data"); ap.add_argument("out")
    ap.add_argument("--minutes", type=float, default=60); ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--bs", type=int, default=32); ap.add_argument("--lr", type=float, default=2e-3)
    ap.add_argument("--width", type=float, default=1.5); ap.add_argument("--val", type=int, default=600)
    ap.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    ap.add_argument("--webcam", action="store_true"); ap.add_argument("--resume", action="store_true")
    ap.add_argument("--gpu-aug", action="store_true", help="brightness / colour / noise on the GPU (CPU-poor machines: Colab)")
    ap.add_argument("--lens", type=float, default=0.5, help="chance a training frame gets a random real-lens distortion")
    ap.add_argument("--amp", action="store_true", help="float16 mixed precision (CUDA)")
    ap.add_argument("--restart-if-done", action="store_true",
                    help="resumed with its time budget used up: start a new schedule from the trained weights")
    a = ap.parse_args()
    dev = torch.device(a.device)
    every = Frames(a.data)
    n = len(every)
    tri, vai = split_by_scene(every.lab, a.val)   # whole scenes held out (a random frame split leaks near-copies)
    kw = dict(targets_fn=v2.targets, is_robot=v2.is_robot)
    tr = Frames(a.data, tri, augment=True, webcam=a.webcam, photometric=not a.gpu_aug, lens=a.lens, **kw)
    va = Frames(a.data, vai, **kw)
    dl = torch.utils.data.DataLoader(tr, batch_size=a.bs, shuffle=True, num_workers=a.workers, drop_last=True,
                                     persistent_workers=a.workers > 0, pin_memory=dev.type == "cuda")
    net = v2.CamNetV2(a.width).to(dev)
    opt = torch.optim.AdamW(net.parameters(), lr=a.lr, weight_decay=1e-4)
    amp = a.amp and dev.type == "cuda"
    scaler = torch.amp.GradScaler("cuda", enabled=amp)
    torch.backends.cudnn.benchmark = True
    best, epoch, spent = -1.0, 0, 0.0
    state = a.out + ".state"
    if a.resume and os.path.exists(state):
        st = torch.load(state, map_location=dev, weights_only=False)
        net.load_state_dict(st["net"]); opt.load_state_dict(st["opt"]); best, epoch, spent = st["best"], st["epoch"], st["spent"]
        print(f"resumed at epoch {epoch}, best {best:.3f}")
        if resumed_best(st) != best:
            best = st["best"] = -1.0
            print("held-out frames are now whole scenes: the old best does not compare, starting over", flush=True)
        if a.restart_if_done:
            best, epoch, spent, fresh = restart(st, pack_id(a.data), a.minutes * 60)
            if fresh:
                opt = torch.optim.AdamW(net.parameters(), lr=a.lr, weight_decay=1e-4)
                print(f"time budget used up: new schedule from the trained weights (best kept: {best:.3f})", flush=True)
    t_start, total = time.time() - spent, a.minutes * 60
    print(f"{n} frames ({len(tr)} train, {len(va)} held out), {sum(p.numel() for p in net.parameters())} parameters, device {dev}", flush=True)
    while time.time() - t_start < total:
        net.train()
        tl, k, t0 = 0.0, 0, time.time()
        for batch in dl:
            frac = min((time.time() - t_start) / total, 1.0)
            for g in opt.param_groups:
                g["lr"] = a.lr * (0.5 * (1 + np.cos(np.pi * frac)) * 0.97 + 0.03) * min(1.0, (epoch * len(dl) + k + 1) / 200)
            img, *tg = [b.to(dev, non_blocking=True) for b in batch]
            if a.gpu_aug:
                img = v2.gpu_photometric(img)
            with torch.autocast(device_type="cuda", dtype=torch.float16, enabled=amp):
                out = net(preprocess(img))
            loss, _ = v2.loss_fn(tuple(o.float() for o in out), *tg)
            opt.zero_grad(set_to_none=True)
            scaler.scale(loss).backward(); scaler.step(opt); scaler.update()
            tl += loss.item(); k += 1
            if time.time() - t_start > total:
                break
        epoch += 1
        rep = v2.evaluate(net, va)
        cls = " ".join(f"{c} {v['f1']:.2f}" for c, v in rep["classes"].items() if v["n"])
        print(f"epoch {epoch}  loss {tl / max(k, 1):.3f}  {time.time() - t0:.0f}s | held-out F1 {rep['f1']:.3f} ({cls}) "
              f"hue err {rep['hue_deg']:.0f}deg size err {rep['size_pct']:.0f}% range err {rep['range_pct']:.0f}%", flush=True)
        if rep["f1"] > best:
            best = rep["f1"]
            torch.save({"net": net.state_dict(), "width": a.width, "arch": "v2", "classes": v2.CLASSES, "report": rep, "epoch": epoch}, a.out)
            json.dump(rep, open(a.out + ".report.json", "w"), indent=1)
        torch.save({"net": net.state_dict(), "opt": opt.state_dict(), "best": best, "epoch": epoch, "spent": time.time() - t_start,
                    "pack": pack_id(a.data), "split": SPLIT}, state)
    print("done, best held-out mean F1", best)


if __name__ == "__main__":
    main()
