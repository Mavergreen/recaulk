# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/defaults-table.md, electron/content/grammar.md "Matching" -- a configuration's effective
#       preferences, computed from the defaults table alone, and the class they fall in
import itertools

import contentlib as c

UNRESOLVED = type("Unresolved", (), {"__repr__": lambda self: "UNRESOLVED"})()


class OneOf(tuple):
    """A bounded set of values, such as a ternary between two literals."""


def one_of(*values):
    return OneOf(values)


def version_row(table, version):
    for row in table["versions"]:
        if c.in_ranges(row["electron"], version):
            return row
    raise c.ContentError("the defaults table does not cover Electron %s" % version)


def _holds(conditions, value_of):
    """True, False, or None where an unresolved value decides it."""
    unknown = False
    for k in conditions:
        v = value_of(k["name"])
        if v is UNRESOLVED:
            unknown = True
        elif not any(v is x or (type(v) is type(x) and v == x) for x in k["in"]):
            return False
    return None if unknown else True


def partition_kind(prefs):
    if prefs["session"] is UNRESOLVED or (prefs["session"] is None and prefs["partition"] is UNRESOLVED):
        return UNRESOLVED
    p = prefs["session"]["partition"] if prefs["session"] is not None else prefs["partition"]
    return "default" if not p else "persist" if p.startswith("persist:") else "memory"


def effective(table, version, explicit, app=None):
    """{name: value} for every preference of VERSION, with partition its kind and remote "available" or "unavailable"."""
    row, app = version_row(table, version), app or {}
    prefs = {p["name"]: p for p in row["preferences"]}
    unknown = sorted(set(explicit) - set(prefs))
    if unknown:
        raise c.ContentError("Electron %s's defaults have no %s" % (version, ", ".join(unknown)))
    out = {}

    def value_of(name):
        if name not in out:
            if name in explicit:
                out[name] = explicit[name]
            else:
                out[name] = prefs[name]["default"]
                for w in prefs[name]["when"]:
                    held = _holds(w["if"], value_of)
                    if held is None or held:
                        out[name] = w["default"] if held else UNRESOLVED
                        break
        return out[name]

    for name in prefs:
        value_of(name)
    for step in row["after_defaults"]:
        held = _holds(step["if"], value_of)
        for name, v in step["set"].items():
            if held or (held is None and out[name] != v):
                out[name] = v if held else UNRESOLVED
    for step in row["app"]:
        if app.get(step["if"]):
            out.update(step["set"])
    remote = row["remote"]["preference"]
    on = out[remote] if remote else False
    out["remote"] = UNRESOLVED if on is UNRESOLVED else "available" if on else "unavailable"
    out["partition"] = partition_kind(out)
    return out


def window_open(table, version, opener, features, override, app=None):
    """The effective preferences of a child: FEATURES from the page, OVERRIDE from the app's own handler."""
    row, parent = version_row(table, version)["window_open"], effective(table, version, opener, app)
    prefs = dict(opener, **features) if row["base"] == "opener" else dict(features)
    for i in row["inherit"]:
        if parent[i["name"]] is UNRESOLVED:
            prefs[i["name"]] = UNRESOLVED
        elif parent[i["name"]] == i["value"]:
            prefs[i["name"]] = i["value"]
    # spec: electron v28.3.3 electron_api_web_contents.cc -- the child's session is its browser context's, the opener's
    for name in ("partition", "session"):
        prefs.pop(name, None)
        if name in opener:
            prefs[name] = opener[name]
    return effective(table, version, dict(prefs, **override), app)


def _meets(k, value):
    kind = k["kind"]
    if kind == "any":
        return True
    if value is UNRESOLVED:
        return None
    if kind == "none":
        return not value
    if kind == "equals":
        return type(value) is type(k["value"]) and value == k["value"]
    if kind == "one-of":
        return value in k["values"]
    if kind == "subset":
        return set(value) <= set(k["values"])
    return value in k["allowed"]


def _against(cls, eff, plain, names, app, handlers):
    """(the names that do not match, the names that cannot be told) for one class and one configuration."""
    checks = [(n, _meets(k, eff[n])) for n, k in cls["preferences"].items() if n in eff]
    checks += [(n, _meets(k, app.get(n))) for n, k in cls["app"].items()]
    checks += [(n, _meets(k, n in handlers)) for n, k in cls["handlers"].items()]
    checks += [("partition", _meets(cls["partition"], eff["partition"])), ("remote", _meets(cls["remote"], eff["remote"]))]
    p = eff["preload"]
    checks.append(("preload", None if p is UNRESOLVED else (p is None) == (cls["preload"] is None)))
    for n in names:
        checks.append((n, None if UNRESOLVED in (eff[n], plain[n]) else eff[n] == plain[n]))
    return [n for n, ok in checks if ok is False], [n for n, ok in checks if ok is None]


def classify(classes, preferences, table, version, creation, app):
    """("supported", class id), ("unsupported", names) or ("unresolved", names). grammar.md "Matching" has the order."""
    known = classes["classes"][0]
    c.fields(creation, ["handlers", "preferences", "unknown_keys"], "a creation")
    for given, allowed in ((app, known["app"]), (creation["handlers"], known["handlers"])):
        if set(given) - set(allowed):
            raise c.ContentError("no rule names %s" % sorted(set(given) - set(allowed)))
    given = creation["preferences"]
    here = {p["name"] for p in version_row(table, version)["preferences"]}
    strange = sorted(set(given) - here)
    given = {n: v for n, v in given.items() if n in here}
    isolation = [p["name"] for p in preferences["preferences"] if p["class"] == "isolation" and p["name"] in here]
    app = dict({"fuses": [], "scheme_privileges": [], "switches": []}, **app)
    sets = [n for n in given if isinstance(given[n], OneOf)]
    found, bad, unsure = set(), set(), set(strange)
    for combo in itertools.product(*(given[n] for n in sets)):
        one = dict(given, **dict(zip(sets, combo)))
        eff = effective(table, version, one, app)
        plain = effective(table, version, {n: v for n, v in one.items() if n not in isolation}, app)
        left = []
        misses = []
        for x in classes["classes"]:
            no, maybe = _against(x, eff, plain, isolation, app, creation["handlers"])
            if not (x["fixtures"]["negative"] and x["fixtures"]["positive"]):
                no = no + ["fixtures"]
            if no:
                misses.append(no)
            else:
                left.append((x["id"], maybe))
        if not left:
            bad.update(min(misses, key=len))
        elif len(left) == 1 and not left[0][1]:
            found.add(left[0][0])
        else:
            unsure.update(n for _, maybe in left for n in maybe)
    if len(found) > 1:
        bad.update(sets)
    if bad:
        return "unsupported", sorted(bad)
    if unsure or creation["unknown_keys"]:
        return "unresolved", sorted(unsure)
    return "supported", found.pop()


def _scalar(v, what):
    if not (v is None or isinstance(v, (bool, int, str))):
        raise c.ContentError("%s is not a boolean, an integer, a string or null" % what)


def _acyclic(prefs):
    state = {}

    def visit(name):
        if state.get(name) == 1:
            raise c.ContentError("%s's default depends on itself" % name)
        if name not in state:
            state[name] = 1
            for w in prefs[name]["when"]:
                for k in w["if"]:
                    visit(k["name"])
            state[name] = 2
    for name in prefs:
        visit(name)


def validate(table, preferences):
    c.fields(table, ["format", "sources", "stand_in", "versions"], "the defaults table")
    if table["format"] != 1 or not isinstance(table["stand_in"], bool) or not table["versions"]:
        raise c.ContentError("not a defaults table of format 1")
    used = set()

    def source(s, what):
        c.fields(s, ["document", "text"], what + "'s source")
        if s["document"] not in table["sources"] or not s["text"]:
            raise c.ContentError("%s cites nothing in the table's sources: %r" % (what, s))
        used.add(s["document"])

    for n, s in table["sources"].items():
        c.fields(s, ["sha256", "url"], n)
        c._full(r"[0-9a-f]{64}", s["sha256"], "SHA-256")
    everything = [r for row in table["versions"] for r in row["electron"]]
    ordered = [c.check_ranges(row["electron"]) for row in table["versions"]]
    if ordered != sorted(ordered, key=lambda r: c.version_key(r[0][0])):
        raise c.ContentError("the versions are out of order")
    everything.sort(key=lambda r: c.version_key(r[0]))
    for a, b in zip(everything, everything[1:]):
        if a[1] is None or c.version_key(a[1]) > c.version_key(b[0]):
            raise c.ContentError("two rows cover Electron %s" % b[0])
    for row in table["versions"]:
        c.fields(row, ["after_defaults", "app", "electron", "preferences", "remote", "window_open"], "a version's row")
        names = [p.get("name") for p in row["preferences"]]
        w = "Electron %s" % row["electron"][0][0]
        c.check_set(names)
        for lo, hi in row["electron"]:
            want = {p["name"] for p in preferences["preferences"] if c.in_ranges(p["electron"], lo)}
            if want != set(names):
                raise c.ContentError("%s: %s differ from preferences.json" % (w, sorted(want ^ set(names))))
            for p in preferences["preferences"]:
                for edge in (e for r in p["electron"] for e in r if e is not None):
                    if c.version_key(lo) < c.version_key(edge) and (
                            hi is None or c.version_key(edge) < c.version_key(hi)):
                        raise c.ContentError("%s: %s comes or goes at %s, inside its range" % (w, p["name"], edge))

        def conditions(ks, what):
            if not ks:
                raise c.ContentError("%s has no condition" % what)
            for k in ks:
                c.fields(k, ["in", "name"], what)
                if k["name"] not in names or not k["in"]:
                    raise c.ContentError("%s: unknown condition %r" % (what, k))
                for v in k["in"]:
                    _scalar(v, what)

        def sets(s, what):
            for n, v in s.items():
                if n not in names:
                    raise c.ContentError("%s sets %s, which this version lacks" % (what, n))
                _scalar(v, what)
        for p in row["preferences"]:
            what = "%s's %s" % (w, p["name"])
            c.fields(p, ["default", "name", "source", "when"], what)
            _scalar(p["default"], what)
            source(p["source"], what)
            for k in p["when"]:
                c.fields(k, ["default", "if", "source"], what)
                conditions(k["if"], what)
                _scalar(k["default"], what)
                source(k["source"], what)
        _acyclic({p["name"]: p for p in row["preferences"]})
        for s in row["after_defaults"]:
            c.fields(s, ["if", "set", "source"], w + "'s after_defaults")
            conditions(s["if"], w + "'s after_defaults")
            sets(s["set"], w + "'s after_defaults")
            source(s["source"], w + "'s after_defaults")
        for s in row["app"]:
            c.fields(s, ["if", "set", "source"], w + "'s app")
            c.one_of(s["if"], ("enable_sandbox",), w + "'s app")
            sets(s["set"], w + "'s app")
            source(s["source"], w + "'s app")
        r = c.fields(row["remote"], ["preference", "source"], w + "'s remote")
        source(r["source"], w + "'s remote")
        if r["preference"] != ("enableRemoteModule" if "enableRemoteModule" in names else None):
            raise c.ContentError("%s: remote names the wrong preference" % w)
        o = c.fields(row["window_open"], ["base", "handler", "inherit", "session", "source"], w + "'s window_open")
        c.one_of(o["base"], ("features", "opener"), w + "'s window_open")
        c.one_of(o["handler"], ("new-window", "setWindowOpenHandler"), w + "'s window_open")
        c.one_of(o["session"], ("opener",), w + "'s window_open")
        source(o["source"], w + "'s window_open")
        c.check_set([i.get("name") for i in o["inherit"]])
        for i in o["inherit"]:
            c.fields(i, ["name", "value"], w + "'s window_open")
            sets({i["name"]: i["value"]}, w + "'s window_open")
    if used != set(table["sources"]):
        raise c.ContentError("sources nothing cites: %s" % sorted(set(table["sources"]) - used))
