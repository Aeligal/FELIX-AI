"""The laboratory's report: one self-contained HTML file with tables and SVG graphs (no libraries, works offline).
   python3 lab.py report NAME"""
import html, json, math
from pathlib import Path

import lab

LIGHT = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647"]
DARK = ["#338ced", "#e76624", "#00a888", "#d28e05", "#e24d8b", "#0aac23", "#9887ef", "#eb6263"]
CSS = """
body{margin:0;background:var(--bg);color:var(--tx);font:15px/1.45 -apple-system,Segoe UI,Roboto,sans-serif}
.viz-root{--bg:#fff;--tx:#191919;--tx2:#666;--grid:#e6e6e6;--axis:#bdbdbd;%s max-width:980px;margin:0 auto;padding:24px;color:var(--tx);background:var(--bg)}
@media (prefers-color-scheme:dark){.viz-root{--bg:#191919;--tx:#efefef;--tx2:#9c9c9c;--grid:#2e2e2e;--axis:#555;%s}body{background:#191919}}
h1{font-size:24px;margin:0 0 4px}h2{font-size:18px;margin:36px 0 4px}p{margin:6px 0}.sub{color:var(--tx2)}
table{border-collapse:collapse;margin:10px 0;font-size:14px}th,td{padding:5px 10px;border-bottom:1px solid var(--grid);text-align:right}
th:first-child,td:first-child,th:nth-child(2),td:nth-child(2){text-align:left}th{color:var(--tx2);font-weight:600}
.legend{display:flex;flex-wrap:wrap;gap:6px 18px;margin:8px 0;font-size:14px}.key{display:inline-block;width:14px;height:3px;border-radius:2px;vertical-align:middle;margin-right:6px}
.grid{display:flex;flex-wrap:wrap;gap:8px 20px}svg{display:block;max-width:100%%;height:auto}svg text{fill:var(--tx2);font-size:12px}svg .name{fill:var(--tx);font-size:13px}
.better{font-weight:600}.flag{border-left:4px solid var(--tx);padding:6px 12px;margin:8px 0}code{font-size:13px}
""" % ("".join("--s%d:%s;" % (i + 1, c) for i, c in enumerate(LIGHT)), "".join("--s%d:%s;" % (i + 1, c) for i, c in enumerate(DARK)))

esc = html.escape


def fmt(x, signed=False, pct=False):
    if x is None:
        return "–"
    if pct:
        return "%.0f%%" % (100 * x)
    return ("%+.1f" if signed else "%.1f") % x


def ticks(lo, hi, n=5):
    if hi <= lo:
        lo, hi = lo - 1, hi + 1
    raw = (hi - lo) / n
    mag = 10 ** math.floor(math.log10(raw))
    step = next(m * mag for m in (1, 2, 5, 10) if m * mag >= raw)
    start = math.floor(lo / step) * step
    out = []
    while start <= hi + step * 0.999:
        out.append(round(start, 10))
        start += step
    return out


def color(i):
    return "var(--s%d)" % (i % 8 + 1)


def line_chart(series, y_label, ref=None, ref_label="", pct=False, w=720, h=300, labels=True):
    """series: [{name, i (colour slot), pts [(x, y)], band [(x, lo, hi)] or None, thin}]. One y axis."""
    pts = [p for s in series for p in s["pts"]]
    if not pts:
        return "<p class=sub>No progress checks yet.</p>"
    ys = [p[1] for p in pts] + [v for s in series for b in (s.get("band") or []) for v in b[1:]] + ([ref] if ref is not None else [])
    xs = [p[0] for p in pts]
    yt = ticks(min(ys), max(ys))
    x0, x1 = min(xs), max(xs) if max(xs) > min(xs) else min(xs) + 1
    L, R, T, B = 52, 118 if labels else 12, 12, 36
    X = lambda x: L + (x - x0) / (x1 - x0) * (w - L - R)
    Y = lambda y: T + (yt[-1] - y) / (yt[-1] - yt[0]) * (h - T - B)
    tv = (lambda v: "%.0f%%" % (100 * v)) if pct else (lambda v: "%g" % v)
    o = ['<svg viewBox="0 0 %d %d" width="%d" role="img" aria-label="%s">' % (w, h, w, esc(y_label))]
    for t in yt:
        o.append('<line x1="%d" x2="%d" y1="%.1f" y2="%.1f" stroke="var(--grid)"/><text x="%d" y="%.1f" text-anchor="end">%s</text>'
                 % (L, w - R, Y(t), Y(t), L - 6, Y(t) + 4, tv(t)))
    for t in sorted(set(xs)):
        if len(set(xs)) <= 12 or t in (x0, x1) or sorted(set(xs)).index(t) % max(1, len(set(xs)) // 8) == 0:
            o.append('<text x="%.1f" y="%d" text-anchor="middle">%g</text>' % (X(t), h - B + 16, t))
    o.append('<text x="%.1f" y="%d" text-anchor="middle">generation</text>' % ((L + w - R) / 2, h - 4))
    if ref is not None:
        o.append('<line x1="%d" x2="%d" y1="%.1f" y2="%.1f" stroke="var(--axis)" stroke-dasharray="4 4"/><text x="%d" y="%.1f">%s</text>'
                 % (L, w - R, Y(ref), Y(ref), L + 4, Y(ref) - 5, esc(ref_label)))
    for s in series:
        if s.get("band") and len(s["band"]) > 1:
            up = " ".join("%.1f,%.1f" % (X(x), Y(hi)) for x, lo, hi in s["band"])
            dn = " ".join("%.1f,%.1f" % (X(x), Y(lo)) for x, lo, hi in reversed(s["band"]))
            o.append('<polygon points="%s %s" fill="%s" opacity="0.14"/>' % (up, dn, color(s["i"])))
    ends = []
    for s in series:
        c, thin = color(s["i"]), s.get("thin")
        o.append('<polyline fill="none" stroke="%s" stroke-width="%s" stroke-linejoin="round" stroke-linecap="round" opacity="%s" points="%s"/>'
                 % (c, 1 if thin else 2, 0.55 if thin else 1, " ".join("%.1f,%.1f" % (X(x), Y(y)) for x, y in s["pts"])))
        for x, y in s["pts"]:
            if not thin:
                o.append('<circle cx="%.1f" cy="%.1f" r="4" fill="%s" stroke="var(--bg)" stroke-width="2"/>' % (X(x), Y(y), c))
            o.append('<circle cx="%.1f" cy="%.1f" r="10" fill="transparent"><title>%s, generation %g: %s</title></circle>'
                     % (X(x), Y(y), esc(s["name"]), x, tv(y) if pct else fmt(y, True)))
        if labels and not thin:
            ends.append([Y(s["pts"][-1][1]), s["name"]])
    ends.sort()
    for k in range(1, len(ends)):                       # end labels never overlap
        ends[k][0] = max(ends[k][0], ends[k - 1][0] + 15)
    for y, name in ends:
        o.append('<text class="name" x="%d" y="%.1f">%s</text>' % (w - R + 8, y + 4, esc(name[:16])))
    return "".join(o) + "</svg>"


def interval_chart(rows, x_label, ref=None, pct=False, w=720):
    """rows: [(name, colour slot, mean, (lo, hi) or None)]: a dot per arm with its 95% interval."""
    rows = [r for r in rows if r[2] is not None]
    if not rows:
        return "<p class=sub>No results yet.</p>"
    vals = [v for r in rows for v in ([r[2]] + list(r[3] or []))] + ([ref] if ref is not None else [])
    xt = ticks(min(vals), max(vals))
    L, R, T, row_h = 150, 150, 8, 30
    h = T + row_h * len(rows) + 40
    X = lambda v: L + (v - xt[0]) / (xt[-1] - xt[0]) * (w - L - R)
    tv = (lambda v: "%.0f%%" % (100 * v)) if pct else (lambda v: "%g" % v)
    o = ['<svg viewBox="0 0 %d %d" width="%d" role="img" aria-label="%s">' % (w, h, w, esc(x_label))]
    for t in xt:
        o.append('<line x1="%.1f" x2="%.1f" y1="%d" y2="%d" stroke="var(--grid)"/><text x="%.1f" y="%d" text-anchor="middle">%s</text>'
                 % (X(t), X(t), T, h - 34, X(t), h - 20, tv(t)))
    if ref is not None:
        o.append('<line x1="%.1f" x2="%.1f" y1="%d" y2="%d" stroke="var(--axis)" stroke-dasharray="4 4"/>' % (X(ref), X(ref), T, h - 34))
    o.append('<text x="%.1f" y="%d" text-anchor="middle">%s</text>' % ((L + w - R) / 2, h - 4, esc(x_label)))
    for k, (name, i, mean, ci) in enumerate(rows):
        y = T + row_h * k + row_h / 2
        label = (tv(mean) if pct else fmt(mean, True)) + ("  (%s to %s)" % ((tv(ci[0]), tv(ci[1])) if pct else (fmt(ci[0], True), fmt(ci[1], True))) if ci else "  (1 run)")
        o.append('<text class="name" x="%d" y="%.1f" text-anchor="end">%s</text>' % (L - 10, y + 4, esc(name[:20])))
        if ci:
            o.append('<line x1="%.1f" x2="%.1f" y1="%.1f" y2="%.1f" stroke="%s" stroke-width="2" stroke-linecap="round"/>' % (X(ci[0]), X(ci[1]), y, y, color(i)))
        o.append('<circle cx="%.1f" cy="%.1f" r="5" fill="%s" stroke="var(--bg)" stroke-width="2"/>' % (X(mean), y, color(i)))
        o.append('<text x="%d" y="%.1f">%s</text>' % (w - R + 8, y + 4, esc(label)))
        o.append('<rect x="0" y="%.1f" width="%d" height="%d" fill="transparent"><title>%s: %s</title></rect>' % (y - row_h / 2, w, row_h, esc(name), esc(label)))
    return "".join(o) + "</svg>"


def table(head, rows):
    return "<table><tr>%s</tr>%s</table>" % ("".join("<th>%s</th>" % esc(h) for h in head),
                                              "".join("<tr>%s</tr>" % "".join("<td>%s</td>" % c for c in r) for r in rows))


def build(exp_dir):
    exp_dir = Path(exp_dir)
    a = lab.analyse(exp_dir)
    names = list(a["config"]["arms"])
    slot = {n: i for i, n in enumerate(names)}          # colour follows the arm, whatever is shown
    base = a["baseline"]
    k = a["final_checks"]
    o = ["<!doctype html><meta charset=utf-8><title>%s - F.E.L.I.X. experiment</title><style>%s</style><div class=viz-root>" % (esc(a["name"]), CSS),
         "<h1>Experiment: %s</h1><p>%s</p>" % (esc(a["name"]), esc(a["question"])),
         "<p class=sub>Baseline arm: <b>%s</b>. Seeds: %s. A run's final value = the mean of its last %d progress checks. "
         "Intervals are 95%%. Method: felix/lab/README.md.</p>" % (esc(base), ", ".join(map(str, a["seeds"])), k)]
    legend = "<div class=legend>%s</div>" % "".join('<span><span class=key style="background:%s"></span>%s%s</span>'
                                                    % (color(slot[n]), esc(n), " (baseline)" if n == base else "") for n in names)

    o.append("<h2>Result against the baseline</h2><p class=sub>Each arm minus <b>%s</b>, paired by seed (same seed = same starting model, "
             "same match seeds). \"better\" / \"worse\" only when the 95%% interval excludes 0.</p>" % esc(base))
    rows = []
    for n in names:
        if n == base:
            continue
        for metric in ("champion_margin", "scripted_margin", "champion_win", "scripted_win"):
            c = a["comparisons"][n][metric]
            pct = metric.endswith("win")
            d = (lambda v: "–" if v is None else "%+.0f pts" % (100 * v)) if pct else (lambda v: fmt(v, True))
            rows.append([esc(n), esc(lab.METRICS[metric]), d(c["mean_diff"]), d(c["median_diff"]),
                         "%s to %s" % (d(c["ci"][0]), d(c["ci"][1])) if c["ci"] else "–",
                         "–" if c["p"] is None else "%.3f" % c["p"], "–" if c.get("p_holm") is None else "%.3f" % c["p_holm"], str(c["n"]),
                         '<span class="%s">%s</span>' % ("better" if c["verdict"] != "no clear difference" else "", esc(c["verdict"]))])
    o.append(table(["arm", "measure", "mean difference", "median", "95% interval", "p (sign flip)", "p (Holm)", "seeds", "verdict"], rows))

    if a["regressions"]:
        o.append("<h2>Regressions found</h2>" + "".join("<div class=flag>&#9888; %s</div>" % esc(r["text"]) for r in a["regressions"]))
    else:
        o.append("<h2>Regressions</h2><p>None found (no arm clearly worse than the baseline, no run that fell below its own earlier level).</p>")

    for metric, title, ref, ref_label in (
            ("champion_margin", "Improvement relative to the October champion", 0, "level with the October champion"),
            ("scripted_margin", "Performance against the scripted teams", None, "")):
        o.append("<h2>%s, over generations</h2><p class=sub>Line: mean of the seeds. Band: lowest to highest seed. Points per match, "
                 "F.E.L.I.X. minus opponent.</p>%s" % (title, legend))
        series = []
        for n in names:
            cv = a["arms"][n]["curves"][metric]
            if cv:
                series.append({"name": n, "i": slot[n], "pts": [(c["generation"], c["mean"]) for c in cv],
                               "band": [(c["generation"], c["min"], c["max"]) for c in cv] if a["arms"][n]["n"] > 1 else None})
        o.append(line_chart(series, title, ref, ref_label))

    o.append("<h2>Variance between independent runs</h2><p class=sub>Every seed of every arm, margin against the October champion. "
             "Thin lines: single seeds. Thick line: their mean. Same vertical scale in every panel.</p><div class=grid>")
    allv = [v for n in names for pts in a["arms"][n]["runs"]["champion_margin"].values() for _, v in pts]
    for n in names:
        runs = a["arms"][n]["runs"]["champion_margin"]
        series = [{"name": "%s seed %s" % (n, s), "i": slot[n], "pts": [tuple(p) for p in pts], "thin": True} for s, pts in runs.items()]
        cv = a["arms"][n]["curves"]["champion_margin"]
        if cv:
            series.append({"name": n + " mean", "i": slot[n], "pts": [(c["generation"], c["mean"]) for c in cv]})
            # invisible anchors keep the scale equal across panels
            series.append({"name": "", "i": slot[n], "pts": [], "band": [(cv[0]["generation"], min(allv), max(allv))] * 2})
        sd = a["arms"][n]["metrics"]["champion_margin"]["sd"]
        o.append("<div><p><span class=key style=\"background:%s\"></span><b>%s</b> <span class=sub>%d seeds, final SD %s</span></p>%s</div>"
                 % (color(slot[n]), esc(n), a["arms"][n]["n"], fmt(sd), line_chart(series, n, 0, "", w=460, h=220, labels=False)))
    o.append("</div>")

    o.append("<h2>Performance against each opponent type</h2><p class=sub>Final value of each arm (mean of its seeds) with the 95% interval of that mean.</p>")
    for metric, ref in (("champion_margin", 0), ("scripted_margin", None), ("champion_win", 0.5), ("scripted_win", 0.5)):
        rows = [(n, slot[n], a["arms"][n]["metrics"][metric]["mean"], a["arms"][n]["metrics"][metric]["ci"]) for n in names]
        o.append("<p><b>%s</b></p>%s" % (esc(lab.METRICS[metric].capitalize()), interval_chart(rows, lab.METRICS[metric], ref, pct=metric.endswith("win"))))

    o.append("<h2>Every arm in numbers</h2>")
    rows = []
    for n in names:
        for metric in lab.METRICS:
            s = a["arms"][n]["metrics"][metric]
            pct = metric.endswith("win")
            f = lambda v: fmt(v, pct=True) if pct else fmt(v, True)
            rows.append([esc(n), esc(lab.METRICS[metric]), f(s["mean"]), f(s["median"]),
                         "–" if s["sd"] is None else ("%.0f pts" % (100 * s["sd"]) if pct else fmt(s["sd"])),
                         "%s to %s" % (f(s["ci"][0]), f(s["ci"][1])) if s["ci"] else "–", str(s["n"])])
    o.append(table(["arm", "measure", "mean", "median", "SD between seeds", "95% interval", "seeds"], rows))
    rows = []
    for n in names:
        for who, label in (("champion", "October champion"), ("scripted", "scripted teams")):
            wp = a["arms"][n]["win_pooled"][who]
            rows.append([esc(n), label, fmt(wp["rate"], pct=True), "%s to %s" % (fmt(wp["wilson"][0], pct=True), fmt(wp["wilson"][1], pct=True)) if wp["wilson"] else "–",
                         "%d" % wp["matches"]])
    o.append("<p class=sub>Win rates over all matches of the last %d checks of all seeds (Wilson interval; matches of one model are not fully "
             "independent, so read it as a lower bound of the uncertainty).</p>" % k)
    o.append(table(["arm", "opponent", "win rate", "95% interval", "matches"], rows))

    o.append("<h2>Record of every run</h2>")
    rows = []
    for n in names:
        for s in a["seeds"]:
            r = lab._record(exp_dir / n / ("seed_%d" % s))
            if not r:
                rows.append([esc(n), str(s), "not run", "", "", "", "", "", ""])
                continue
            ck = (r.get("checkpoints") or {}).get("champion", {})
            rows.append([esc(n), str(s), esc(r["status"]), "<code>%s</code>" % esc((r["git_commit"] or "")[:10]) + (" +changes" if r.get("git_dirty") else ""),
                         "<code>%s</code>" % esc((r["code_sha256"] or "")[:10]), esc(r.get("network") or ""), str(r["matches_per_check"]),
                         "<code>%s</code>" % esc((ck.get("sha256") or "")[:10]), esc(r.get("finished", ""))])
    o.append(table(["arm", "seed", "status", "git commit", "code hash", "network", "matches per check", "champion file hash", "finished"], rows))
    o.append("<p class=sub>Full records (settings, command, opponents, results, checkpoint paths): <code>record.json</code> in each run folder; "
             "all statistics: <code>summary.json</code>. Settings of the arms:</p><pre style=\"font-size:12px;overflow:auto\">%s</pre></div>"
             % esc(json.dumps({n: {x: v for x, v in arm.items() if x not in ("init", "opponent")} for n, arm in a["config"]["arms"].items()}, indent=1)))
    out = "".join(o)
    (exp_dir / "report.html").write_text(out)
    return out
