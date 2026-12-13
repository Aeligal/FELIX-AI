"""The statistics of the experiment laboratory (standard library only). The method is explained in README.md."""
import itertools, math, random, statistics

# Two-sided 95% Student t critical values, degrees of freedom 1..30.
_T95 = [12.706, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228, 2.201, 2.179, 2.160, 2.145, 2.131,
        2.120, 2.110, 2.101, 2.093, 2.086, 2.080, 2.074, 2.069, 2.064, 2.060, 2.056, 2.052, 2.048, 2.045, 2.042]


def t95(df):
    return _T95[df - 1] if df <= 30 else (2.021 if df <= 40 else 2.000 if df <= 60 else 1.980 if df <= 120 else 1.960)


def summary(xs):
    """n, mean, median, standard deviation (n - 1) and the 95% t interval of the mean (None with one value)."""
    xs = [float(x) for x in xs]
    n = len(xs)
    if n == 0:
        return {"n": 0, "mean": None, "median": None, "sd": None, "ci": None, "min": None, "max": None}
    mean = statistics.fmean(xs)
    sd = statistics.stdev(xs) if n > 1 else None
    half = t95(n - 1) * sd / math.sqrt(n) if n > 1 else None
    return {"n": n, "mean": mean, "median": statistics.median(xs), "sd": sd, "min": min(xs), "max": max(xs),
            "ci": [mean - half, mean + half] if n > 1 else None}


def paired(new, base, seed=0):
    """new[i] and base[i] come from the same random seed. The differences new - base: mean, 95% t interval, and the
    two-sided sign-flip permutation p (exact up to 12 pairs: if the arms did not differ, each difference could as
    well have had the other sign). verdict: better / worse when the interval excludes 0, else no clear difference."""
    d = [float(a) - float(b) for a, b in zip(new, base)]
    n = len(d)
    s = summary(d)
    out = {"n": n, "mean_diff": s["mean"], "median_diff": s["median"], "sd_diff": s["sd"], "ci": s["ci"], "p": None,
           "verdict": "too few runs"}
    if n < 2:
        return out
    observed = abs(sum(d))
    if n <= 12:
        signs = itertools.product((1, -1), repeat=n)
        total = 2 ** n
    else:
        rng = random.Random(seed)
        total = 20000
        signs = ([rng.choice((1, -1)) for _ in range(n)] for _ in range(total))
    hits = sum(1 for sg in signs if abs(sum(x * y for x, y in zip(sg, d))) >= observed - 1e-12)
    out["p"] = hits / total
    out["effect_size"] = s["mean"] / s["sd"] if s["sd"] else None      # mean difference in standard deviations
    lo, hi = s["ci"]
    out["verdict"] = "better" if lo > 0 else "worse" if hi < 0 else "no clear difference"
    return out


def wilson(wins, n, z=1.96):
    """95% Wilson interval of a win rate from n matches (None without matches)."""
    if n <= 0:
        return None
    p = wins / n
    mid = (p + z * z / (2 * n)) / (1 + z * z / n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return (max(0.0, mid - half), min(1.0, mid + half))


def holm(ps):
    """Holm's correction for several comparisons against the same baseline (same order as given)."""
    order = sorted(range(len(ps)), key=lambda i: ps[i])
    out, worst = [0.0] * len(ps), 0.0
    for rank, i in enumerate(order):
        worst = max(worst, min(1.0, ps[i] * (len(ps) - rank)))
        out[i] = worst
    return out


def regression(values, window=3, sigmas=2.0):
    """Did a run get worse? Compares the mean of the last `window` checks with the best mean of `window` checks in a
    row before them. The check-to-check noise comes from the differences between neighbouring checks (median
    absolute deviation, so one real fall does not hide itself). Returns None, or {drop, threshold, best, last} when
    the drop is more than `sigmas` standard errors."""
    v = [float(x) for x in values]
    if len(v) < 2 * window:
        return None
    last = statistics.fmean(v[-window:])
    best = max(statistics.fmean(v[i:i + window]) for i in range(0, len(v) - 2 * window + 1))
    diffs = [b - a for a, b in zip(v, v[1:])]
    med = statistics.median(diffs)
    noise = 1.4826 * statistics.median(abs(x - med) for x in diffs) / math.sqrt(2)
    threshold = sigmas * noise * math.sqrt(2.0 / window)
    drop = best - last
    return {"drop": drop, "threshold": threshold, "best": best, "last": last} if drop > threshold and drop > 0 else None
