#!/usr/bin/env python3
# platform: host-agnostic -- python 2.7, which is all the guest has, and python3
# spec: guest-stage1.sh, guest-baseline.sh -- what they compute and print; every verdict is electron/tests/probes/verify.py's
#       judge_stage1, on the lines this prints
"""usage: stage1.py part NAME=TEXT|NAME:=JSON...    print one ELECTRON-PROBE line of mode stage1
       stage1.py trace DIR                       exit 2, saying why, when the trace in DIR is incomplete
       stage1.py varying PASSES                  the lanes that are not the same in every complete pass
       stage1.py compare SET BEFORE AFTER LIST   whether AFTER's traces are BEFORE's; LIST names the varying lanes
       stage1.py details SET BEFORE AFTER        whether AFTER's checks have BEFORE's results and detail texts
       stage1.py raw LEDGER NAME DIR             print DIR's trace so that a job log holds it
       stage1.py read LOG OUT                    write every trace LOG holds to OUT/NAME, a directory this makes
       stage1.py verdict LOG                     judge LOG's lines, and exit 0 only on PASS

PASSES, BEFORE and AFTER are directories guest-baseline.sh passes wrote: one numbered directory for each pass, with its
trace and checks.json, and "complete", which lists the numbers of the complete ones.
raw prints at most 25 MB in all, counted in the file LEDGER (STAGE1_RAW_LIMIT, in bytes, replaces that). What does not fit
is named as dropped, except that the first trace is always printed whole. read is for the machine the log was fetched to:
it takes a log with or without what GitHub puts before each line, checks every trace against its SHA-256, and exits 1 if
any is damaged or there is none.
"""
import base64
import hashlib
import io
import json
import os
import re
import sys
import tarfile

HERE = os.path.dirname(os.path.abspath(__file__))
# beside this file where build/build-electron-probes.sh copies it, else in the checkout
sys.path[:0] = [HERE, os.path.join(HERE, os.pardir, "trace"), os.path.join(HERE, os.pardir),
                os.path.join(HERE, os.pardir, "probes")]
sys.dont_write_bytecode = True
import trace_compare  # noqa: E402

MARK = "ELECTRON-PROBE "
RAW = "RAW-TRACE "
SHOWN = 20
KEPT = ("fd3.out", "fd3.in", "bridge.jsonl", "crash.txt", "error.txt", "checks.json")
WIDTH = 1000


def say(text):
    """Prints TEXT in ASCII: python 2.7 cannot print anything else to a pipe."""
    print(text.encode("ascii", "backslashreplace").decode("ascii"))


def part(which, **fields):
    print(MARK + json.dumps(dict(fields, mode="stage1", part=which), sort_keys=True))


def complete(directory):
    """[(number, path)] of the complete passes in DIRECTORY."""
    try:
        with open(os.path.join(directory, "complete")) as listed:
            return [(int(line), os.path.join(directory, line.strip())) for line in listed]
    except EnvironmentError:
        return []


def do_part(arguments):
    fields = {}
    for argument in arguments:
        name, text = argument.split("=", 1)
        if name.endswith(":"):
            fields[name[:-1]] = json.loads(text)
        else:
            fields[name] = text if isinstance(text, type(u"")) else text.decode("utf-8", "replace")
    part(fields.pop("part"), **fields)
    return 0


def do_trace(directory):
    _, wrong = trace_compare.read_passes([directory])
    for reason in wrong:
        # read_passes names the directory first
        say(reason[len(directory) + 2:])
    return 2 if wrong else 0


def do_varying(directory):
    passes = complete(directory)
    read, wrong = trace_compare.read_passes([path for _, path in passes])
    if wrong or len(read) < 2:
        part("varying", status="incomplete", reason="; ".join(wrong) or "%d complete pass(es)" % len(read))
        return 2
    found = trace_compare.varying_lanes(read)
    for lane in found:
        say("stage1 varying lane: %s" % lane)
    for lane in found[:SHOWN]:
        first = [exact for exact, _ in read[0].get(lane, [])]
        for (number, _), one in list(zip(passes, read))[1:]:
            if [exact for exact, _ in one.get(lane, [])] != first:
                say("stage1 varying lane %s: pass %d against pass %d: %s" % (
                    lane, number, passes[0][0], trace_compare.difference(read[0].get(lane, []), one.get(lane, []))))
                break
    part("varying", status="ok", passes=[number for number, _ in passes], lanes=found,
         of=len(trace_compare.every_lane(read)), share=trace_compare.share(read, found))
    return 0


def do_compare(name, before, after, listing):
    with open(listing) as opened:
        varying = set(line.strip() for line in opened if line.strip() and not line.startswith("#"))
    old, wrong = trace_compare.read_passes([path for _, path in complete(before)])
    new, more = trace_compare.read_passes([path for _, path in complete(after)])
    wrong += more
    if wrong or not old or not new:
        part("compare", set=name, status="incomplete", reason="; ".join(wrong) or "no complete pass on one side")
        return 2
    differences = trace_compare.compare(old, new, varying)
    for line in differences[:SHOWN]:
        say("stage1 %s traces: %s" % (name, line))
    part("compare", set=name, status="ok", differences=len(differences))
    return 0


def checks_of(directory):
    found = []
    for _, path in complete(directory):
        with io.open(os.path.join(path, "checks.json"), encoding="utf-8") as opened:
            found.append(json.load(opened))
    return found


def do_details(name, before, after):
    old, new = checks_of(before), checks_of(after)
    if not old or not new:
        part("details", set=name, status="incomplete", reason="no complete pass on one side")
        return 2
    differences = []
    for check in sorted(set(check for one in old + new for check in one)):
        was = [one.get(check, {}) for one in old]
        values = set(one.get("value") for one in was)
        details = set(one.get("detail") for one in was)
        for number, one in enumerate(new, 1):
            now = one.get(check, {})
            # a detail that differs among the before passes themselves says nothing
            if now.get("value") not in values or len(details) == 1 and now.get("detail") not in details:
                differences.append("%s: after pass %d: was %s and is %s" % (
                    check.replace("\t", " / "), number, json.dumps(was[0], sort_keys=True), json.dumps(now, sort_keys=True)))
    for line in differences[:SHOWN]:
        say("stage1 %s checks: %s" % (name, line))
    part("details", set=name, status="ok", differences=len(differences))
    return 0


def do_raw(ledger, name, directory):
    limit = int(os.environ.get("STAGE1_RAW_LIMIT", 25 * 1000 * 1000))
    packed = io.BytesIO()
    archive = tarfile.open(fileobj=packed, mode="w:bz2")
    held = [kept for kept in KEPT if os.path.isfile(os.path.join(directory, kept))]
    for kept in held:
        archive.add(os.path.join(directory, kept), arcname=kept)
    archive.close()
    data = packed.getvalue()
    text = base64.b64encode(data).decode("ascii")
    lines = ["%sDATA %s %d %s" % (RAW, name, number, text[at:at + WIDTH])
             for number, at in enumerate(range(0, len(text), WIDTH), 1)]
    size = sum(len(line) + 1 for line in lines)
    used = 0
    if os.path.exists(ledger):
        with open(ledger) as opened:
            used = int(opened.read())
    if not held or used and used + size > limit:
        part("raw", name=name, status="dropped" if held else "empty", bytes=size)
        return 0
    with open(ledger, "w") as opened:
        opened.write("%d\n" % (used + size))
    print("%sBEGIN %s" % (RAW, json.dumps({"name": name, "lines": len(lines), "sha256": hashlib.sha256(data).hexdigest()},
                                          sort_keys=True)))
    for line in lines:
        print(line)
    print("%sEND %s" % (RAW, name))
    part("raw", name=name, status="printed", bytes=size)
    return 0


def do_read(log, out):
    begun, lines, ended = {}, {}, set()
    with io.open(log, encoding="utf-8", errors="replace") as opened:
        for line in opened:
            words = line.partition(RAW)[2].strip().split(" ", 1)
            if words[0] == "BEGIN" and words[1].startswith("{"):
                about = json.loads(words[1])
                begun[about["name"]] = about
            elif words[0] == "DATA" and words[1].count(" ") == 2:
                name, number, text = words[1].split(" ")
                lines.setdefault(name, {})[number] = text
            elif words[0] == "END":
                ended.add(words[1])
    bad = 0
    os.makedirs(out)
    for name in sorted(begun):
        about, held = begun[name], lines.get(name, {})
        try:
            if not re.match(r"^[a-z0-9][a-z0-9-]*$", name):
                raise ValueError("odd name")
            data = base64.b64decode("".join(held[str(number)] for number in range(1, about["lines"] + 1)).encode("ascii"))
            if name not in ended or hashlib.sha256(data).hexdigest() != about["sha256"]:
                raise ValueError("not the bytes its SHA-256 names")
        except KeyError as missing:
            print("%s: damaged: no line %s" % (name, missing))
            bad = 1
            continue
        except (TypeError, ValueError) as reason:
            print("%s: damaged: %s" % (name, reason))
            bad = 1
            continue
        archive = tarfile.open(fileobj=io.BytesIO(data), mode="r:bz2")
        directory = os.path.join(out, name)
        os.mkdir(directory)
        for kept in KEPT:
            if kept in archive.getnames():
                with open(os.path.join(directory, kept), "wb") as written:
                    written.write(archive.extractfile(kept).read())
        say("%s: %s" % (name, " ".join(sorted(os.listdir(directory)))))
    if not begun:
        print("no raw trace in %s" % log)
    return 1 if bad or not begun else 0


def do_verdict(log):
    import verify
    found = []
    with io.open(log, encoding="utf-8", errors="replace") as opened:
        for line in opened:
            text = line.partition(MARK)[2].strip()
            if text.startswith("{"):
                try:
                    found.append(json.loads(text))
                except ValueError:
                    found.append({"mode": "stage1", "part": "unreadable"})
    verdict = verify.judge_stage1([one for one in found if one.get("mode") == "stage1"])
    if [one for one in found if one.get("mode") == "trace-hooks"]:
        verdict = "FAIL the trace hooks failed; " + verdict
    say("stage1 verdict in the guest: %s" % verdict)
    return 0 if verdict.split()[0] == "PASS" else 1


COMMANDS = {"trace": (do_trace, 1), "varying": (do_varying, 1), "compare": (do_compare, 4), "details": (do_details, 3),
            "raw": (do_raw, 3), "read": (do_read, 2), "verdict": (do_verdict, 1)}


def main(arguments):
    if arguments[:1] == ["part"]:
        return do_part(arguments[1:])
    run, count = COMMANDS.get(arguments[0] if arguments else None, (None, 0))
    if not run or len(arguments) != count + 1:
        sys.exit(__doc__)
    return run(*arguments[1:])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
