# platform: host-agnostic -- python3 and its standard library
# spec: electron/runtime-support/provisional/receipt-schema.json -- whole receipts for tests, from an app's records alone
import copy
import hashlib
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.normpath(os.path.join(HERE, "..", "..", "runtime-support", "provisional"))]
import provisional as p  # noqa: E402

c, d = p.c, p.d
SAMPLE = p.load("sample-receipt.json")
RES = "Contents/Resources/"
MAIN = RES + "app.asar/main.js"
NOBODY = {"provenance": "enforced", "value": None}


def _one_spelling(r, content, was):
    was(r, content)
    seen = {}
    for f in r["files"]["outputs"]:
        names, folded = f["path"].split("/"), p.hfsnames.fold_path(f["path"])
        for n in range(1, len(names) + 1):
            if seen.setdefault(folded[:n], names[:n]) != names[:n]:
                p._refuse("paths", "%r is spelled in two ways" % "/".join(names[:n]))


def _few_combinations(r, content, was):
    was(r, content)
    for x in r["configurations"]["creations"]:
        lists = [v["value"] for part in ("values", "handlers") for v in x[part].values() if isinstance(v["value"], list)]
        n = 1
        for v in lists:
            n *= len(v)
        if n > 4096:
            p._refuse("records", "a %s has %d combinations of values" % (x["kind"], n))


# spec: Drydock's agreement of 2026-12-26 on two rules -- in provisional.py's place until its schema has them
if not any("spelled in one way in all of files.outputs" in x["says"] for x in p.RECEIPT["rules"]):
    more = {"paths": _one_spelling, "records": _few_combinations}
    p.RULES = tuple((n, (lambda r, content, more=more[n], was=was: more(r, content, was)) if n in more else was) for n, was in p.RULES)


def record(value):
    return {"provenance": "explicit", "value": value}


def packed(receipt):
    data = c.canonical(receipt)
    return data, (hashlib.sha256(data).hexdigest() + "\n").encode("ascii")


def recordable(table, version, creation):
    """CREATION without the preferences that no receipt records at VERSION, as schema rule records has it. None of them
    decides anything, and session stays, because it is refused."""
    try:
        types = {x["name"]: x["types"] for x in d.version_row(table, version)["preferences"]}
    except c.ContentError:
        return creation
    return dict(creation, values={n: v for n, v in creation["values"].items()
                                  if n == "session" or set(types.get(n, [])) <= {"boolean", "string"}})


def whole(version, app, creations=(), table=p.CONTENT.table, content=0, cls="A1-sandboxed"):
    """A receipt with these APP-wide records and CREATIONS, each {"kind", "values"} or more, all as a receipt has them."""
    r = copy.deepcopy(SAMPLE)
    r.update(adaptations=[], content=content, exceptions=[], findings=[])
    r["requirements"].update(node=[], capabilities=[])
    r["input"]["electron"]["version"] = r["environment"]["process.versions.electron"] = version
    r["input"]["fuses"] = app["fuses"]["value"] if "fuses" in app else []
    one = {f["path"]: f for f in r["files"]["outputs"]}
    keep = ["Contents/MacOS/" + r["input"]["bundle"]["executable"], MAIN]
    files, made = {n: one[n] for n in keep}, {}
    for x in creations:
        x = dict({"class": cls, "handlers": {n: record(False) for n in c.RECORDS["handlers"]},
                  "source": {"path": MAIN, "start": 0, "end": 1}}, **recordable(table, version, x))
        if x["kind"] == "webview" and "attributes" not in x:
            try:
                x["attributes"] = {n: NOBODY for n in d.guest_attributes(table, version)}
            except c.ContentError:
                x["attributes"] = {"webpreferences": NOBODY}
        v = x["values"].get("preload")
        v = v.get("value") if isinstance(v, dict) else None
        for name in v if isinstance(v, list) else [v]:
            if isinstance(name, str) and name.split("/")[0] in p.ROOTS:
                files[RES + name] = dict(one[MAIN], path=RES + name)
        made[c.canonical(x)] = x
    r["files"] = {"load_before": [], "outputs": [files[n] for n in sorted(files)], "removed": []}
    r["configurations"] = {"app": app, "creations": [made[k] for k in sorted(made)]}
    return r
