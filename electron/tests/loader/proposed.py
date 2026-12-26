# platform: host-agnostic -- python3 and its standard library
# spec: 2026-12-25 task 5 -- the observation's schema with what the writer needs and electron-s2-schema doesn't have yet:
#       the event switches-ignored, and the failure `ignored`. When the schema has both, this changes nothing: delete it
#   usage: python3 proposed.py observation-schema.json OUT
import json
import sys

with open(sys.argv[1], "rb") as f:
    x = json.load(f)
t, missing = x["types"], []
if "switches-ignored" not in t["event"]["of"]:
    missing.append("switches-ignored")
    t["event"]["of"]["switches-ignored"] = "switches-ignored"
    t["switches-ignored"] = {"type": "object", "fields": {"count": {
        "type": "count", "required": True, "about": "How many words of the command line look like switches, and have no effect here"}}}
if "ignored" not in t["failure-word"]["of"]:
    missing.append("ignored")
    t["failure-word"]["of"] = sorted(t["failure-word"]["of"] + ["ignored"])
with open(sys.argv[2], "w") as f:
    json.dump(x, f)
if missing:
    print("PROPOSED, and not in the schema yet: " + ", ".join(missing))
