"""Pull 2026 match results from The Blue Alliance into realism/data/ (key in ~/robot-ai/.tba_key; re-run to refresh)."""
import json, os, sys, urllib.request
ROOT = os.path.dirname(os.path.abspath(__file__))
KEY = open(os.path.join(ROOT, "..", ".tba_key")).read().strip()
YEAR = sys.argv[1] if len(sys.argv) > 1 else "2026"

def get(path):
    req = urllib.request.Request("https://www.thebluealliance.com/api/v3" + path, headers={"X-TBA-Auth-Key": KEY, "User-Agent": "felix-realism/1.0"})
    return json.load(urllib.request.urlopen(req, timeout=60))

events = get(f"/events/{YEAR}/simple")
out = os.path.join(ROOT, "data", f"matches_{YEAR}.jsonl")
n = 0
with open(out, "w") as f:
    for e in events:
        try:
            ms = get(f"/event/{e['key']}/matches")
        except Exception as ex:
            print("skip", e["key"], ex); continue
        for m in ms:
            if m.get("alliances", {}).get("red", {}).get("score", -1) < 0:
                continue
            f.write(json.dumps({"event": e["key"], "etype": e["event_type"], "level": m["comp_level"],
                                "red": m["alliances"]["red"], "blue": m["alliances"]["blue"],
                                "bd": m.get("score_breakdown")}) + "\n")
            n += 1
    print(len(events), "events", n, "matches ->", out)
