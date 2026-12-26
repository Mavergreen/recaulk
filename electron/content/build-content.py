#!/usr/bin/env python3
# platform: host-agnostic -- python3 and its standard library; no network
# spec: electron/content/grammar.md "The content's files" -- I1-C0/ is written here, from src/ and the generated
#       inventory, in RFC 8785 form; the files under I1-C0/ are never edited by hand
"""usage: build-content.py [--check | --generated DIR]

--generated DIR takes inventory.json, aliases.json and preference-names.json from generate-inventory.py's --out DIR.
Without it, the committed inventory and aliases stay, and only what src/ holds is rebuilt.
--check writes nothing, and exits 1 if a committed file is not what this would write.
"""
import argparse
import hashlib
import json
import os
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import contentlib as c  # noqa: E402

SRC = os.path.join(c.HERE, "src")


def source(name):
    with open(os.path.join(SRC, name), encoding="utf-8") as f:
        return json.load(f, object_pairs_hook=c._pairs)


def main():
    ap = argparse.ArgumentParser(usage=__doc__)
    group = ap.add_mutually_exclusive_group()
    group.add_argument("--check", action="store_true")
    group.add_argument("--generated")
    a = ap.parse_args()
    out = {}
    if a.generated:
        for n in ("inventory.json", "aliases.json"):
            out[n] = c.load(n, a.generated)
        names = c.load("preference-names.json", a.generated)
    else:
        for n in ("inventory.json", "aliases.json"):
            out[n] = c.load(n)
        names = [{"electron": p["electron"], "name": p["name"]} for p in c.load("preferences.json")["preferences"]]
    head = {"content": 0, "interface": 1}
    for n in ("classes.json", "constraints.json", "requirements.json", "runtime.json", "vocabulary.json"):
        out[n] = dict(source(n), **head)
    out["defaults-table.json"] = source("defaults-table.json")
    kinds = c.fields(source("preference-classes.json"), ["constrained", "inert", "isolation"], "preference-classes.json")
    kind = {}
    for k in kinds:
        for n in c.check_set(kinds[k]):
            if kind.setdefault(n, k) != k:
                raise c.ContentError("%s is in two preference classes" % n)
    if set(kind) != {p["name"] for p in names}:
        raise c.ContentError("preference-classes.json and Electron's preferences differ: %s" % sorted(
            set(kind) ^ {p["name"] for p in names}))
    out["preferences.json"] = dict(head, preferences=[dict(p, **{"class": kind[p["name"]]}) for p in names])
    data = {n: c.canonical(v) for n, v in out.items()}
    sha = {n: hashlib.sha256(b).hexdigest() for n, b in data.items()}
    data["content.json"] = c.canonical(dict(head, files=sha, defaults_table={
        "file": "defaults-table.json", "sha256": sha["defaults-table.json"],
        "stand_in": out["defaults-table.json"]["stand_in"]}))
    stale = []
    for n in sorted(data):
        path = os.path.join(c.C0, n)
        if a.check:
            with open(path, "rb") as f:
                if f.read() != data[n]:
                    stale.append(n)
        else:
            with open(path, "wb") as f:
                f.write(data[n])
    if stale:
        raise c.ContentError("not what src/ builds: %s; run electron/content/build-content.py" % ", ".join(stale))
    c.validate_content(c.C0)


if __name__ == "__main__":
    try:
        main()
    except (c.ContentError, OSError) as e:
        sys.exit("build-content: %s" % e)
