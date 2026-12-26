# platform: host-agnostic -- python3 and its standard library
# spec: 2026-12-25 task 5 -- the observation's schema with what is proposed and not agreed: the event launch-switches, and
#       the failure `ignored`. Only a test's build has them. The writer writes launch-switches once its schema has it, so
#       adding both to the schema turns them on, and this then changes nothing: delete it
#   usage: python3 proposed.py observation-schema.json OUT
import json
import sys

with open(sys.argv[1], "rb") as f:
    x = json.load(f)
t, missing = x["types"], []
if "launch-switches" not in t["event"]["of"]:
    missing.append("launch-switches")
    t["event"]["of"]["launch-switches"] = "launch-switches"
    t["launch-switches"] = {"type": "object", "fields": {
        "count": {"type": "count", "required": True,
                  "about": "How many switches the app was started with that have no effect here. If refused, only those that it was refused for"},
        "refused": {"type": "flag", "required": True, "about": "Whether the start was refused for them"}}}
if "ignored" not in t["failure-word"]["of"]:
    missing.append("ignored")
    t["failure-word"]["of"] = sorted(t["failure-word"]["of"] + ["ignored"])
with open(sys.argv[2], "w") as f:
    json.dump(x, f)
if missing:
    print("PROPOSED, and only in the tests' build: " + ", ".join(missing))
