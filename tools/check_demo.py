#!/usr/bin/env python3
"""Compare the app's self-test result with the demo shoot's true positions."""
import json, sys
truth = json.load(open(sys.argv[1])); res = json.load(open(sys.argv[2]))
got = {c["name"]: c for c in res["clips"]}
print(res["status"], "|", res["alert"])
ref = got["ZOOM0001.WAV"]; bad = 0
for n, t in truth.items():
    c = got[n]
    if t is None: ok = c["group"] == 0; what = "unsynced"
    else:
        d = (c["start"] - ref["start"]) - (t - truth["ZOOM0001.WAV"])
        ok = c["group"] == ref["group"] and abs(d) < 0.02; what = f"off by {d * 1000:+.1f} ms, {c['agreement'] * 100:.0f}% agree"
    bad += not ok; print("ok  " if ok else "FAIL", n, what)
sys.exit(bad)
