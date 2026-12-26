# platform: host-agnostic -- python3 and its standard library
# spec: electron/runtime-support/provisional/receipt-schema.json, observation-schema.json -- the reference for their rules
#       that are for reading; the C reader is held to it. PROVISIONAL, as schemalib.py says
import hashlib
import json
import os
import posixpath
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import schemalib as s  # noqa: E402
import defaultslib as d  # noqa: E402

c = s.c
RECEIPT_PATH = "Contents/Resources/drydock-electron/receipt.json"


def load(name):
    with open(os.path.join(HERE, name), "rb") as f:
        return json.loads(f.read().decode("utf-8"), object_pairs_hook=c._pairs)


RECEIPT, OBSERVATION = [s.check_schema(load(n + "-schema.json")) for n in ("receipt", "observation")]


def _parses(parse):
    def shaped(text):
        try:
            return len(text) <= 128 and parse(text) is not None
        except c.ContentError:
            return False
    return shaped


def _never(text):
    return False


class Content:
    """FILES are a content's, by name."""

    def __init__(self, files):
        self.files = files
        self.revision = files["content.json"]["content"]
        self.table = files["defaults-table.json"]
        names = {x["name"] for x in files["preferences.json"]["preferences"]} - {"session"}
        attributes = {a["name"] for v in self.table["versions"] for a in v["webview"]["attributes"]} | {"webpreferences"}
        self.known = s.Known({
            "app-record": set(files["constraints.json"]["app"]), "attribute": attributes, "capability": set(),
            "class": {x["id"] for x in files["classes.json"]["classes"]}, "creation": set(files["constraints.json"]["creations"]),
            "fuse": set(c.FUSES) | set(c.LATER_FUSES), "inventory-id": {e["id"] for e in files["inventory.json"]["entries"]},
            "preference": names, "vocabulary": set()}, {
            "app-record": _never, "attribute": _parses(lambda t: re.fullmatch("[a-z]+", t)), "capability": _never,
            "class": _parses(c.parse_class_id), "creation": _never, "fuse": _parses(lambda t: re.fullmatch("[a-z0-9_]+", t)),
            "inventory-id": _parses(c.parse_id), "preference": _parses(lambda t: re.fullmatch("[A-Za-z][A-Za-z0-9]*", t)),
            "vocabulary": _never})


CONTENT = Content({n: c.load(n) for n in c.FILES})


def _refuse(rule, why):
    raise s.Refused("%s: %s" % (rule, why))


def _need(truth, rule, why):
    if not truth:
        _refuse(rule, why)


def _within(value, limits):
    """Whether VALUE is within the limits of depth and of values, found without recursion."""
    level, depth, count = [value], 0, 0
    while level:
        depth, count = depth + 1, count + len(level)
        if depth > limits["depth"] or count > limits["values"]:
            return False
        level = [v for x in level if isinstance(x, (dict, list)) for v in (x.values() if isinstance(x, dict) else x)]
    return True


def _parse(data, schema):
    _need(0 < len(data) <= schema["limits"]["bytes"], "file", "it has %d bytes" % len(data))
    try:
        value = c.loads_canonical(data)
    except (c.ContentError, RecursionError) as e:
        _refuse("file", str(e))
    _need(_within(value, schema["limits"]), "file", "it is nested too deep, or has too many values")
    return value


def _shape(schema, value, content, newer=False):
    try:
        s.check(schema, value, content.known, newer)
    except s.Refused as e:
        _refuse("shape", str(e))


def _interface(schema, holder):
    i = holder.get("interface") if isinstance(holder, dict) else None
    _need(type(i) is int and i == schema["interface"], "interface", "it is of I = %r, and this reader's is %d" % (i, schema["interface"]))


def read_receipt(data, checksum, content=CONTENT, schema=RECEIPT):
    """The receipt, or Refused with the rule's id first. DATA and CHECKSUM are the bytes of its two files."""
    _need(checksum == (hashlib.sha256(data).hexdigest() + "\n").encode(), "file", "it is not the one its checksum is of")
    r = _parse(data, schema)
    _interface(schema, r)
    for f in r["findings"] if isinstance(r.get("findings"), list) else []:
        revision = f.get("content") if isinstance(f, dict) else None
        _need(type(revision) is not int or revision <= content.revision, "content", "it relies on C = %r, and this is C = %d" % (
            revision, content.revision))
    _shape(schema, r, content)
    for rule, check in RULES:
        try:
            check(r, content)
        except c.ContentError as e:
            _refuse(rule, str(e))
    return r


def _fuses(r, content):
    items = r["input"]["fuses"]
    _need(items == r["configurations"]["app"]["fuses"]["value"], "fuses", "the input's and the configurations' differ")
    c.check_fuses(r["input"]["electron"]["version"], items)


def _environment(r, content):
    _need(r["environment"]["process.versions.electron"] == r["input"]["electron"]["version"], "environment",
          "it presents an Electron that the original isn't")


def _provenance(r, content):
    own = r["input"]["electron"]["version"]
    app, creations = r["configurations"]["app"], r["configurations"]["creations"]

    def need(truth, name, x):
        _need(truth, "provenance", "%s is recorded as %r, %s" % (name, x["value"], x["provenance"]))
    strict = [(n, x) for n, x in app.items() if n not in ("fuses", "scheme_privileges", "switches")]
    for creation in creations:
        strict += list(creation["handlers"].items()) + list(creation.get("attributes", {}).items())
        for n, x in creation["values"].items():
            word, version = c.parse_provenance(x["provenance"])
            need(word != "default" or version == own, n, x)
            need(word == "explicit" or not isinstance(x["value"], list), n, x)
            need(word != "unresolved" or x["value"] is None, n, x)
    for n, x in strict:
        need((x["provenance"] == "explicit") == (x["value"] is not None), n, x)


def _records(r, content):
    version = r["input"]["electron"]["version"]
    here = {x["name"] for x in d.version_row(content.table, version)["preferences"]}
    for item in r["configurations"]["app"]["scheme_privileges"]["value"]:
        c.check_privileges(item)
    absent = {n: "" for n in d.guest_attributes(content.table, version)}
    for n in absent:
        if d.GUEST_ATTRIBUTES.get(n, ("", ""))[1] in ("flag", "inverted-flag"):
            absent[n] = False
    absent.update(allowpopups=False, httpreferrer="", src="", useragent="", instanceId=0)
    for creation in r["configurations"]["creations"]:
        missing = (set(d.MUST_RECORD) & here) - set(creation["values"])
        _need(not missing, "records", "a %s lacks %s" % (creation["kind"], sorted(missing)))
        if creation["kind"] == "webview":
            # spec: electron/content/defaultslib.py check_guest_attributes -- a request with nothing in it leaves its checks
            #       of the record alone
            d.check_guest_attributes(content.table, version, creation["attributes"], absent)


def _paths(r, content):
    outputs = {f["path"]: f for f in r["files"]["outputs"]}
    files = {n for n, f in outputs.items() if f["state"] != "linked"}
    wanted = ["Contents/MacOS/" + r["input"]["bundle"]["executable"],
              "Contents/Resources/%s/%s" % (r["entry"]["payload"], r["entry"]["main"])]
    addons = [a["path"] for a in r["requirements"]["node"]]
    loads = r["files"]["load_before"]
    wanted += addons + [i for x in loads for i in x["images"]]
    _need(set(wanted) <= files, "paths", "these are no files of files.outputs: %s" % sorted(set(wanted) - files))
    strange = sorted({x["addon"] for x in loads} - set(addons))
    _need(not strange, "paths", "these are no addons of requirements.node: %s" % strange)
    edited = {a["path"] for a in r["adaptations"]}
    _need(all(outputs.get(n, {}).get("state") == "adapted" for n in edited), "paths", "an adaptation is of a file that isn't adapted")
    _need(not {RECEIPT_PATH, RECEIPT_PATH + ".sha256"} & set(outputs), "paths", "it lists itself")
    for n, f in outputs.items():
        above = n
        while "/" in above:
            above = above.rpartition("/")[0]
            _need(above not in outputs, "paths", "%r is under %r" % (n, above))
        if f["state"] == "linked":
            to = posixpath.normpath(posixpath.join(posixpath.dirname(n), f["target"]))
            _need(to.startswith("Contents/"), "paths", "the link %r leaves the bundle" % n)


def _ranges(r, content):
    sources = [x["source"] for x in r["configurations"]["creations"]]
    for x in sources + [i for f in r["findings"] for i in f["places"]]:
        _need(x["start"] < x["end"], "ranges", "%s has %d to %d" % (x["path"], x["start"], x["end"]))
    for a in r["adaptations"]:
        start, end = a["original"]["start"], a["original"]["end"]
        _need(start <= end and a["output"]["start"] <= a["output"]["end"], "ranges", "an adaptation of %s ends before it starts" % a["path"])
        for x in sources:
            _need(x["path"] != a["path"] or end <= x["start"] or start >= x["end"], "ranges",
                  "an adaptation of %s is in a creation's source" % a["path"])


def _names(r, content):
    for f in r["findings"]:
        n = len({"event", "member"} & set(f))
        _need(n < 2 and (n or "id" in f), "names", "a finding has %d names" % n)


RULES = (("fuses", _fuses), ("environment", _environment), ("provenance", _provenance), ("records", _records),
         ("paths", _paths), ("ranges", _ranges), ("names", _names))


def records(r):
    """(the app-wide records, the recorded set) of a receipt that was read, as defaultslib.check_recorded takes them."""
    def value(x):
        if x["provenance"] == "unresolved":
            return d.UNRESOLVED
        return d.one_of(*x["value"]) if isinstance(x["value"], list) else x["value"]
    app = {n: list(x["value"]) if isinstance(x["value"], list) else value(x) for n, x in r["configurations"]["app"].items()}
    if r["configurations"]["app"]["switches"]["provenance"] == "enforced":
        app["switches"].append(d.ENFORCED)
    return app, [{"kind": x["kind"], "values": {n: {"provenance": v["provenance"], "value": value(v)} for n, v in x["values"].items()}}
                 for x in r["configurations"]["creations"]]


def read_line(data, content=CONTENT, schema=OBSERVATION):
    """The observation in one line, or Refused with the rule's id first."""
    _need(data.endswith(b"\n"), "file", "the line has no end")
    _need(len(data) <= schema["limits"]["bytes"], "file", "it has %d bytes" % len(data))
    x = _parse(data[:-1], schema)
    runtime = x.get("runtime") if isinstance(x, dict) else None
    _interface(schema, runtime)
    revision = runtime.get("content")
    _shape(schema, x, content, type(revision) is int and revision > content.revision)
    e = x["event"]
    _need(e["kind"] != "status-worse" or c.got_worse(e["before"], e["now"]), "worse", "the status didn't get worse")
    return x
