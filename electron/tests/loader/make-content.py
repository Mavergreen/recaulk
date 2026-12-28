# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/schemas/requirements-schema.json, presentations -- C = 0 presents nothing, so it refuses every app.
#       This makes a C = 1 for the loader's test library alone: it presents Electron, enforces every class, has withdrawn an entry, says less of
#       api:app.quit and all of api:app.getVersion. loader.sh checks that the shipped library has the committed content
#   usage: python3 make-content.py DIRECTORY
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.join(HERE, "..", "content")]
import variant  # noqa: E402

TEST = "recaulk:electron/tests/loader/run.py#loader"


def change(d, revision=1, cells=False, named=False):
    for x in d.values():
        if "content" in x:
            x["content"] = revision
    if cells:
        sys.path.insert(0, os.path.join(HERE, "..", "stage2"))
        import fixture_files
        d["classes.json"] = fixture_files.filled(fixture_files.load("required-slugs.json"), d["classes.json"])
        if named:
            assert revision == 2
            for x in d["classes.json"]["classes"]:
                if x["id"] == "A1-sandboxed":
                    x["partition"]["allowed"].append("persist")
    else:
        for x in d["classes.json"]["classes"]:      # without a fixture of each kind, no class takes anything
            for side in ("negative", "positive"):
                x["fixtures"][side] = ["%s#%s-%s" % (TEST.split("#")[0], k, side) for k in sorted(x["creations"])]
    [e.update(status="unavailable") for e in d["inventory.json"]["entries"] if e["id"] == "api:app.quit"]
    [e.update(status="full", tests=[TEST]) for e in d["inventory.json"]["entries"] if e["id"] == "api:app.getVersion"]
    node = d["requirements.json"]["node"]
    node.append(dict(node[0], floor="26.1.0-mavericks.1", modules=147, napi=11))
    d["requirements.json"]["presentations"] = [{"chrome": None, "electron": [["9.4.4", None]], "reason": "loader-test-presentation", "test": TEST}]
    d["vocabulary.json"]["entries"] = [{"implements": ["api:app"], "meaning": "x", "name": "old-entry", "parameters": [],
                                        "returns": ["undefined"], "tests": [TEST], "withdrawn": 1, "world": "main"}]


if __name__ == "__main__":
    revision = 2 if '--revision-2' in sys.argv[2:] else 1
    variant.write(variant.validated(lambda d: change(d, revision, '--cells' in sys.argv[2:], '--named-stores' in sys.argv[2:])), sys.argv[1])
