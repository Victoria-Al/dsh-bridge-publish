#!/usr/bin/env python3
"""CLI to edit overlay-config.json. Usage: overlay-config.py key=value [key=value ...]"""
import json, os, sys
p = os.path.join(os.path.dirname(os.path.abspath(__file__)), "overlay-config.json")
cfg = json.load(open(p, encoding="utf-8")) if os.path.exists(p) else {}
for kv in sys.argv[1:]:
    if "=" not in kv:
        print("skip (no =):", kv); continue
    k, v = kv.split("=", 1)
    if k not in ("width", "anchor", "lockPosition", "style", "edgeCollapse", "collapsed"):
        print("skip (unknown key):", k); continue
    if k == "width":
        try: v = max(260, min(560, float(v)))
        except ValueError: print("skip (bad width):", v); continue
    elif k in ("lockPosition", "edgeCollapse", "collapsed"):
        v = v.lower() in ("1", "true", "yes", "on")
    elif k == "style" and v not in ("border", "transparent", "plain"):
        print("skip (bad style):", v, "(use border|transparent|plain)"); continue
    cfg[k] = v
json.dump(cfg, open(p, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
print(json.dumps(cfg, ensure_ascii=False))
