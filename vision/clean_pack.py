"""python clean_pack.py SRC_PACK DST_PACK: copies a packed training set WITHOUT the blank frames (a hidden Godot window that
does not render gives frames with no picture but full labels: they teach the detector that objects are invisible)."""
import sys, os, json, numpy as np
src, dst = sys.argv[1], sys.argv[2]
x = np.load(os.path.join(src, "frames.npy"), mmap_mode="r")
lab = json.load(open(os.path.join(src, "labels.json")))
keep = [i for i in range(len(x)) if np.asarray(x[i])[::4, ::4].astype(np.float32).std() >= 6.0]
print(f"{len(keep)} of {len(x)} frames have a picture")
os.makedirs(dst, exist_ok=True)
out = np.lib.format.open_memmap(os.path.join(dst, "frames.npy"), mode="w+", dtype=x.dtype, shape=(len(keep),) + x.shape[1:])
for k, i in enumerate(keep):
    out[k] = x[i]
out.flush()
json.dump([lab[i] for i in keep], open(os.path.join(dst, "labels.json"), "w"))
print("written", dst)
