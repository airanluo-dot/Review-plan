#!/usr/bin/env python3
"""Check repository fixtures AND real Swift output without fetching external references."""
from __future__ import annotations

import base64
import collections
import copy
import hashlib
import json
import sys
from pathlib import Path, PurePosixPath
from uuid import UUID

import jsonschema
import openapi_spec_validator

BASE = Path(__file__).resolve().parents[1]
SYNC = BASE / "Docs/Sync"
EXAMPLES = SYNC / "examples"
RAW = EXAMPLES / "protocol-fixtures"


def ensure(ok, description):
    if not ok:
        raise ValueError(description)


def distinct(pairs):
    output = {}
    for name, value in pairs:
        ensure(name not in output, "Duplicate JSON key")
        output[name] = value
    return output


def parse(data):
    return json.loads(data, object_pairs_hook=distinct)


def read(path):
    return parse(path.read_bytes())


def local_refs(value):
    if isinstance(value, dict):
        for key, child in value.items():
            if key in ("$ref", "$dynamicRef"):
                ensure(isinstance(child, str) and child.startswith("#/"), "External reference not permitted")
            local_refs(child)
    elif isinstance(value, list):
        for item in value:
            local_refs(item)


def schema_validators():
    validators = {}
    for path in sorted((SYNC / "schemas").glob("*.schema.json")):
        schema = read(path)
        local_refs(schema)
        cls = jsonschema.Draft202012Validator
        cls.check_schema(schema)
        validators[path.name.split(".")[0]] = cls(schema, format_checker=jsonschema.FormatChecker())
    ensure(set(validators) == {"vault", "asset-registry", "file-time", "tombstone", "restore",
                               "intake", "personal-record"}, "Schema coverage changed")
    return validators


def case_fixtures():
    yield "vault", read(EXAMPLES / "vault/reviewplan-vault.json")
    for path in (EXAMPLES / "vault/sync/assets").glob("*.json"):
        yield "asset-registry", read(path)
    for name, filename in [("file-time", "file-time"), ("tombstone", "tombstone"),
                           ("restore", "restore"), ("asset-registry", "asset-registry-lfs"),
                           ("intake", "intake-claimed"), ("intake", "intake-consumed")]:
        yield name, read(RAW / (filename + ".json"))
    for path in sorted((EXAMPLES / "personal").glob("*/*.json")):
        yield "personal-record", read(path)


def check_semantics(payloads):
    old = read(RAW / "tombstone.json")
    restored = read(RAW / "restore.json")
    ensure(old["deletionId"] == restored["restoresDeletionId"], "Wrong cause for restore")
    ensure(all(old[key] == restored[key] for key in ["entityId", "entityKind", "vaultId"]), "Wrong restored identity")
    a, b = read(RAW / "intake-claimed.json"), read(RAW / "intake-consumed.json")
    ensure(all(a[key] == b[key] for key in ["vaultId", "intakeId", "sourceCommit", "sourceEntries"]),
           "Inconsistent synthetic intake")
    expected = {"entries", "boards", "positions", "review-events", "time-overrides"}
    ensure(set(p.parent.name for p in (EXAMPLES / "personal").glob("*/*.json")) == expected, "Missing examples")
    ensure(sum(1 for name, _ in payloads if name == "personal-record") == 5, "Incomplete state fixtures")
    binary = (RAW / "lfs-original.txt").read_bytes()
    pointer = (RAW / "lfs.pointer").read_bytes()
    ensure(pointer == lfs_pointer(binary), "Example LFS object bytes differ")
    registry = read(RAW / "asset-registry-lfs.json")
    ensure(registry["attachments"][0]["storage"]["lfsOid"] == hashlib.sha256(binary).hexdigest(),
           "Example LFS registry differs")


def lfs_pointer(data):
    return ("version https://git-lfs.github.com/spec/v1\n"
            f"oid sha256:{hashlib.sha256(data).hexdigest()}\nsize {len(data)}\n").encode()


def git_oid(data):
    return hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest()


def reject_fixtures(fixtures, validators):
    invalid = []
    for category, record in fixtures:
        invalid.append((category, {**record, "schemaVersion": 2}))
        identity = {"vault": "vaultId", "asset-registry": "lessonId", "intake": "intakeId"}.get(category, "entityId")
        invalid.append((category, {**record, identity: "wrong"}))
        if category == "personal-record":
            invalid.append((category, {**record, "accessToken": "not-a-token"}))
        if category == "file-time":
            for field, value in [("modifiedNanos", -1), ("modifiedNanos", 10**9), ("modifiedSeconds", 1.25)]:
                invalid.append((category, {**record, field: value}))
        if category == "asset-registry":
            for value in ("../path", "/absolute", "附件/../file.txt", "附件/tmp%2fname.txt", "附件//file"):
                bad = copy.deepcopy(record)
                bad["attachments"][0]["relativePath"] = value
                invalid.append((category, bad))
        if category == "intake":
            bad = copy.deepcopy(record)
            bad["sourceEntries"][0]["claimedRelativePath"] = "original/../../outside"
            invalid.append((category, bad))
    for category, value in invalid:
        ensure(not validators[category].is_valid(value), "Accepted malformed " + category)
    return len(invalid)


def native_records(wire, validators):
    counts = collections.Counter()
    observed = set()
    statuses = {}
    originals = wire["originals"]
    for stage in ("claimed", "published"):
        files = wire[stage]
        lessons = {}
        for name, raw in files.items():
            path = PurePosixPath(name)
            ensure(not path.is_absolute() and ".." not in path.parts, "Not a relative name")
            if name.endswith("/review.json") and len(path.parts) == 5:
                lessons[parse(raw)["id"].lower()] = str(path.parent)
        for name, raw in files.items():
            parts = name.split("/")
            if name == "reviewplan-vault.json":
                kind = "vault"
            elif parts[0] == "state":
                kind = "personal-record"
                observed.add(parts[1])
            elif parts[0] == "sync":
                kind = {"file-times": "file-time", "assets": "asset-registry", "tombstones": "tombstone",
                        "restores": "restore", "intake": "intake"}[parts[1]]
            elif parts[0] == "inbox" and parts[-1] == "intake.json":
                kind = "intake"
            else:
                continue
            record = parse(raw)
            validators[kind].validate(record)
            counts[kind] += 1
            if kind == "personal-record":
                validator = validators[kind]
                definitions = validator.schema["$defs"]
                narrowed = {"$defs": definitions, "$ref": "#/$defs/" + parts[1]}
                validator.evolve(schema=narrowed).validate(record)
                ensure(str(UUID(record["entityId"])) == PurePosixPath(name).stem.lower(), "Wrong state filename")
            elif kind == "file-time":
                ensure(str(UUID(record["entityId"])) == PurePosixPath(name).stem.lower(), "Wrong timestamp filename")
            elif kind == "intake":
                statuses[stage] = record
                if record["status"] == "claimed":
                    for source in record["sourceEntries"]:
                        path = f'inbox/{record["intakeId"]}/{source["claimedRelativePath"]}'
                        ensure(git_oid(files[path]) == source["gitBlobOid"], "Wrong arrival source")
                        ensure(len(files[path]) == source["byteLength"], "Wrong pointer length")
            elif kind == "asset-registry":
                root = lessons[record["lessonId"].lower()]
                for item in record["attachments"]:
                    data = files[root + "/" + item["relativePath"]]
                    storage = item["storage"]
                    if storage["kind"] == "git":
                        ensure(git_oid(data) == storage["gitBlobOid"], "Wrong Git hash")
                    else:
                        original = originals[storage["lfsOid"]]
                        ensure(data == lfs_pointer(original), "Wrong LFS pointer")
                        data = original
                    ensure(len(data) == item["byteLength"], "Wrong original length")
                    ensure(hashlib.sha256(data).hexdigest() == item["contentHash"]["hex"], "Wrong content hash")
                    counts[storage["kind"]] += 1
    ensure(statuses["claimed"]["intakeId"] == statuses["published"]["intakeId"], "Wrong receipt")
    ensure(statuses["published"]["status"] == "consumed", "Missing consumed receipt")
    ensure(len(observed) == 5 and set(validators).issubset(counts), "Expected all protocol families")
    ensure(counts["lfs"] and counts["git"], "Expected both original storage types")
    return dict(sorted(counts.items()))


def main(path):
    api = read(BASE / "Service/openapi.json")
    local_refs(api)
    openapi_spec_validator.validate(api)
    validators = schema_validators()
    fixtures = list(case_fixtures())
    for name, value in fixtures:
        validators[name].validate(value)
    check_semantics(fixtures)
    rejected = reject_fixtures(fixtures, validators)
    records = {stage: {key: base64.b64decode(value, validate=True) for key, value in files.items()}
               for stage, files in read(path).items()}
    counts = native_records(records, validators)
    print(f'CONTRACT_OK openapi={api["openapi"]} routes={len(api["paths"])} '
          f'schemas={len(validators)} fixtures={len(fixtures)} invalidRejected={rejected}')
    print("CONTRACT_SWIFT_TWO_SNAPSHOTS", json.dumps(counts, sort_keys=True))


if __name__ == "__main__":
    main(Path(sys.argv[1]))
