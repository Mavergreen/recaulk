# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/grammar.md "The content's files" -- a changed copy of the committed content, as a later C is
import copy
import hashlib
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.normpath(os.path.join(HERE, "..", "..", "content")))
import contentlib as c  # noqa: E402

BASE = {n: c.load(n) for n in c.FILES}


def write(d, directory):
    """D, a content's files by name, in the new DIRECTORY, with content.json's digests put right."""
    data = {n: c.canonical(x) for n, x in d.items() if n != "content.json"}
    if "content.json" in d:
        sha = {n: hashlib.sha256(b).hexdigest() for n, b in data.items()}
        d["content.json"]["files"] = sha
        d["content.json"]["defaults_table"]["sha256"] = sha.get("defaults-table.json")
        data["content.json"] = c.canonical(d["content.json"])
    os.mkdir(directory)
    for n, b in data.items():
        with open(os.path.join(directory, n), "wb") as f:
            f.write(b)


def validated(change):
    """{file: its JSON} after CHANGE and the whole content's validation."""
    d = copy.deepcopy(BASE)
    change(d)
    with tempfile.TemporaryDirectory() as t:
        write(d, os.path.join(t, "content"))
        c.validate_content(os.path.join(t, "content"))
    return d
