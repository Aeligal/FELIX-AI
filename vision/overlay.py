"""Draw ground-truth labels on frames to check them: overlay.py DIR OUT.png (a contact sheet of the first 12 frames)."""
import cv2, json, sys, numpy as np
d, out = sys.argv[1], sys.argv[2]
rows = [json.loads(l) for l in open(d + "/labels.jsonl")]
col = {0: (0, 255, 255), 1: (255, 120, 0), 2: (0, 0, 255)}
tiles = []
for r in rows[:int(sys.argv[3]) if len(sys.argv) > 3 else 12]:
    im = cv2.imread(f"{d}/{r['file']}")
    for o in r["objects"]:
        x0, y0, x1, y1 = map(int, o["box"]); cv2.rectangle(im, (x0, y0), (x1, y1), col[o["cls"]], 1)
        if o["cls"]:
            cv2.putText(im, f"{o['range']:.1f}m", (x0, max(y0 - 2, 8)), 0, 0.35, col[o["cls"]], 1)
    for t in r["tags"]:
        p = np.array(t["corners"], np.int32); cv2.polylines(im, [p], True, (0, 255, 0), 1); cv2.putText(im, str(t["id"]), tuple(p[0]), 0, 0.4, (0, 255, 0), 1)
    tiles.append(im)
while len(tiles) % 3: tiles.append(np.zeros_like(tiles[0]))
cv2.imwrite(out, np.vstack([np.hstack(tiles[i:i + 3]) for i in range(0, len(tiles), 3)]))
