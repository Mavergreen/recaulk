#!/usr/bin/env python3
# platform: host-agnostic -- python3 and its standard library; no network
# spec: electron/content/grammar.md "The inventory" -- the inventory is the union of the APIs in electron-api.json over
#       the releases electron-api.pins names, with what those files lack or get wrong in supplement.json
"""usage: generate-inventory.py --inputs DIR --out DIR [--pins FILE] [--supplement FILE]

DIR/<version>.json is that release's electron-api.json (electron/content/fetch-electron-api.sh). Each must match its pin.
Writes inventory.json, aliases.json and preference-names.json into --out. The same inputs give the same bytes.
"""
import argparse
import hashlib
import json
import os
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import contentlib as c  # noqa: E402

API_LISTS = {"methods": ".", "properties": ".", "staticMethods": ".", "staticProperties": ".",
             "instanceMethods": "#", "instanceProperties": "#"}
EVENT_LISTS = ("events", "instanceEvents", "domEvents")
HERE = os.path.dirname(os.path.abspath(__file__))


def fail(msg):
    raise c.ContentError(msg)


def types(t):
    """(type name, via) for each type a value can have; via is how to get from the value to one of that type."""
    if isinstance(t, str):
        yield t, []
    elif isinstance(t, dict):
        kind = t.get("type")
        if isinstance(kind, list):
            for k in kind:
                yield from types(k)
        elif kind == "Promise":
            for k in t.get("innerTypes") or []:
                for name, via in types(k):
                    yield name, ["await"] + via
        elif isinstance(kind, str):
            yield kind, ["each"] if t.get("collection") else []


class Release:
    """One release's owners: {name: (kind, extends, contexts, {(separator, member)}, {event}, {alias})}."""

    def __init__(self, version, doc, supplement):
        self.version, self.sup, self.owners, self.returns, self.preferences = version, supplement, {}, [], []
        for x in doc:
            if x["type"] == "Structure":
                # spec: grammar.md "What has no id" -- a structure is the shape of a value, part of what takes or gives it
                if x["name"] == "WebPreferences":
                    self.preferences = [p["name"] for p in x["properties"]]
                continue
            if x["type"] not in ("Module", "Class", "Element"):
                fail("%s: %s has the unknown type %s" % (version, x["name"], x["type"]))
            self.add(x)
        # spec: electron v7.0.0 docs/api/app.md "Process: Main" -- electron-api.json flags every owner of v7.0.0 to v9.4.4
        #       main and renderer; ipcRenderer in the main process shows a release whose flags say nothing
        self.sound = "main" not in self.owners.get("ipcRenderer", {"contexts": []})["contexts"]

    def add(self, x):
        name = self.sup["owner_names"].get(x["name"], x["name"])
        process = x["process"]
        contexts = set()
        if process.get("main"):
            contexts.add("main")
        if process.get("renderer"):
            contexts.update(("preload", "renderer"))
        if process.get("utility"):
            contexts.add("utility")
        o = self.owner(name, contexts, x.get("extends"))
        for key, value in x.items():
            if not isinstance(value, list) or key == "exportedClasses":
                continue
            # spec: electron v4.0.0 docs/api/webview-tag.md "Tag Attributes" -- each is also a DOM attribute's name
            sep = "#" if x["type"] == "Element" else API_LISTS.get(key)
            if key in EVENT_LISTS:
                o["events"].update(e["name"] for e in value)
            elif sep:
                for m in value:
                    self.member(o, name, sep, m, "ethod" in key)
            else:
                fail("%s: %s has the unknown list %s" % (self.version, name, key))
        if name == "BrowserWindow" and not self.preferences:
            for p in (x.get("constructorMethod") or {"parameters": []})["parameters"][:1]:
                for q in p.get("properties") or []:
                    if q["name"] == "webPreferences":
                        self.preferences = [r["name"] for r in q.get("properties") or []]

    def owner(self, name, contexts, extends=None):
        return self.owners.setdefault(name, {"contexts": set(contexts), "extends": extends, "members": set(),
                                             "events": set()})

    def member(self, o, owner, sep, m, call):
        member = re.sub(r"\(\)\Z", "", m["name"])
        path = owner + sep + member
        if not re.match(r"(?:%s)\Z" % c.MEMBER, member):
            fail("%s: %s has a member named %r" % (self.version, owner, m["name"]))
        nested = self.sup["nested"].get(path)
        for fix in self.sup["members"]:
            if fix["path"] == path and fix.get("to"):
                member = fix["to"]
        o["members"].add((sep, member))
        if m.get("type") == "Class":
            # spec: electron-api.json v4.0.0 to v6 -- TouchBar's item classes are written inside its static properties
            self.add(m)
            self.returns.append((path, m["name"], ["class"]))
            return
        # spec: electron-api.json v4.0.0 to v6 -- app.dock and app.commandLine are objects with their methods inside
        inner = [p for p in m.get("properties") or [] if p.get("type") == "Function"] if m.get("type") == "Object" else []
        if inner and not nested:
            fail("%s: %s has methods of its own, and supplement.json's nested does not name its class" % (
                self.version, path))
        if inner:
            d = self.owner(nested["to"], o["contexts"])
            d["members"].update(("#", p["name"]) for p in inner)
            self.returns.append((path, nested["to"], ["property"]))
        for name, via in types(m.get("returns") if call else {k: m.get(k) for k in ("type", "collection", "innerTypes")}):
            if name.startswith("typeof "):
                self.returns.append((path, name[7:], ["class"]))
            else:
                self.returns.append((path, name, ["call" if call else "property"] + via))


def ranges(present, releases):
    """The ranges of RELEASES, in order, where PRESENT holds; each ends at the first release it does not match."""
    out = []
    for v in releases:
        if v in present:
            if not out or out[-1][1] is not None:
                out.append([v, None])
        elif out and out[-1][1] is None:
            out[-1][1] = v
    return out


def merge(a, b):
    """The union of two lists of ranges."""
    out = []
    for lo, hi in sorted(a + b, key=lambda r: c.version_key(r[0])):
        if out and (out[-1][1] is None or c.version_key(lo) <= c.version_key(out[-1][1])):
            if out[-1][1] is not None and (hi is None or c.version_key(hi) > c.version_key(out[-1][1])):
                out[-1][1] = hi
        else:
            out.append([lo, hi])
    return out


def build(docs, sup):
    releases = [v for v, _ in docs]
    rel = [Release(v, d, sup) for v, d in docs]
    sound = [r for r in rel if r.sound]

    def contexts(r, name):
        """spec: Release.sound -- an unsound release takes the flags of the next sound one, or else the last before it."""
        if r.sound:
            return r.owners[name]["contexts"]
        after = [s for s in sound if name in s.owners and c.version_key(s.version) > c.version_key(r.version)]
        before = [s for s in sound if name in s.owners and c.version_key(s.version) < c.version_key(r.version)]
        if not after and not before:
            fail("no release says which process %s is in" % name)
        return (after[:1] or before[-1:])[0].owners[name]["contexts"]

    part = {(n, a["context"]): set(a["members"]) for n, f in sup["contexts"].items() for a in f.get("add", []) if "members" in a}
    where = {}  # {owner: {context: set of releases}}
    extends = {}
    for r in rel:
        for name, o in r.owners.items():
            fix = sup["contexts"].get(name, {})
            for x in fix.get("only") or contexts(r, name):
                where.setdefault(name, {}).setdefault(x, set()).add(r.version)
            for more in fix.get("add", []):
                if c.in_ranges(more["electron"], r.version):
                    lost = set(more.get("members", [])) - {m for s in rel if name in s.owners for _, m in s.owners[name]["members"]}
                    if lost:
                        fail("supplement.json gives %s members it lacks: %s" % (name, sorted(lost)))
                    where[name].setdefault(more["context"], set()).add(r.version)
            if o["extends"]:
                extends[name] = o["extends"]
    for name in where:
        if not where[name]:
            fail("%s is in no process" % name)
    names = set(where)
    for m in sup["modules"]:
        where.setdefault(m["name"], {})
        for x in m["contexts"]:
            where[m["name"]].setdefault(x, set())

    at = {}
    only = {f["path"]: f["contexts"] for f in sup["members"] if f.get("contexts")}
    ctx = {name: sorted(where[name]) for name in where}

    def put(body, name, version_set_of, allowed=None):
        for x in allowed or ctx[name]:
            member = c.parse_id(body).name
            if member and (name, x) in part and member not in part[name, x]:
                continue
            got = ranges(version_set_of(x), releases)
            if got:
                ident = body + ("@" + x if len(ctx[name]) > 1 else "")
                at[ident] = merge(at.get(ident, []), got)

    seen = {}
    for r in rel:
        for name, o in r.owners.items():
            seen.setdefault("api:" + name, (name, set()))[1].add(r.version)
            for sep, m in o["members"]:
                seen.setdefault("api:%s%s%s" % (name, sep, m), (name, set()))[1].add(r.version)
            for e in o["events"]:
                sep = "#" if name[0].isupper() else "."
                seen.setdefault("event:%s%s%s" % (name, sep, e), (name, set()))[1].add(r.version)
    for body, (name, have) in seen.items():
        put(body, name, lambda x: have & where[name][x], only.get(body[4:]))
    for m in sup["modules"]:
        for x in m["contexts"]:
            ident = "api:" + m["name"] + ("@" + x if len(ctx[m["name"]]) > 1 else "")
            at[ident] = merge(at.get(ident, []), m["electron"])
    for cap in sup["caps"]:
        for x in cap["contexts"] or [None]:
            at["cap:" + cap["name"] + ("@" + x if x else "")] = cap["electron"]

    # spec: grammar.md "Contexts" -- C = 0 writes no context for an owner that is in one process only
    owners = [{"bare_context": ctx[n][0] if len(ctx[n]) == 1 else None, "contexts": ctx[n], "extends": extends[n] if extends.get(n) in where else None,
               "kind": "class" if n[0].isupper() else "module", "name": n} for n in sorted(where)]
    alias = {}
    for r in rel:
        for path, name, via in r.returns:
            name = sup["type_names"].get(name, name)
            if name not in names:
                continue
            for fix in sup["members"]:
                if fix["path"] == path and fix.get("to"):
                    fail("%s is renamed, and has an alias" % path)
            if alias.setdefault(path, (name, via)) != (name, via):
                fail("%s: %s gives %s by %s, and in an earlier release %s by %s" % ((r.version, path, name, via) + alias[path]))
    prefs = {}
    for r in rel:
        for p in r.preferences:
            prefs.setdefault(p, set()).add(r.version)
    return ([{"electron": at[i], "failure": "error", "id": i, "status": "unverified", "tests": []} for i in sorted(at)],
            owners, releases,
            [{"from": f, "to": alias[f][0], "via": alias[f][1]} for f in sorted(alias)],
            [{"electron": ranges(prefs[p], releases), "name": p} for p in sorted(prefs)])


def main():
    ap = argparse.ArgumentParser(usage=__doc__)
    ap.add_argument("--inputs", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--pins", default=os.path.join(HERE, "electron-api.pins"))
    ap.add_argument("--supplement", default=os.path.join(HERE, "supplement.json"))
    a = ap.parse_args()
    with open(a.pins, "rb") as f:
        pins = f.read()
    with open(a.supplement, "rb") as f:
        supplement = f.read()
    docs = []
    for line in pins.decode("ascii").splitlines():
        if not line or line.startswith("#"):
            continue
        version, sha = line.split()
        path = os.path.join(a.inputs, version + ".json")
        with open(path, "rb") as f:
            data = f.read()
        if hashlib.sha256(data).hexdigest() != sha:
            fail("%s is not the electron-api.json %s pins" % (path, os.path.basename(a.pins)))
        docs.append((version, json.loads(data.decode("utf-8"))))
    if [v for v, _ in docs] != sorted({v for v, _ in docs}, key=c.version_key) or not docs:
        fail("the pins are not in version order, or name a release twice")
    entries, owners, releases, aliases, prefs = build(docs, json.loads(supplement.decode("utf-8")))
    inventory = {"content": 0, "entries": entries, "interface": 1, "owners": owners, "releases": releases, "sources": {
        "electron-api.pins": hashlib.sha256(pins).hexdigest(),
        "supplement.json": hashlib.sha256(supplement).hexdigest()}}
    alias = {"aliases": aliases, "content": 0, "interface": 1}
    c.validate_inventory(inventory, alias)
    for name, value in (("inventory.json", inventory), ("aliases.json", alias), ("preference-names.json", prefs)):
        with open(os.path.join(a.out, name), "wb") as f:
            f.write(c.canonical(value))
    print("generate-inventory: %d entries, %d owners, %d aliases, %d preferences, from %d releases, %s to %s" % (
        len(entries), len(owners), len(aliases), len(prefs), len(releases), releases[0], releases[-1]))


if __name__ == "__main__":
    try:
        main()
    except (c.ContentError, OSError) as e:
        sys.exit("generate-inventory: %s" % e)
