"""CPU vs GPU training benchmark for the camera model (the only F.E.L.I.X. network trained with PyTorch). It does not
change or use the production training (camnet/train_v2.py): same model (CamNetV2), loss, optimiser and batch size, on a
fixed dataset, on each device.

  python bench_gpu.py [--devices cpu,cuda] [--bs 32] [--steps 100] [--data PACK_DIR] [--workers 2] [--amp]

Two measurements per device:
  compute   batches already in device memory: the speed of the network step alone (forward, loss, backward, AdamW).
  pipeline  (with --data) the real data path: Frames (augmentation in DataLoader workers on the CPU) -> device -> step.
            Shows whether the CPU feeding the GPU is the limit (Colab gives 2 CPU cores).
Without --data the dataset is synthetic but fixed (seed 0): 256 random frames with random labelled objects, built with
camnet.v2.targets, so every device trains on identical input. Reports steps/s, frames/s, time per step, total time,
peak device memory and GPU utilisation (nvidia-smi, sampled every 0.2 s; not available for Apple MPS).
Colab:  !git clone https://github.com/Aeligal/FELIX-AI && cd FELIX-AI/vision && pip -q install opencv-python-headless
        !cd FELIX-AI/vision && python bench_gpu.py --devices cpu,cuda --amp
"""
import argparse, json, os, platform, subprocess, sys, threading, time
import numpy as np, torch
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from camnet import v2
from camnet.model import W, H, preprocess


def synthetic(n=256, seed=0):
    rs = np.random.RandomState(seed)
    imgs = rs.randint(0, 256, (n, H, W, 3), dtype=np.uint8)
    tg = []
    for _ in range(n):
        objs = []
        for _ in range(rs.randint(1, 12)):
            w, h = rs.uniform(4, 60), rs.uniform(4, 60)
            x, y = rs.uniform(0, W - w), rs.uniform(0, H - h)
            c = int(rs.randint(0, v2.NC))
            objs.append({"cls": c, "box": [x, y, x + w, y + h], "range": float(rs.uniform(0.5, 8)), "rel_heading": float(rs.uniform(-3, 3)),
                         "color": [float(rs.rand()), float(rs.rand()), float(rs.rand())], "size": float(rs.uniform(0.1, 1.0))})
        tg.append(v2.targets(objs))
    return torch.from_numpy(imgs), [torch.from_numpy(np.stack([t[k] for t in tg])) for k in range(5)]


class GpuUtil:
    """Samples nvidia-smi in the background (CUDA only)."""
    def __init__(self):
        self.samples, self.on = [], False

    def __enter__(self):
        self.on = True
        self.t = threading.Thread(target=self._run, daemon=True)
        self.t.start()
        return self

    def _run(self):
        while self.on:
            try:
                out = subprocess.run(["nvidia-smi", "--query-gpu=utilization.gpu", "--format=csv,noheader,nounits"],
                                     capture_output=True, text=True, timeout=5).stdout.split()
                self.samples.append(float(out[0]))
            except (OSError, ValueError, IndexError, subprocess.TimeoutExpired):
                return
            time.sleep(0.2)

    def __exit__(self, *a):
        self.on = False
        self.t.join(timeout=6)

    def mean(self):
        return round(float(np.mean(self.samples)), 1) if self.samples else None


def sync(dev):
    if dev.type == "cuda":
        torch.cuda.synchronize()
    elif dev.type == "mps":
        torch.mps.synchronize()


def make(dev, width, seed=0):
    torch.manual_seed(seed)
    net = v2.CamNetV2(width).to(dev)
    return net, torch.optim.AdamW(net.parameters(), lr=2e-3, weight_decay=1e-4)


def step(net, opt, img, tg, amp, scaler):
    with torch.autocast(device_type="cuda", dtype=torch.float16, enabled=amp):
        loss, _ = v2.loss_fn(net(preprocess(img)), *tg)
    opt.zero_grad(set_to_none=True)
    scaler.scale(loss).backward() if amp else loss.backward()
    if amp:
        scaler.step(opt)
        scaler.update()
    else:
        opt.step()
    return loss


def bench_compute(dev, a, imgs, tgs, amp=False):
    net, opt = make(dev, a.width)
    scaler = torch.amp.GradScaler("cuda", enabled=amp) if dev.type == "cuda" else None
    n = imgs.shape[0]
    batches = []
    for s in range(0, n - a.bs + 1, a.bs):
        batches.append((imgs[s:s + a.bs].to(dev), [t[s:s + a.bs].to(dev) for t in tgs]))
    if dev.type == "cuda":
        torch.cuda.reset_peak_memory_stats()
    for k in range(a.warmup):
        step(net, opt, *batches[k % len(batches)], amp, scaler)
    sync(dev)
    with GpuUtil() if dev.type == "cuda" else _Null() as gu:
        t0 = time.perf_counter()
        for k in range(a.steps):
            loss = step(net, opt, *batches[k % len(batches)], amp, scaler)
        sync(dev)
        dt = time.perf_counter() - t0
    return _row(dev, "compute" + ("+amp" if amp else ""), a, dt, gu, float(loss))


def bench_pipeline(dev, a, amp=False):
    from camnet.data import Frames
    ds = Frames(a.data, np.arange(min(len(Frames(a.data)), 4000)), augment=True, targets_fn=v2.targets, is_robot=v2.is_robot)
    dl = torch.utils.data.DataLoader(ds, batch_size=a.bs, shuffle=True, num_workers=a.workers, drop_last=True,
                                     persistent_workers=a.workers > 0, pin_memory=dev.type == "cuda",
                                     generator=torch.Generator().manual_seed(0))
    net, opt = make(dev, a.width)
    scaler = torch.amp.GradScaler("cuda", enabled=amp) if dev.type == "cuda" else None
    it = iter(dl)
    def nxt():
        nonlocal it
        try:
            b = next(it)
        except StopIteration:
            it = iter(dl)
            b = next(it)
        return b[0].to(dev, non_blocking=True), [t.to(dev, non_blocking=True) for t in b[1:]]
    for _ in range(a.warmup):
        step(net, opt, *nxt(), amp, scaler)
    sync(dev)
    with GpuUtil() if dev.type == "cuda" else _Null() as gu:
        t0 = time.perf_counter()
        for _ in range(a.steps):
            loss = step(net, opt, *nxt(), amp, scaler)
        sync(dev)
        dt = time.perf_counter() - t0
    return _row(dev, f"pipeline({a.workers} workers)" + ("+amp" if amp else ""), a, dt, gu, float(loss))


class _Null:
    def __enter__(self):
        return self

    def __exit__(self, *a):
        pass

    def mean(self):
        return None


def _row(dev, mode, a, dt, gu, loss):
    mem = round(torch.cuda.max_memory_allocated() / 2 ** 30, 2) if dev.type == "cuda" else None
    return {"device": dev.type, "mode": mode, "batch": a.bs, "steps": a.steps, "total_s": round(dt, 2), "steps_per_s": round(a.steps / dt, 2),
            "frames_per_s": round(a.steps * a.bs / dt, 1), "ms_per_step": round(1000 * dt / a.steps, 1), "gpu_util_pct": gu.mean(),
            "peak_mem_gb": mem, "last_loss": round(loss, 3)}


def main():
    ap = argparse.ArgumentParser()
    avail = ["cpu"] + (["cuda"] if torch.cuda.is_available() else []) + (["mps"] if torch.backends.mps.is_available() else [])
    ap.add_argument("--devices", default=",".join(avail)); ap.add_argument("--bs", type=int, default=32)
    ap.add_argument("--steps", type=int, default=100); ap.add_argument("--warmup", type=int, default=10)
    ap.add_argument("--width", type=float, default=1.5); ap.add_argument("--data", default=None)
    ap.add_argument("--workers", type=int, default=2); ap.add_argument("--amp", action="store_true")
    ap.add_argument("--out", default="bench_gpu.json")
    a = ap.parse_args()
    torch.backends.cudnn.benchmark = True
    info = {"python": platform.python_version(), "torch": torch.__version__, "cpu": platform.processor() or platform.machine(),
            "cpu_threads": torch.get_num_threads(), "cpu_cores": os.cpu_count(),
            "gpu": torch.cuda.get_device_name(0) if torch.cuda.is_available() else None}
    print(json.dumps(info))
    imgs, tgs = synthetic()
    rows = []
    for d in a.devices.split(","):
        dev = torch.device(d)
        rows.append(bench_compute(dev, a, imgs, tgs))
        print(json.dumps(rows[-1]), flush=True)
        if a.amp and d == "cuda":
            rows.append(bench_compute(dev, a, imgs, tgs, amp=True))
            print(json.dumps(rows[-1]), flush=True)
        if a.data:
            rows.append(bench_pipeline(dev, a, amp=a.amp and d == "cuda"))
            print(json.dumps(rows[-1]), flush=True)
    cpu = next((r for r in rows if r["device"] == "cpu" and r["mode"] == "compute"), None)
    print(f"\n{'device':6} {'mode':26} {'steps/s':>8} {'frames/s':>9} {'ms/step':>8} {'GPU %':>6} {'mem GB':>7} {'vs CPU':>7}")
    for r in rows:
        vs = f"{r['steps_per_s'] / cpu['steps_per_s']:.1f}x" if cpu else ""
        print(f"{r['device']:6} {r['mode']:26} {r['steps_per_s']:8.2f} {r['frames_per_s']:9.1f} {r['ms_per_step']:8.1f} "
              f"{str(r['gpu_util_pct'] or '-'):>6} {str(r['peak_mem_gb'] or '-'):>7} {vs:>7}")
    json.dump({"info": info, "args": vars(a), "results": rows}, open(a.out, "w"), indent=1)
    print("saved", a.out)


if __name__ == "__main__":
    main()
