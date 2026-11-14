"""The camera brain: the Limelight stand-in. A TCP server that takes rendered camera frames from the 3D game and answers,
per camera, what a Limelight would: neural detections (ball / robot, team, box, range, heading), AprilTags with their
corners, a pose from the tags (botpose, MegaTag-style: all visible tag corners -> PnP), and timings.

  python -m camnet.brain --model camnet.pt --port 9300

Request  : 4-byte big-endian header length, JSON header {"cams":[{"robot":i,"cam":[x,y,h,yaw]},...],"t":sim time}, then
           len(cams) raw RGB frames (320x240x3 bytes each).   First message: {"hello":true,"tags":[{id,corners:[[x,y,h]x4]}]}
Reply    : one JSON line {"results":[{robot, detections, tags, botpose, ms}], "ms": total, "infer_ms": ...}
"""
import argparse, json, os, socket, struct, time, math
import numpy as np, cv2, torch
from .model import CamNet, preprocess, decode, W, H

FOCAL = (W / 2.0) / math.tan(math.radians(91.2) / 2.0)
K = np.array([[FOCAL, 0, W / 2.0], [0, FOCAL, H / 2.0], [0, 0, 1]], np.float64)
MOUNT_FORWARD = 0.30


def recv_exact(c, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = c.recv(n - len(buf))
        if not chunk:
            raise ConnectionError
        buf += chunk
    return bytes(buf)


class Brain:
    def __init__(self, path, threads=4, thr=0.3):
        if threads:
            torch.set_num_threads(threads)
        ck = torch.load(path, map_location="cpu", weights_only=False) if path else None
        self.net = CamNet(ck.get("width", 1.0) if ck else 1.0)
        if ck:
            self.net.load_state_dict(ck["net"])
        self.net.eval()
        self.thr = thr
        self.path = path
        self.mtime = os.path.getmtime(path) if path and os.path.exists(path) else 0.0
        self.detector = cv2.aruco.ArucoDetector(cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11), cv2.aruco.DetectorParameters())
        self.tags = {}

    def maybe_reload(self):
        """A camera model that is still training keeps getting better: use the newest weights (checked once in a while)."""
        try:
            m = os.path.getmtime(self.path)
            if m > self.mtime + 1.0:
                time.sleep(1.0)    # let the trainer finish writing
                ck = torch.load(self.path, map_location="cpu", weights_only=False)
                net = CamNet(ck.get("width", 1.0)); net.load_state_dict(ck["net"]); net.eval()
                self.net, self.mtime = net, m
                print("camera model reloaded", flush=True)
        except Exception as e:
            print("camera model reload skipped:", e, flush=True)

    def set_tags(self, tags):
        # world frame for PnP is right-handed: (x, h, y)
        self.tags = {t["id"]: np.array([[c[0], c[2], c[1]] for c in t["corners"]], np.float64) for t in tags}
        self.tag_pose = {}
        for t in tags:
            c = np.array(t["corners"], np.float64)
            ctr = c.mean(axis=0); rv = c[1] - c[0]; rv = rv[:2] / np.linalg.norm(rv[:2])
            self.tag_pose[t["id"]] = (ctr, rv, np.array([-rv[1], rv[0]]), float(np.linalg.norm(c[1] - c[0])))

    def single_tag(self, tid, img):
        """One tag: the two IPPE solutions (the tag is a flat square), the one whose camera pitch matches the known 12 deg wins."""
        ctr, rv, n, s = self.tag_pose[tid]
        obj = np.array([[-s / 2, s / 2, 0], [s / 2, s / 2, 0], [s / 2, -s / 2, 0], [-s / 2, -s / 2, 0]], np.float64)
        n_sol, rvecs, tvecs, errs = cv2.solvePnPGeneric(obj, img.astype(np.float64), K, None, flags=cv2.SOLVEPNP_IPPE_SQUARE)
        best = None
        for rvec, tvec, e in zip(rvecs, tvecs, errs):
            R, _ = cv2.Rodrigues(rvec)
            Ct = (-R.T @ tvec).ravel(); ft = R.T @ np.array([0, 0, 1.0])
            C = ctr + Ct[0] * np.array([rv[0], rv[1], 0]) + Ct[1] * np.array([0, 0, 1.0]) + Ct[2] * np.array([n[0], n[1], 0])
            f = ft[0] * np.array([rv[0], rv[1], 0]) + ft[1] * np.array([0, 0, 1.0]) + ft[2] * np.array([n[0], n[1], 0])
            pitch_err = abs(f[2] - (-math.sin(math.radians(12.0))))
            if best is None or pitch_err < best[0]:
                best = (pitch_err, C, f, float(np.ravel(e)[0]))
        _, C, f, e = best
        yaw = math.atan2(f[1], f[0])
        return {"x": float(C[0] - math.cos(yaw) * MOUNT_FORWARD), "y": float(C[1] - math.sin(yaw) * MOUNT_FORWARD), "yaw": yaw, "tags": 1, "reproj_px": e}

    def botpose(self, found):
        pts_o, pts_i = [], []
        for tid, corners in found:
            if tid in self.tags:
                pts_o.append(self.tags[tid]); pts_i.append(corners)
        if not pts_o:
            return None
        if len(pts_o) == 1:
            return self.single_tag([t for t, _ in found if t in self.tags][0], pts_i[0])
        o = np.concatenate(pts_o); i = np.concatenate(pts_i).astype(np.float64)
        ok, rvec, tvec = cv2.solvePnP(o, i, K, None, flags=cv2.SOLVEPNP_ITERATIVE)
        if not ok:
            return None
        R, _ = cv2.Rodrigues(rvec)
        C = (-R.T @ tvec).ravel()
        fw = R.T @ np.array([0, 0, 1.0])
        yaw = math.atan2(fw[2], fw[0])
        proj, _ = cv2.projectPoints(o, rvec, tvec, K, None)
        err = float(np.sqrt(np.mean(np.sum((proj.reshape(-1, 2) - i) ** 2, axis=1))))
        px, py = C[0] - math.cos(yaw) * MOUNT_FORWARD, C[2] - math.sin(yaw) * MOUNT_FORWARD
        return {"x": float(px), "y": float(py), "yaw": yaw, "tags": len(pts_o), "reproj_px": err}

    @staticmethod
    def limelight(dets, tags, ms):
        """The numbers a Limelight publishes to NetworkTables for its best target: tv, tx, ty, ta, tclass, tid, tl.
        Best target = the nearest robot, else the nearest ball (a real Limelight picks by its sort order)."""
        pool = [d for d in dets if d["cls"] > 0] or dets
        out = {"tv": 0, "tx": 0.0, "ty": 0.0, "ta": 0.0, "tclass": "", "tid": -1, "tl": ms, "pipeline": 0}
        if pool:
            d = min(pool, key=lambda d: d["range"])
            out.update(tv=1, tx=math.degrees(math.atan((d["cx"] - W / 2) / FOCAL)), ty=math.degrees(math.atan((H / 2 - d["cy"]) / FOCAL)),
                       ta=100.0 * d["w"] * d["h"] / (W * H), tclass=d["name"])
        if tags:
            t = max(tags, key=lambda t: cv2.contourArea(np.array(t["corners"], np.float32)))
            out["tid"] = t["id"]
        return out

    def process(self, frames, cams):
        t0 = time.perf_counter()
        x = preprocess(np.stack(frames))
        with torch.no_grad():
            out = self.net(x)
        dets = decode(out, self.thr)
        t_inf = (time.perf_counter() - t0) * 1000
        results = []
        for k, (fr, cam) in enumerate(zip(frames, cams)):
            t1 = time.perf_counter()
            gray = cv2.cvtColor(fr, cv2.COLOR_RGB2GRAY)
            corners, ids, _ = self.detector.detectMarkers(gray)
            tags, found = [], []
            if ids is not None:
                for c, i in zip(corners, ids.ravel()):
                    if int(i) in self.tags:
                        tags.append({"id": int(i), "corners": c.reshape(4, 2).tolist()})
                        found.append((int(i), c.reshape(4, 2)))
            bp = self.botpose(found)
            if bp is not None and bp["reproj_px"] > 3.0:
                bp = None      # corners do not agree with the pose (tiny far tags): not reported
            tag_ms = (time.perf_counter() - t1) * 1000
            results.append({"robot": cam["robot"], "detections": dets[k], "tags": tags, "botpose": bp, "tag_ms": tag_ms,
                            "limelight": self.limelight(dets[k], tags, t_inf / len(frames) + tag_ms)})
        return results, t_inf, (time.perf_counter() - t0) * 1000


def serve(brain, port, host="127.0.0.1"):
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind((host, port)); s.listen(1)
    print(f"camera brain listening on {host}:{port}", flush=True)
    while True:
        c, _ = s.accept(); c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        print("client connected", flush=True)
        last_check = time.time()
        try:
            while True:
                n = struct.unpack(">I", recv_exact(c, 4))[0]
                if time.time() - last_check > 30:
                    last_check = time.time()
                    brain.maybe_reload()
                head = json.loads(recv_exact(c, n))
                if head.get("hello"):
                    brain.set_tags(head["tags"]); c.sendall(b'{"ok":true}\n'); continue
                cams = head["cams"]
                raw = recv_exact(c, len(cams) * W * H * 3)
                frames = [np.frombuffer(raw, np.uint8, W * H * 3, k * W * H * 3).reshape(H, W, 3) for k in range(len(cams))]
                res, t_inf, t_all = brain.process(frames, cams)
                c.sendall((json.dumps({"results": res, "t": head.get("t", 0), "seq": head.get("seq", 0), "infer_ms": t_inf, "ms": t_all}) + "\n").encode())
        except (ConnectionError, struct.error):
            print("client left", flush=True)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default=""); ap.add_argument("--port", type=int, default=9300); ap.add_argument("--threads", type=int, default=4)
    ap.add_argument("--thr", type=float, default=0.3)
    a = ap.parse_args()
    serve(Brain(a.model, a.threads, a.thr), a.port)
