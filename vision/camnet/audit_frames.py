"""How many packed training frames are (almost) black although they have labels?  python -m camnet.audit_frames DATA_DIR"""
import sys, numpy as np
from .data import Frames
ds = Frames(sys.argv[1])
n = len(ds)
black = []; lab_black = 0; nobj_black = 0; nobj_all = 0
for k in range(n):
    i = ds.idx[k]
    a = np.asarray(ds.x[i])[::4, ::4].astype(np.float32)
    m = 0.0 if a.std() < 6.0 else 99.0     # a frame with almost no contrast shows nothing (wall / void)
    no = len(ds.lab[i]["objects"]); nobj_all += no
    if m < 1.0:
        black.append(k); nobj_black += no
        lab_black += no > 0
print(f"frames {n}: {len(black)} almost black ({100*len(black)/n:.1f}%), of them {lab_black} with labels; objects in black frames {nobj_black} of {nobj_all} ({100*nobj_black/max(nobj_all,1):.1f}%)")
np.save("black_idx.npy", np.array(black))
