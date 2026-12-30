"""Record focused checks in Raven storage. Invoke from the checkout root."""
import argparse
import contextlib
import fcntl
import functools
import hashlib
import importlib.util
import json
import os
from pathlib import Path
from raven_output import output as raven_output
import signal
import subprocess
import sys
import time

SKIP = {".git", ".raven", ".mise", "__pycache__", "_apalache-out", ".DS_Store"}


def digest(path):
    with path.open("rb") as stream:
        value = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(chunk)
        return value.hexdigest()


def evidence_store(root):
    override = os.environ.get("KONBU_EVIDENCE_DIR", "").strip()
    if override:
        return Path(override)
    local = raven_output(root) / "workflow"
    # Lanes share logs, signatures and two resource slots through the gate.
    pointer = local / "evidence-root"
    return Path(pointer.read_text().strip()) if pointer.is_file() else local / "evidence"


@functools.lru_cache(maxsize=1)
def coverage_module():
    # Use the same transitive dependency rules as the coverage verifier.
    spec = importlib.util.spec_from_file_location("konbu_coverage", Path(__file__).with_name("coverage.py"))
    coverage = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(coverage)
    return coverage


def formal_inputs(root, name):
    coverage = coverage_module()
    if name.endswith(".qnt"):
        files, missing = coverage.collect_quint_files(root, name)
        if missing:
            raise FileNotFoundError(missing)
    else:
        files, _ = coverage.collect_lean_files(root, name)
    return dict(files)


def inputs(root, paths):
    result = {}
    for name in paths:
        path = root / name
        if not path.exists():
            raise FileNotFoundError(path)
        if path.is_file():
            if name.endswith((".qnt", ".lean")):
                result.update(formal_inputs(root, name))
            else:
                result[name] = digest(path)
            continue
        for folder, dirs, names in os.walk(path):
            here = Path(folder).relative_to(root)
            dirs[:] = sorted(d for d in dirs if d not in SKIP and
                             str(here / d) not in {"bin", ".riela/retention", "vendor/raven",
                                                   "design-docs/reviews", "impl-plans/progress"})
            for leaf in sorted(names):
                rel = here / leaf
                if leaf in SKIP or rel.suffix in {".pyc", ".olean"}:
                    continue
                if name == "." and rel != Path(".riela/workflows/konbu-ime/gate.py") and (rel.parts[0] in {"impl-plans", "design-docs", ".riela"}
                                    or rel in {Path("AGENTS.md"), Path("README.md")}):
                    continue
                file = root / rel
                if file.is_file():
                    result[str(rel)] = digest(file)
    return result


def raven_revision(root):
    return subprocess.check_output(
        ["git", "-C", "vendor/raven", "rev-parse", "HEAD"], cwd=root, text=True).strip()


def fingerprint(root, paths, command, limit):
    revision = raven_revision(root)
    declared = inputs(root, paths)
    for config in ("mise.toml", "mise.lock", "lean-toolchain"):
        if (root / config).is_file():
            declared[config] = digest(root / config)
    spec = dict(command=command, limit=limit, raven=revision, inputs=declared,
                options={k: v for k, v in os.environ.items()
                         if k.startswith(("RAVEN_TOOL_", "ODIN_CHECK_", "KONBU_ACC_"))})
    key = hashlib.sha256(json.dumps(spec, sort_keys=True).encode()).hexdigest()
    return key, spec


@contextlib.contextmanager
def lock(path, mode=fcntl.LOCK_EX):
    with path.open("a") as handle:
        fcntl.flock(handle, mode)
        yield


@contextlib.contextmanager
def slot(store, alone):
    # Exclusive checks may themselves use two workers. A killed job retries alone.
    if os.environ.get("KONBU_PARENT_EXCLUSIVE") == str(store.resolve()):
        yield
        return
    with lock(store / "heavy.lock", fcntl.LOCK_EX if alone else fcntl.LOCK_SH):
        if alone:
            yield
            return
        with contextlib.ExitStack() as stack:
            while True:
                for i in range(2):
                    try:
                        stack.enter_context(lock(store / f"slot-{i}", fcntl.LOCK_EX | fcntl.LOCK_NB))
                    except BlockingIOError:
                        continue
                    yield
                    return
                time.sleep(0.25)


def execute(command, cwd, out, limit, **env):
    child = subprocess.Popen(command, cwd=cwd, stdout=out, stderr=subprocess.STDOUT,
                             start_new_session=True, stdin=subprocess.DEVNULL,
                             env=dict(os.environ, MISE_JOBS="2", **env))
    def interrupt(*_):
        raise SystemExit(143)
    old = {s: signal.signal(s, interrupt) for s in (signal.SIGTERM, signal.SIGHUP)}
    try:
        return child.wait(timeout=limit)
    except subprocess.TimeoutExpired:
        return None
    finally:
        with contextlib.suppress(ProcessLookupError):
            os.killpg(child.pid, signal.SIGKILL)
        child.wait()
        for sig, handler in old.items():
            signal.signal(sig, handler)


def run(root, store, command, paths, limit=180, reason="", alone=False, outputs=()):
    if not paths or not command:
        raise ValueError("Declare inputs and a command")
    if limit <= 0 or (limit > 180 and not reason.strip()):
        raise ValueError("A longer limit needs a written reason")
    key, spec = fingerprint(root, paths, command, limit)
    store.mkdir(parents=True, exist_ok=True)
    record = store / f"{key}.json"
    with lock(store / f"{key}.lock"):
        if fingerprint(root, paths, command, limit)[0] != key:
            raise ValueError("Inputs changed while waiting for verification")
        previous = json.loads(record.read_text()) if record.exists() else {}
        status = previous.get("result")
        if status == "no verdict" or (status == "killed" and previous["attempt"] == 2):
            return previous
        if (status == "passed" and Path(previous["log"]).is_file()
                and digest(Path(previous["log"])) == previous.get("log_hash") and all(
                (root / p).is_file() and previous.get("outputs", {}).get(p) == digest(root / p)
                for p in outputs)):
            return previous
        for attempt in range(2 if status == "killed" else 1, 3):
            log = store / f"{key}-{time.time_ns()}.log"
            with slot(store, alone or attempt == 2), log.open("w") as out:
                if fingerprint(root, paths, command, limit)[0] != key:
                    raise ValueError("Inputs changed while waiting for a slot")
                print(key, file=out, flush=True)
                env = {"KONBU_PARENT_EXCLUSIVE": str(store.resolve())} if alone or attempt == 2 else {}
                try:
                    code = execute(command, root, out, limit, **env)
                except OSError as error:
                    print(error, file=out)
                    code = 127
            result = "passed" if code == 0 else "failed"
            message = log.read_text(errors="replace").lower().replace("no-verdict", "no verdict")
            if code in (None, 124) or (code and "quint" in command and any(word in message for word in
                    ("no verdict", "timed out", "timeout expired"))) or (
                    code == 3 and "quint" in command):
                result = "no verdict"
            elif code in (-signal.SIGKILL, 137):
                result = "killed"
            if result == "passed" and "apalache" in command and "verify" in command:
                if "The outcome is: NoError" not in log.read_text() or "[ok] No violation found" not in log.read_text():
                    result = "failed"
            if result == "passed" and (fingerprint(root, paths, command, limit)[0] != key or
                                       any(not (root / p).is_file() for p in outputs)):
                result = "stale"
            row = dict(**spec, hash=key, reason=reason, result=result, exit=code, attempt=attempt,
                       log=str(log.resolve()), log_hash=digest(log), finished=time.time(),
                       outputs={p: digest(root / p) for p in outputs if (root / p).is_file()})
            with (store / "runs.jsonl").open("a") as history:
                history.write(json.dumps({k: row[k] for k in (
                    "hash", "result", "attempt", "log", "finished", "limit", "reason", "raven"
                )}) + "\n")
            temp = record.with_suffix(".tmp")
            temp.write_text(json.dumps(row, sort_keys=True))
            temp.replace(record)
            if result != "killed":
                break
        return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", action="append", required=True, help="file or tree, include transitive imports")
    parser.add_argument("--output", action="append", default=[])
    parser.add_argument("--limit", type=int, default=180)
    parser.add_argument("--reason", default="")
    parser.add_argument("--alone", action="store_true")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.command[:1] != ["--"] or len(args.command) < 2:
        parser.error("use -- COMMAND ARG...")
    root = Path.cwd()
    home = raven_output(root)
    if not home.is_dir():
        parser.error("prepare Raven storage first")
    row = run(root, evidence_store(root), args.command[1:], args.input,
              args.limit, args.reason, args.alone, args.output)
    print(row["result"], row["hash"], row["log"])
    if row["result"] == "no verdict":
        return 124
    return 0 if row["result"] == "passed" else 1


if __name__ == "__main__":
    sys.exit(main())
