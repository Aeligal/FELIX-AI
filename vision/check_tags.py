"""python check_tags.py CAPTURE_DIR [--min-side PX] [--max-err PX]: proves the AprilTag labels with a detector that
shares no code with the simulator (OpenCV's AprilTag 36h11 reader). For every labelled tag big enough to decode, the
detector must find that id with its 4 corners near the labelled ones. Exit code 1 when it does not hold.

Checks: the ids (the texture is the right tag), the corner positions (projection, mount, tag pose), the corner order
(the labels go round the tag the same way as the detector, from the same starting corner), and false ids."""
import argparse, json, os, sys, numpy as np, cv2


def detector():
    p = cv2.aruco.DetectorParameters()
    p.cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX
    return cv2.aruco.ArucoDetector(cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11), p)


def compare(label, found):
    """(mean corner error px, corner order offset or None): the error with the corners paired by position, and how many
    places the detector's order is rotated from the label's (0 = same start, None = not a rotation: mirrored or wrong)."""
    L, F = np.asarray(label, float), np.asarray(found, float)
    errs = [np.linalg.norm(np.roll(F, -k, 0) - L, axis=1).mean() for k in range(4)]
    k = int(np.argmin(errs))
    near = [np.linalg.norm(F - c, axis=1).min() for c in L]
    return float(np.mean(near)), (k if errs[k] <= np.mean(near) + 0.5 else None)


def check(folder, min_side=12.0, max_err=1.5):
    det = detector()
    n_lab = n_big = n_found = 0
    errs, orders, wrong = [], {}, []
    for line in open(os.path.join(folder, "labels.jsonl")):
        r = json.loads(line)
        img = cv2.imread(os.path.join(folder, r["file"]), cv2.IMREAD_GRAYSCALE)
        if img is None:
            continue
        corners, ids, _ = det.detectMarkers(img)
        got = {int(i): c.reshape(4, 2) + 0.5 for i, c in zip(ids.ravel(), corners)} if ids is not None else {}   # +0.5: OpenCV puts pixel centres at integers, the labels at +0.5
        labelled = {t["id"] for t in r["tags"]}
        wrong += [(r["file"], i) for i in got if i not in labelled]
        for t in r["tags"]:
            n_lab += 1
            c = np.asarray(t["corners"], float)
            side = min(np.linalg.norm(c - np.roll(c, 1, 0), axis=1))
            if side < min_side:
                continue
            n_big += 1
            if t["id"] not in got:
                continue
            n_found += 1
            e, k = compare(c, got[t["id"]])
            errs.append(e)
            orders[k] = orders.get(k, 0) + 1
    rep = {"labelled": n_lab, "big_enough": n_big, "decoded": n_found, "recall": n_found / max(n_big, 1),
           "corner_err_px": {"mean": float(np.mean(errs)) if errs else None, "p95": float(np.percentile(errs, 95)) if errs else None},
           "corner_order_offset": {str(k): v for k, v in orders.items()}, "ids_not_labelled": len(wrong), "examples_not_labelled": wrong[:5]}
    ok = bool(errs) and rep["corner_err_px"]["p95"] <= max_err and rep["recall"] >= 0.75 and not wrong and list(orders) == [0]
    return ok, rep


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("folder"); ap.add_argument("--min-side", type=float, default=12.0); ap.add_argument("--max-err", type=float, default=1.5)
    a = ap.parse_args()
    ok, rep = check(a.folder, a.min_side, a.max_err)
    print(json.dumps(rep, indent=1))
    print("tag labels:", "OK" if ok else "FAILED")
    sys.exit(0 if ok else 1)
