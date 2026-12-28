#!/usr/bin/env python3
"""Kill only children created here, under this test's private loopback root."""
import hashlib
import json
from pathlib import Path
import signal
import subprocess
import sys
import time

ROOT = Path(sys.argv[1]).resolve()
PROBE = ROOT / "probe"
if ROOT.parent != (Path.cwd() / ".build").resolve() or not ROOT.name.startswith("transport-run."):
    raise RuntimeError("refusing non-fixture path")
if not PROBE.is_file() or PROBE.is_symlink():
    raise RuntimeError("a test-only probe executable is required")

ITEM = json.loads((ROOT / "session.json").read_bytes())["tail"]
TOTAL = ITEM["size"]


def check(value, failure):
    if not value:
        raise RuntimeError(failure)


def args(phase, scenario):
    return [PROBE, ROOT, phase, scenario]


def read(path):
    return json.loads(path.read_bytes())


def checked_run(phase, scenario, expected):
    run = subprocess.run(args(phase, scenario), capture_output=True, text=True, timeout=30)
    if run.returncode != 0:
        print("child return=", run.returncode, "stage=", phase, "scenario=", scenario)
        for line in run.stdout.splitlines():
            if line.startswith("isolated transfer failed"):
                print(line)
        path = ROOT / ("stats-" + phase + "-" + scenario + ".json")
        if path.exists():
            print("counters", read(path))
        print("staged", [p.suffix for p in (ROOT / scenario / "stage").iterdir()])
    check(run.returncode == 0 and expected in run.stdout, "failed isolated " + phase + " for " + scenario)


def history(area):
    rows = list((area / "history").glob("*/*.json"))
    check(len(rows) == 1, "expected one durable task")
    return rows[0]


def check_redacted(path):
    text = path.read_text(encoding="utf-8")
    for secret in ["lease=", "generation=", "Authorization", "github.com", "Scoped ", "fixture-only-no-credential"]:
        check(secret not in text, "unredacted journal data")


def stats(mode):
    path = ROOT / ("stats-" + mode + ".json")
    for _ in range(200):
        if path.exists():
            counts = read(path)
            if counts.get("active") == 0:
                return counts
        time.sleep(0.01)
    raise RuntimeError("server did not release a retired reader")


def resume(scenario):
    area = ROOT / scenario
    stage = area / "stage"
    journal = stage / (".review-" + ITEM["oid"] + ".ranges") / "identity.json"
    body = journal.parent / "body.bin"
    job = history(area)
    job_id = read(job)["id"]
    check(not (stage / "original").exists(), "incomplete output was visible")
    saved = read(journal)
    check(0 < saved["written"] < TOTAL and saved["version"] == 2, "partial progress was not saved")
    for entry in (job, journal):
        check_redacted(entry)
    retained = saved["written"]
    check(sum(item["end"] - item["from"] for item in saved["spans"]) == retained, "coverage mismatch")
    with body.open("rb") as stream:
        for entry in saved["spans"]:
            stream.seek(entry["from"])
            data = stream.read(entry["end"] - entry["from"])
            check(hashlib.sha256(data).hexdigest() == entry["sha256"], "bad receipt at SIGKILL")
    if scenario == "corrupt":
        span = saved["spans"][0]
        check(len(saved["spans"]) > 1, "no independent interval")
        before = body.stat()
        with body.open("r+b") as stream:
            stream.seek(span["from"])
            byte = stream.read(1)[0]
            stream.seek(span["from"])
            stream.write(bytes([byte ^ 1]))
        check(before.st_ino == body.stat().st_ino and before.st_size == body.stat().st_size, "not in place")
        retained -= span["end"] - span["from"]
    elif scenario == "oversized":
        journal.write_bytes(b"\x00" * (1 << 20))
        retained = 0
    elif scenario == "validator":
        retained = 0
    checked_run("resume", scenario, "interrupted task reopened and verified")
    counts = stats("resume-" + scenario)
    check(counts.get("batch") == counts.get("probe") == 1, "unexpected authorization or probe count")
    check(counts.get("transferred") == TOTAL - retained + 1, "retransmitted bytes outside the missing intervals")
    check(not any(counts.get(k) for k in ["invalidLease", "authFailure", "validatorFailure"]), "stale credentials")
    row = read(history(area))
    check(row["id"] == job_id and row["state"] == "completed", "replaced task")
    check_redacted(job)
    check(not list(job.parent.glob("*.lock")), "retained task lease after restart")
    output = stage / "original"
    check(hashlib.sha256(output.read_bytes()).hexdigest() == ITEM["oid"], "output mismatch")
    print(f"SIGKILL {scenario}: persisted={saved['written']} verified={retained} "
          f"resumed={counts['transferred'] - 1} probe=1 size={TOTAL} same-task=yes digest=ok")


def main():
    children = {}
    try:
        for case in ("intact", "corrupt", "oversized", "validator"):
            children[case] = subprocess.Popen(args("crash", case), stdin=subprocess.DEVNULL,
                                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        deadline = time.monotonic() + 20
        for case, child in children.items():
            journal = ROOT / case / "stage" / (".review-" + ITEM["oid"] + ".ranges") / "identity.json"
            while time.monotonic() < deadline:
                check(child.poll() is None, "worker unexpectedly exited before checkpoint")
                if journal.exists() and read(journal)["written"] > 0:
                    break
                time.sleep(0.01)
            else:
                raise RuntimeError("missing partial checkpoint")
            if case == "intact":
                checked_run("collide", case, "exclusive task lease preserved")
                check(not (ROOT / "stats-collide-intact.json").exists(), "second process made network calls")
            child.kill()
            check(child.wait(timeout=5) == -signal.SIGKILL, "worker did not terminate via SIGKILL")
            check(stats("crash-" + case).get("disconnected", 0) > 0, "no interrupted TLS stream")
        print("SIGKILL isolated workers=4, live second writer blocked before Batch")
        for case in children:
            resume(case)
    finally:
        for child in children.values():
            if child.poll() is None:
                child.kill()
                child.wait(timeout=5)


if __name__ == "__main__":
    main()
