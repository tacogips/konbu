"""Record a named Raven search and keep inconclusive evidence across cold runs."""
from pathlib import Path
import hashlib
import json
import os
import time

import tool_identity
from verification import digest, lock, raven_revision, evidence_store


def identity(root, files, command, limit):
    # Never include the output directory in a model's identity. The collector
    # already follows all local imports, including the extracted Odin model.
    args = list(command)
    path = Path(args[1])
    base = path.parent
    spec = dict(raven=raven_revision(root), limit=limit,
                files=sorted((os.path.relpath(p, base), h) for p, h in files),
                engine=tool_identity.identity(Path(args[0])), options=[args[0].split("/")[-1], path.name, *args[2:]],
                tools={k: v for k, v in os.environ.items() if k.startswith("RAVEN_TOOL_")})
    override = os.environ.get("RAVEN_TOOL_QUINT")
    if override and Path(override).is_file():
        spec["quint_override"] = digest(Path(override))
    return hashlib.sha256(json.dumps(spec, sort_keys=True).encode()).hexdigest(), spec


def native_record_path(store, key):
    return store / "quint" / f"{key}.json"


def bounded_record_path(store, key):
    return store / "quint" / f"{key}.bounded.json"


def write_bounded_record(store, key, record):
    quint_dir = store / "quint"
    quint_dir.mkdir(parents=True, exist_ok=True)
    path = bounded_record_path(store, key)
    with lock(native_record_path(store, key).with_suffix(".lock")):
        temporary = path.with_suffix(".tmp")
        temporary.write_text(json.dumps(record, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        temporary.replace(path)
    return path


def remove_bounded_record(store, key):
    quint_dir = store / "quint"
    if not quint_dir.is_dir():
        return
    path = bounded_record_path(store, key)
    with lock(native_record_path(store, key).with_suffix(".lock")):
        path.unlink(missing_ok=True)


def search(root, files, command, limit, run, classify, *, cold=False):
    key, inputs = identity(root, files, command, limit)
    store = evidence_store(root) / "quint"
    store.mkdir(parents=True, exist_ok=True)
    record = store / f"{key}.json"
    with lock(record.with_suffix(".lock")):
        if record.is_file():
            try:
                prior = json.loads(record.read_text())
            except (OSError, json.JSONDecodeError):
                prior = None
            if (
                isinstance(prior, dict)
                and "result" in prior
                and isinstance(prior.get("log"), str)
                and bool(prior["log"])
                and "log_hash" in prior
            ):
                log = Path(prior["log"])
                if prior["result"] == "no verdict" or (prior["result"] == "passed" and not cold):
                    if log.is_file() and digest(log) == prior["log_hash"]:
                        try:
                            payload = json.loads(log.read_text())
                            if isinstance(payload, list) and len(payload) == 5:
                                return tuple(payload)
                        except (OSError, json.JSONDecodeError):
                            pass
                    if prior["result"] == "no verdict":
                        return 3, "", f"no verdict, prior log missing or damaged: {log}", None, ""
        start = time.monotonic()
        result = run()
        log = store / f"{key}-{time.time_ns()}.log"
        log.write_text(json.dumps(result))
        row = dict(hash=key, inputs=inputs, result=classify(result), log=str(log),
                   log_hash=digest(log), elapsed=time.monotonic()-start)
        temporary = record.with_suffix(".tmp")
        temporary.write_text(json.dumps(row))
        temporary.replace(record)
        with (store / "runs.jsonl").open("a") as out:
            out.write(json.dumps(row) + "\n")
        return result
