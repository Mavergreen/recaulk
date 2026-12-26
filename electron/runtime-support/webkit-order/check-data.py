# platform: host-agnostic -- python 2.7 or 3, standard library only
# spec: electron/content/webkit-order.json -- the data and recaulk_webkit_order say the same thing: every listed pair,
#       every listed unknown, and thousands of versions made from the rule the data states, which this reads and
#       applies as another implementation (Drydock's) would
#   usage: check-data.py webkit-order.json COMPARE-PROGRAM
from __future__ import print_function
import itertools
import json
import random
import re
import subprocess
import sys


def main(path, program):
    with open(path) as f:
        data = json.load(f)
    problems = []
    if sorted(data) != ["order", "schema", "unknown", "versions"] or data["schema"] != 1:
        return ["%s is not schema 1 of the WebKit order" % path]
    if data["order"].get("compare") != "components-as-numbers-then-fewer-components-first":
        return ["the data states an order this check cannot apply: %r" % data["order"].get("compare")]
    # a reader that matches prefixes, or anywhere, would take 9625.2.8junk for a version
    if not re.match(r"\^.*\$\Z", data["order"]["form"]):
        problems.append("the data's form does not say it is for the whole string")
    form = re.compile(r"(?:%s)\Z" % data["order"]["form"])

    def key(v):
        return [int(c) for c in v.split(".")] if form.match(v) else None

    def rule(a, b):
        ka, kb = key(a), key(b)
        if ka is None or kb is None:
            return "unknown"
        return "same" if ka == kb else "older" if ka < kb else "newer"

    listed = [e["version"] for e in data["versions"]]
    unknown = [e["version"] for e in data["unknown"]]
    if len(listed) < 2 or not unknown:
        problems.append("the data lists too little to check")
    for e in data["versions"]:
        if not e.get("what") or not e.get("evidence"):
            problems.append("%s has no description or evidence" % e["version"])
    for e in data["unknown"]:
        if not e.get("why"):
            problems.append("unknown %r has no reason" % e["version"])
        if form.match(e["version"]):
            problems.append("%r is listed as unknown, but the data's form accepts it" % e["version"])
    want = {}
    for (i, a), (j, b) in itertools.product(enumerate(listed), repeat=2):
        want[a, b] = "same" if i == j else "older" if i < j else "newer"
        if rule(a, b) != want[a, b]:
            problems.append("the data's rule calls %s %s against %s, its list says %s" % (a, rule(a, b), b, want[a, b]))
    for u in unknown:
        for v in listed + unknown:
            want[u, v] = want[v, u] = "unknown"

    rng = random.Random(20261225)
    parts = ["0", "1", "2", "8", "9", "10", "11", "99", "100", "4294967296", "18446744073709551616"]
    made = []
    for _ in range(400):
        made.append(".".join([rng.choice(["9537", "9601", "9625", "9626"])] +
                             [rng.choice(parts) for _ in range(rng.randint(1, 6))]))
    for v in list(made[:200]) + listed:
        # a byte changed, dropped or added: some stay versions, most do not, and the form says which
        at = rng.randrange(len(v))
        made.append(v[:at] + rng.choice("0.9+ax-") + v[at + rng.randint(0, 1):])
    for _ in range(20000):
        a, b = rng.choice(made + listed), rng.choice(made + listed)
        want.setdefault((a, b), rule(a, b))
    if len(set(want.values())) != 4:
        problems.append("the made versions did not reach all four answers")

    pairs = sorted(want)
    p = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    out = p.communicate("".join("%s\t%s\n" % q for q in pairs).encode("utf-8"))[0].decode("ascii").split()
    if p.returncode != 0 or len(out) != len(pairs):
        return problems + ["the comparison program answered %d of %d pairs (exit %d)" % (len(out), len(pairs), p.returncode)]
    for q, got in zip(pairs, out):
        if got != want[q]:
            problems.append("the code calls %r %s against %r, the data %s" % (q[0], got, q[1], want[q]))
    if not problems:
        print("webkit-order: data and code agree on %d pairs" % len(pairs))
    return problems


if __name__ == "__main__":
    found = main(sys.argv[1], sys.argv[2])
    for line in found[:20]:
        print("FAIL: " + line)
    sys.exit(1 if found else 0)
