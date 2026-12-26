# platform: host-agnostic -- python3 and its standard library
# spec: electron/runtime-support/provisional/receipt-schema.json, observation-schema.json -- the reference for their rules
#       that are for reading, and for presented; the C reader is held to it. PROVISIONAL, as schemalib.py says
import hashlib
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import schemalib as s  # noqa: E402
import defaultslib as d  # noqa: E402
import hfsnames  # noqa: E402

c = s.c
RECEIPT_PATH = "Contents/Resources/drydock-electron/receipt.json"
ROOTS = ("app", "app.asar", "app.asar.unpacked")
MEASURED = ("os.release", "process.getSystemVersion", "process.versions.node")


def load(name):
    with open(os.path.join(HERE, name), "rb") as f:
        return json.loads(f.read().decode("utf-8"), object_pairs_hook=c._pairs)


RECEIPT, OBSERVATION, REQUIREMENTS = [s.check_schema(load(n + "-schema.json")) for n in ("receipt", "observation", "requirements")]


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
    """FILES are a content's, by name, and REQUIREMENTS is its requirements.json."""

    def __init__(self, files, requirements=None):
        requirements = requirements or load("requirements.json")
        self.files = files
        self.revision = files["content.json"]["content"]
        self.table = files["defaults-table.json"]
        # spec: Drydock's amendment 10, B -- none of these is recorded, so within I = 1 none may be constrained; nor isolation,
        #       which is compared in the same way
        compared = {x["name"]: x["class"] for x in files["preferences.json"]["preferences"] if x["class"] != "inert"}
        for x in [x for v in self.table["versions"] for x in v["preferences"] if x["name"] in set(compared) - {"session"}]:
            if not set(x["types"]) <= {"boolean", "string"}:
                raise c.ContentError("%s is %s, and no receipt can record it" % (x["name"], compared[x["name"]]))
        names = {x["name"] for x in files["preferences.json"]["preferences"]} - {"session"}
        attributes = {a["name"] for v in self.table["versions"] for a in v["webview"]["attributes"]} | {"webpreferences"}
        self.known = s.Known({
            "app-record": set(files["constraints.json"]["app"]), "attribute": attributes,
            "capability": {x["name"] for x in requirements["capabilities"]},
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


def _shape(schema, value, content):
    try:
        s.check(schema, value, content.known)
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
    own = r.get("content")
    if type(own) is int:
        _need(own <= content.revision, "content", "it is of C = %d, and this reader's is C = %d" % (own, content.revision))
        for f in r["findings"] if isinstance(r.get("findings"), list) else []:
            its = f.get("content", own) if isinstance(f, dict) else own
            _need(type(its) is not int or its == own, "content", "a finding is of C = %r, and the receipt of C = %d" % (its, own))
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
    switches = app["switches"]
    need(switches["provenance"] == "enforced" or all("=" in i for i in switches["value"]), "switches", switches)
    for n, x in strict:
        need((x["provenance"] == "explicit") == (x["value"] is not None), n, x)


def _several(x):
    """Each value that X, a recorded one, may have; none if it is unresolved."""
    return x["value"] if isinstance(x["value"], list) else [] if x["provenance"] == "unresolved" else [x["value"]]


def _nullable(row):
    """The preferences that ROW can itself decide to be null. A popup's and a guest's `inherit` never do."""
    out = {p["name"] for p in row["preferences"] if p["default"] is None or any(w["default"] is None for w in p["when"])}
    return {"preload"} | (out - {"partition"})


def _records(r, content):
    version = r["input"]["electron"]["version"]
    row = d.version_row(content.table, version)
    here, nullable = {x["name"]: x["types"] for x in row["preferences"]}, _nullable(row)
    inert = {x["name"] for x in content.files["preferences.json"]["preferences"] if x["class"] == "inert"}
    for item in r["configurations"]["app"]["scheme_privileges"]["value"]:
        c.check_privileges(item)
    absent = {n: "" for n in d.guest_attributes(content.table, version)}
    for n in absent:
        if d.GUEST_ATTRIBUTES.get(n, ("", ""))[1] in ("flag", "inverted-flag"):
            absent[n] = False
    absent.update(allowpopups=False, httpreferrer="", src="", useragent="", instanceId=0)
    for creation in r["configurations"]["creations"]:
        missing = (set(d.MUST_RECORD) & set(here)) - inert - set(creation["values"])
        _need(not missing, "records", "a %s lacks %s" % (creation["kind"], sorted(missing)))
        for n, x in creation["values"].items():
            _need(set(here.get(n, [])) <= {"boolean", "string"}, "records",
                  "%s may be more than a boolean or a string, so it is never recorded" % n)
            for v in _several(x) if n in here else ():
                _need(n in nullable if v is None else d.typed(v, here[n]), "records", "%s is recorded as %r" % (n, v))
        if creation["kind"] == "webview":
            # spec: electron/content/defaultslib.py check_guest_attributes -- a request with nothing in it leaves its checks
            #       of the record alone
            d.check_guest_attributes(content.table, version, creation["attributes"], absent)


def _follow(path, links):
    """The names of what PATH leads to, from the bundle's root, or None if it leaves Contents or goes round in a circle.
    LINKS has each target by its path's hfsnames.fold_path."""
    at, left, followed = [], path.split("/"), 0
    while left:
        name = left.pop(0)
        if name in ("", "."):
            continue
        if name == "..":
            at.pop()
        else:
            at.append(name)
        if not at:
            return None
        target = links.get(tuple(hfsnames.fold(n) for n in at))
        if target is not None:
            # platform: MAXSYMLINKS is 32 on 10.9 (sys/param.h)
            followed += 1
            if followed > 32:
                return None
            at.pop()
            left = target.split("/") + left
    return at


def _paths(r, content):
    outputs = {f["path"]: f for f in r["files"]["outputs"]}
    files = {n for n, f in outputs.items() if f["state"] not in ("directory", "linked")}
    creations = r["configurations"]["creations"]
    wanted = ["Contents/MacOS/" + r["input"]["bundle"]["executable"],
              "Contents/Resources/%s/%s" % (r["entry"]["payload"], r["entry"]["main"])]
    addons = [a["path"] for a in r["requirements"]["node"]]
    loads = r["files"]["load_before"]
    wanted += addons + [i for x in loads for i in x["images"]]
    wanted += [x["source"]["path"] for x in creations] + [i["path"] for f in r["findings"] for i in f["places"]]
    _need(set(wanted) <= files, "paths", "these are no files of files.outputs: %s" % sorted(set(wanted) - files))
    strange = sorted({x["addon"] for x in loads} - set(addons))
    _need(not strange, "paths", "these are no addons of requirements.node: %s" % strange)
    edited = {a["path"] for a in r["adaptations"]}
    _need(all(outputs.get(n, {}).get("state") == "adapted" for n in edited), "paths", "an adaptation is of a file that isn't adapted")
    _need(all(f.get("original") != n for n, f in outputs.items()), "paths", "an original is given that is the path")
    fold = hfsnames.fold_path
    folded = {fold(n) for n in outputs}
    _need(len(folded) == len(outputs), "paths", "two outputs are one on a Mac's disk")
    _need(not {fold(RECEIPT_PATH), fold(RECEIPT_PATH + ".sha256")} & folded, "paths", "it lists itself")
    for n, f in outputs.items():
        names = fold(n)
        _need(not any(names[:i] in folded for i in range(1, len(names))), "paths", "%r is under another output" % n)
    links = {fold(n): f["target"] for n, f in outputs.items() if f["state"] == "linked"}
    for n in sorted(n for n, f in outputs.items() if f["state"] == "linked"):
        _need(_follow(n, links), "paths", "the link %r leaves Contents, or goes round in a circle" % n)

    spelled = {fold(n)[:i]: "/".join(n.split("/")[:i]) for n in sorted(outputs) for i in range(1, len(n.split("/")) + 1)}

    def real(path):
        # platform: a link may spell a name in another letter case than the disk has it, and the runtime gets the disk's
        names = _follow(path, links) or ["nowhere"]
        key = fold("/".join(names))
        known = max((i for i in range(1, len(key) + 1) if key[:i] in spelled), default=0)
        return "/".join([spelled[key[:i]] for i in (known,) if i] + names[known:])
    # spec: electron/content/grammar.md "The recorded set", rule 6 -- the runtime compares what payload_path gives, so a preload
    #       that it would name otherwise matches nothing
    for v in {v for x in creations if "preload" in x["values"] for v in _several(x["values"]["preload"])} - {None}:
        at = "Contents/Resources/" + v
        _need(real(at) in files and d.payload_path(at, "Contents/Resources", ROOTS, real) == v, "paths",
              "the preload %r is no file of the payload, or not as the runtime names it" % v)


def _ranges(r, content):
    sources = [x["source"] for x in r["configurations"]["creations"]]
    for x in sources + [i for f in r["findings"] for i in f["places"]]:
        _need(x["start"] < x["end"], "ranges", "%s has %d to %d" % (x["path"], x["start"], x["end"]))
    for a in r["adaptations"]:
        start, end = a["original"]["start"], a["original"]["end"]
        _need(start <= end and a["output"]["start"] <= a["output"]["end"], "ranges",
              "an adaptation of %s ends before it starts" % a["path"])
        for x in sources:
            _need(x["path"] != a["path"] or end <= x["start"] or start >= x["end"], "ranges",
                  "an adaptation of %s is in a creation's source" % a["path"])
    last = {}
    for a in sorted(r["adaptations"], key=lambda a: [a[n][m] for n in ("original", "output") for m in ("start", "end")]):
        before = last.get(a["path"], a)
        _need(before is a or all(before[n]["end"] <= a[n]["start"] for n in ("original", "output")), "ranges",
              "two adaptations of %s overlap, or change places" % a["path"])
        last[a["path"]] = a


def _names(r, content):
    for f in r["findings"]:
        n = len({"event", "member"} & set(f))
        _need(n < 2 and (n or "id" in f), "names", "a finding has %d names" % n)


def _support(r, content):
    for f in r["findings"]:
        _need(f["outcome"] != "supported" or f["status"] in ("full", "partial"), "support",
              "%s is supported, and its status is %s" % (f.get("id"), f.get("status")))
        _need(f["outcome"] not in ("unresolved", "unsupported") or f["note"] is not None or r["mode"] != "strict", "support",
              "an %s finding of a strict receipt doesn't say what may happen" % f["outcome"])


RULES = (("fuses", _fuses), ("environment", _environment), ("provenance", _provenance), ("records", _records),
         ("paths", _paths), ("ranges", _ranges), ("names", _names), ("support", _support))


def _value(x):
    if x["provenance"] == "unresolved":
        return d.UNRESOLVED
    return d.one_of(*x["value"]) if isinstance(x["value"], list) else x["value"]


def records(r):
    """(the app-wide records, the recorded set) of a receipt that was read, as defaultslib.check_recorded takes them."""
    app = {n: list(x["value"]) if isinstance(x["value"], list) else _value(x) for n, x in r["configurations"]["app"].items()}
    if r["configurations"]["app"]["switches"]["provenance"] == "enforced":
        app["switches"].append(d.ENFORCED)
    return app, [{"kind": x["kind"], "values": {n: {"provenance": v["provenance"], "value": _value(v)} for n, v in x["values"].items()}}
                 for x in r["configurations"]["creations"]]


def read_requirements(x):
    """X, requirements.json's value, or Refused."""
    _shape(REQUIREMENTS, x, CONTENT)
    for i in x["presentations"]:
        c.parse_test_ref(i["test"])
    for i in x["capabilities"]:
        c.parse_test_ref(i["test"])
    return x


def check_configurations(r, content=CONTENT):
    """spec: receipt-schema.json, rule configurations -- Refused, unless CONTENT, the runtime's own, enforces a class that
    takes each record of R, a receipt that was read."""
    f, version, app = content.files, r["input"]["electron"]["version"], records(r)[0]
    row, classes = d.version_row(content.table, version), f["classes.json"]["classes"]
    here = {p["name"] for p in row["preferences"]}
    isolation = {p["name"] for p in f["preferences.json"]["preferences"] if p["class"] == "isolation"}

    def judge(creation, among):
        return d.classify(dict(f["classes.json"], classes=among), f["constraints.json"], f["preferences.json"], content.table,
                          version, creation, app)

    def absolute(v):
        # a recorded null is no preload, and a null that an app gives is one that nobody can tell
        return d.OneOf(map(absolute, v)) if isinstance(v, d.OneOf) else "/" + v if isinstance(v, str) else d.ABSENT if v is None else v
    for x in r["configurations"]["creations"]:
        # spec: electron/content/grammar.md "The recorded set", rule 4 -- the table never excuses partition and preload
        given = {n: _value(v) for n, v in x["values"].items() if n in here and (
            n in ("partition", "preload") or not v["provenance"].startswith("default("))}
        # a null that the table gives is a preference that nobody set
        whole = {n: d.ABSENT if v["value"] is None and n not in given else _value(v) for n, v in x["values"].items() if n in here}
        for values in (given, whole):
            if "preload" in values:
                values["preload"] = absolute(values["preload"])
        creation = {"handlers": {n: _value(v) for n, v in x["handlers"].items()}, "kind": x["kind"], "preferences": given,
                    "unknown_keys": False}
        inherits = x["kind"] in ("webview", "window-open")
        try:
            outcome, why = judge(dict(creation, preferences=whole) if inherits else creation, classes)
            if outcome != "supported" and inherits and r["content"] < content.revision:
                # a default may have been corrected since, and may be from an opener or a page that the record doesn't have, so
                # the check at creation decides those
                left = here - set(given)
                remote = {"remote": {"kind": "any"}} if row["remote"]["preference"] in left else {}
                loose = [dict(k, preferences={n: v for n, v in k["preferences"].items() if n not in left}, **remote) for k in classes]
                # the others stay, because what an isolation preference would be unset can hang on them
                context = {n: v for n, v in whole.items() if n in given or n not in isolation}
                if any(judge(dict(creation, preferences=context), [k])[0] == "supported" for k in loose):
                    outcome = "supported"
        except c.ContentError as e:
            _refuse("configurations", str(e))
        _need(outcome == "supported", "configurations", "a %s at %s is %s: %s" % (x["kind"], x["source"]["path"], outcome, why))


def check_presented(r, requirements, real):
    """spec: receipt-schema.json, rule presented -- Refused, unless REQUIREMENTS present what R's analysis assumed. REAL has
    the measured values, by the receipt's names for them."""
    said = r["environment"]
    pair = said["process.versions.electron"], said["process.versions.chrome"]
    _need(any(c.in_ranges(i["electron"], pair[0]) and i["chrome"] in (None, pair[1]) for i in requirements["presentations"]),
          "presented",
          "this runtime doesn't present Electron %s with Chrome %s" % pair)
    for n in MEASURED:
        value = real.get(n)
        _need(isinstance(value, str), "presented", "the runtime couldn't read its own %s" % n)
        if n == "process.versions.node" and value.split(".")[0] != said[n].split(".")[0]:
            continue    # check_node's
        _need((value + ".").startswith(said[n] + "."), "presented", "%s is %s, and the app was converted for %s" % (n, value, said[n]))


def check_node(r, real):
    """spec: receipt-schema.json, rule node -- whether the major of the running Node, in REAL as for check_presented, is another
    than the original's or than the one R's app was converted for. Refused, if it is and R is strict."""
    value = real.get("process.versions.node")
    _need(isinstance(value, str) and re.fullmatch(r"[0-9]+\..*", value, re.S), "node",
          "the runtime couldn't read its own Node's version")
    original, recorded = r["input"]["electron"]["node"], r["environment"]["process.versions.node"]
    differs = any(v.split(".")[0] != value.split(".")[0] for v in (original, recorded))
    _need(not differs or r["mode"] != "strict", "node",
          "this runtime has Node %s; the app was made for %s, and converted for %s" % (value, original, recorded))
    return differs


def read_line(data, content=CONTENT, schema=OBSERVATION, unknown=None):
    """The observation in one line, or Refused with the rule's id first. UNKNOWN, a set, gets the names that CONTENT lacks,
    which report marks as unknown."""
    _need(data.endswith(b"\n"), "file", "the line has no end")
    _need(len(data) <= schema["limits"]["bytes"], "file", "it has %d bytes" % len(data))
    x = _parse(data[:-1], schema)
    runtime = x.get("runtime") if isinstance(x, dict) else None
    _interface(schema, runtime)
    revision = runtime.get("content")
    try:
        s.check(schema, x, s.Known(content.known.sets, content.known.shapes, unknown),
                type(revision) is int and revision > content.revision)
    except s.Refused as e:
        _refuse("shape", str(e))
    e = x["event"]
    _need(e["kind"] != "status-worse" or c.got_worse(e["before"], e["now"]), "worse", "the status didn't get worse")
    return x
