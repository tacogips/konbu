#!/usr/bin/env python3
"""Verify Lean and Quint coverage of konbu's core packages (design 15)."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import contextlib
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
from raven_output import output as raven_output
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
sys.path.insert(0, str(SCRIPT_DIR))
import odin_build  # noqa: E402
import odin_flags  # noqa: E402
import raven_manifest  # noqa: E402
import tool_identity  # noqa: E402
import quint_search
import verification

# Expose the adapter used by the coverage suite to integration preflight.
QUINT_BACKEND = "veil"

COV_RUNTIME_ODIN = """package cov

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"

foreign import libc "system:c"
foreign libc {
	atexit :: proc(fn: proc "c" ()) -> i32 ---
}

MAX_COUNTERS :: 8192

@(private="file")
g_hits: [MAX_COUNTERS]u64
@(private="file")
g_max_id: int = -1
@(private="file")
g_flushed: bool = false

hit :: proc(id: int) {
	if id >= 0 && id < MAX_COUNTERS {
		g_hits[id] += 1
		if id > g_max_id {
			g_max_id = id
		}
	}
}

cond :: proc(id: int, v: bool) -> bool {
	if v {
		hit(id)
	} else {
		hit(id + 1)
	}
	return v
}

@(private="file")
flush_impl :: proc() {
	if g_flushed {
		return
	}
	g_flushed = true
	path := os.get_env_alloc("KONBU_COV_OUT", context.allocator)
	if len(path) == 0 {
		return
	}
	defer delete(path)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "[")
	for i := 0; i <= g_max_id; i += 1 {
		if i > 0 {
			strings.write_string(&b, ",")
		}
		fmt.sbprintf(&b, "%d", g_hits[i])
	}
	strings.write_string(&b, "]\\n")
	_ = os.write_entire_file(path, transmute([]byte)strings.to_string(b))
}

@(private="file")
flush_atexit :: proc "c" () {
	context = runtime.default_context()
	flush_impl()
}

@(init)
register_flush :: proc "contextless" () {
	_ = atexit(flush_atexit)
}

@(fini)
flush_coverage :: proc "contextless" () {
	context = runtime.default_context()
	flush_impl()
}
"""


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_text(text: str) -> str:
    return sha256_bytes(text.encode("utf-8"))


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def atomic_write_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f"{path.name}.tmp.{os.getpid()}.{threading.get_ident()}")
    try:
        with tmp.open("wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
    finally:
        if tmp.exists():
            try:
                tmp.unlink()
            except OSError:
                pass


def atomic_write_json(path: Path, obj: dict) -> None:
    atomic_write_bytes(path, (json.dumps(obj, indent=2, sort_keys=True) + "\n").encode("utf-8"))


def sha256_dir(path: Path) -> str:
    h = hashlib.sha256()
    for p in sorted(path.rglob("*.odin")):
        if p.name.endswith("_test.odin"):
            continue
        h.update(str(p.relative_to(path)).encode("utf-8"))
        h.update(b"\0")
        h.update(p.read_bytes())
        h.update(b"\0")
    return h.hexdigest()


def base_env(extra: dict[str, str] | None = None) -> dict[str, str]:
    env = dict(os.environ)
    env["RAVEN_SPEC_ROOT"] = str(REPO_ROOT / odin_flags.RAVEN_SPEC_ROOT)
    bin_dir = str(REPO_ROOT / "bin")
    env["PATH"] = bin_dir + os.pathsep + env.get("PATH", os.defpath)
    if extra:
        env.update(extra)
    return env


ANSI_ESCAPE_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def strip_ansi(text: str) -> str:
    return ANSI_ESCAPE_RE.sub("", text)


def run_cmd(
    argv: list[str],
    *,
    cwd: Path = REPO_ROOT,
    env: dict[str, str] | None = None,
    timeout: int = 300,
) -> subprocess.CompletedProcess[str]:
    # Raven starts solver children. The entire search must stop at its deadline.
    with subprocess.Popen(argv, cwd=cwd, env=base_env(env), start_new_session=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as child:
        try:
            out, err = child.communicate(timeout=timeout)
        except BaseException:
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            child.communicate()
            raise
        return subprocess.CompletedProcess(argv, child.returncode, out, err)


def run_cmd_safe(
    argv: list[str],
    *,
    cwd: Path = REPO_ROOT,
    env: dict[str, str] | None = None,
    timeout: int = 300,
) -> tuple[int | None, str, str, str | None, str]:
    """Run a command, returning (rc, stdout, stderr, error_kind, error_msg)."""
    try:
        res = run_cmd(argv, cwd=cwd, env=env, timeout=timeout)
        return res.returncode, res.stdout or "", res.stderr or "", None, ""
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode("utf-8", errors="replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        err = exc.stderr.decode("utf-8", errors="replace") if isinstance(exc.stderr, bytes) else (exc.stderr or "")
        return None, out, err, "timeout", f"timed out after {timeout}s"
    except OSError as exc:
        return None, "", "", "start_failed", str(exc)


def verify_quint_invariant_violated(
    invariant_name: str,
    rc: int | None,
    stdout: str,
    stderr: str,
    error_kind: str | None,
    error_msg: str,
) -> tuple[bool, str, str]:
    """Check positive evidence that `quint run` violated `invariant_name`.

    Returns (violated, kind, detail) where kind is one of:
    'violated', 'not_violated', 'timeout', 'start_failed', 'crashed', 'no_evidence'.
    """
    if error_kind == "timeout":
        return False, "timeout", f"quint tool timed out: {error_msg}"
    if error_kind == "start_failed":
        return False, "start_failed", f"quint tool failed to start: {error_msg}"
    if rc == 0:
        return False, "not_violated", "invariant held (exit 0)"
    if rc is None or rc < 0:
        sig = -rc if rc is not None and rc < 0 else "unknown"
        return False, "crashed", f"quint tool crashed (signal {sig})"

    clean_out = strip_ansi(stdout)
    clean_err = strip_ansi(stderr)
    has_banner = "[violation] Found an issue" in clean_out
    has_err_line = "error: Invariant violated" in (clean_err + "\n" + clean_out)
    has_named_inv = re.search(
        rf"(?m)^\s*(?:❌|X|\[x\])\s+{re.escape(invariant_name)}\s*$",
        clean_out,
    ) is not None
    if has_banner and has_err_line and has_named_inv:
        return True, "violated", f"invariant {invariant_name} violated"

    detail = (clean_err.strip() or clean_out.strip())[:300]
    return (
        False,
        "no_evidence",
        f"quint exited {rc} without positive violation evidence for {invariant_name}: {detail}",
    )


def verify_apalache_succeeded(
    rc: int | None,
    stdout: str,
    stderr: str,
    error_kind: str | None,
    error_msg: str,
) -> tuple[bool, str, str]:
    """Verify positive evidence that `raven-quint verify` (Apalache) finished cleanly.

    Returns (ok, detail, reported_apalache_version).
    """
    if error_kind == "timeout":
        return False, f"timed out: {error_msg}", ""
    if error_kind == "start_failed":
        return False, f"failed to start: {error_msg}", ""
    if rc is None or rc < 0:
        sig = -rc if rc is not None and rc < 0 else "unknown"
        return False, f"crashed (signal {sig})", ""

    combined = strip_ansi((stdout or "") + "\n" + (stderr or ""))
    m_ver = re.search(r"#\s*APALACHE version:\s*([^\r\n]+)", combined)
    rep_ver = m_ver.group(1).strip() if m_ver else ""
    if rc != 0:
        return False, combined.strip()[:400], rep_ver

    has_no_error = "The outcome is: NoError" in combined
    has_ok_banner = "[ok] No violation found" in combined
    if not (has_no_error and has_ok_banner):
        return (
            False,
            f"Apalache exited 0 without complete verification confirmation "
            f"(NoError={has_no_error}, ok_banner={has_ok_banner}): {combined.strip()[:300]}",
            rep_ver,
        )
    return True, "NoError", rep_ver


APALACHE_VIOLATION_MARKERS = (
    "[violation] Found an issue",
    "error: found a counterexample",
    "The outcome is: Error",
    "The outcome is: Deadlock",
)


def verify_apalache_bounded_log(text: str) -> tuple[bool, str, str]:
    """Strict parser for a recorded Java (Apalache) bounded log.

    Rejects any violation indicator and requires complete NoError confirmation
    from verify_apalache_succeeded.
    """
    clean = strip_ansi(text or "")
    for marker in APALACHE_VIOLATION_MARKERS:
        if marker in clean:
            return False, f"Java bounded log reports a violation ({marker})", ""
    return verify_apalache_succeeded(0, text, "", None, "")


HEAVY_WORKERS = max(1, min(2, int(os.environ.get("KONBU_CHECK_WORKERS", "2"))))
APALACHE_WORKERS = HEAVY_WORKERS
APALACHE_SLOTS = threading.BoundedSemaphore(APALACHE_WORKERS)     # shared by mutants that are judged at the same time


def _raven_slot_dir() -> Path:
    override = os.environ.get("RAVEN_VERIFY_SLOT_DIR", "").strip()
    if override:
        return Path(override).expanduser()
    return Path.home() / ".cache" / "raven" / "verify-slots"


def _raven_slot_count() -> int:
    raw = os.environ.get("RAVEN_VERIFY_SLOTS", "").strip()
    if raw:
        try:
            return max(1, min(1024, int(raw)))
        except ValueError:
            pass
    cores = os.cpu_count() or 4
    return max(2, min(64, (min(cores, 104) * 5) // 8))


@contextlib.contextmanager
def raven_verify_slot():
    """Acquire one slot from Raven's shared verification slot pool (flock slot.N)."""
    slot_dir = _raven_slot_dir()
    count = _raven_slot_count()
    fd: int | None = None
    slot_path: Path | None = None
    try:
        slot_dir.mkdir(parents=True, exist_ok=True)
        while fd is None:
            for idx in range(count):
                cand = slot_dir / f"slot.{idx}"
                cand_fd = os.open(str(cand), os.O_RDWR | os.O_CREAT | os.O_CLOEXEC, 0o600)
                try:
                    fcntl.flock(cand_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    fd = cand_fd
                    slot_path = cand
                    break
                except BlockingIOError:
                    os.close(cand_fd)
            if fd is None:
                time.sleep(0.05)
    except OSError:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
        fd = None
        slot_path = None
    try:
        yield str(slot_path) if slot_path is not None else ""
    finally:
        if fd is not None:
            try:
                fcntl.flock(fd, fcntl.LOCK_UN)
            except OSError:
                pass
            try:
                os.close(fd)
            except OSError:
                pass


def _can_use_raven_verify(args: argparse.Namespace, project_root: Path) -> bool:
    if not (project_root / "raven.json").is_file():
        return False
    if not (REPO_ROOT / "bin" / "raven").is_file():
        return False
    if args.quint_bin != "quint":
        return False
    for env_key in (
        "RAVEN_TOOL_RAVEN_QUINT",
        "RAVEN_TOOL_RAVEN_LEAN",
        "RAVEN_TOOL_RAVEN_IR",
        "RAVEN_TOOL_QUINT",
    ):
        if os.environ.get(env_key, "").strip():
            return False
    return True


_RV_OK_RE = re.compile(
    r"^(ok|reused|FAIL)\s+(extraction|codegen|proof|definitions|build|model|check|refute|vectors|replay)\s+(\S+)(?:\s+\(([^)]*)\))?(?:\s+\(([0-9.]+)\s*s\))?\s*$"
)


def _run_raven_verify(project_root: Path, jobs: int, fresh: bool) -> dict:
    """Run `bin/raven verify` once and parse per-part statuses."""
    cmd = [str(REPO_ROOT / "bin" / "raven"), "verify", "--jobs", str(max(1, jobs))]
    if fresh:
        cmd.append("--fresh")
    ran_at = utc_now_iso()
    t0 = time.monotonic()
    # Preserve the caller's exact environment (not base_env's rewritten RAVEN_SPEC_ROOT/PATH)
    # so `mise run coverage` shares 100% of `bin/raven verify`'s content-addressed reuse store.
    rv_env = dict(os.environ)
    rv_env.setdefault("RAVEN_SPEC_ROOT", odin_flags.RAVEN_SPEC_ROOT)
    try:
        with subprocess.Popen(
            cmd,
            cwd=project_root,
            env=rv_env,
            start_new_session=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        ) as child:
            try:
                out, err = child.communicate(timeout=1800)
                rc, ek, em = child.returncode, None, ""
            except BaseException:
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                child.communicate()
                raise
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode("utf-8", errors="replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        err = exc.stderr.decode("utf-8", errors="replace") if isinstance(exc.stderr, bytes) else (exc.stderr or "")
        rc, ek, em = None, "timeout", "timed out after 1800s"
    except OSError as exc:
        rc, out, err, ek, em = None, "", "", "start_failed", str(exc)
    elapsed = round(time.monotonic() - t0, 2)
    clean_out = strip_ansi(out or "")
    clean_err = strip_ansi(err or "")

    extractions: dict[str, dict] = {}
    proofs: dict[str, dict] = {}
    codegens: dict[str, dict] = {}
    checks: dict[str, list[dict]] = {}
    refutes: dict[tuple[str, str], dict] = {}
    models: dict[str, list[dict]] = {}

    for line in clean_out.splitlines():
        m = _RV_OK_RE.match(line.strip())
        if not m:
            continue
        status_word, kind, path, detail, sec_str = m.groups()
        # Note: if there's only one (...) group and it matches `<num> s`, regex captures it in group 4.
        seconds = 0.0
        if sec_str is not None:
            seconds = float(sec_str)
        elif detail is not None:
            m_sec = re.fullmatch(r"([0-9.]+)\s*s", detail.strip())
            if m_sec:
                seconds = float(m_sec.group(1))
                detail = None
        info = {
            "ok": status_word in ("ok", "reused"),
            "reused": status_word == "reused",
            "status": "reused" if status_word == "reused" else ("ran" if status_word == "ok" else "failed"),
            "detail": detail or "",
            "seconds": round(seconds, 2),
            "ran_at": ran_at,
        }
        norm_path = Path(path).as_posix()
        if kind == "extraction":
            extractions[norm_path] = info
        elif kind == "proof":
            proofs[norm_path] = info
        elif kind == "codegen":
            codegens[norm_path] = info
        elif kind == "check":
            checks.setdefault(norm_path, []).append(info)
        elif kind == "model":
            models.setdefault(norm_path, []).append(info)
        elif kind == "refute" and detail:
            # detail format: "<witness>: simulator, then veil" or "<witness>: ..."
            w_name = detail.split(":", 1)[0].strip()
            if w_name:
                refutes[(norm_path, w_name)] = info

    return {
        "ok": ek is None and rc == 0,
        "rc": rc,
        "error_kind": ek,
        "error_msg": em,
        "elapsed": elapsed,
        "ran_at": ran_at,
        "stdout": clean_out,
        "stderr": clean_err,
        "extractions": extractions,
        "proofs": proofs,
        "codegens": codegens,
        "checks": checks,
        "refutes": refutes,
        "models": models,
    }


def run_apalache(argv: list[str], timeout: int) -> tuple:
    with APALACHE_SLOTS:
        return run_cmd_safe(argv, timeout=timeout)
CHECK_CACHE_SCHEMA_VERSION = 1
MUTANT_CACHE_SCHEMA_VERSION = 2
HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
ALLOWED_LEAN_ARTIFACT_SUFFIXES = (".olean", ".olean.server", ".olean.private", ".ir", ".ir.sig")
LEAN_ERROR_RE = re.compile(r"^(?P<path>.+?\.lean):(?P<line>\d+):(?P<col>\d+):\s*error(?:\([^)]*\))?:\s*(?P<msg>.*)$")
LEAN_INFRA_ERR_RE = re.compile(
    r"unknown module prefix|object file .* does not exist|file not found|cannot open file|unknown package",
    re.IGNORECASE,
)


def verify_apalache_mutant_result(
    invariant_name: str,
    rc: int | None,
    stdout: str,
    stderr: str,
    error_kind: str | None,
    error_msg: str,
) -> tuple[str, str]:
    """Classify an Apalache mutant check with positive evidence (LE2).

    Returns (status, detail) where status in {'killed', 'survived', 'error'}.
    """
    if error_kind == "timeout":
        return "error", f"Apalache timed out: {error_msg}"
    if error_kind == "start_failed":
        return "error", f"Apalache failed to start: {error_msg}"
    if rc is None or rc < 0:
        sig = -rc if rc is not None and rc < 0 else "unknown"
        return "error", f"Apalache crashed (signal {sig})"
    if rc == 0:
        ok_ap, detail_ap, _ = verify_apalache_succeeded(rc, stdout, stderr, error_kind, error_msg)
        if ok_ap:
            return "survived", "Quint invariant held (Apalache NoError)"
        return "error", detail_ap

    clean_out = strip_ansi(stdout or "")
    clean_err = strip_ansi(stderr or "")
    combined = clean_err + "\n" + clean_out
    has_banner = "[violation] Found an issue" in clean_out
    has_ce = "error: found a counterexample" in combined
    has_named_inv = re.search(
        rf"(?m)^\s*(?:❌|X|\[x\])\s+{re.escape(invariant_name)}\s*$",
        clean_out,
    ) is not None
    if has_banner and has_ce and has_named_inv:
        return "killed", f"Quint invariant violated (Apalache: {invariant_name})"
    detail = (clean_err.strip() or clean_out.strip())[:300]
    return "error", f"Apalache exited {rc} without counterexample evidence for {invariant_name}: {detail}"


def verify_lean_mutant_result(
    rc: int | None,
    stdout: str,
    stderr: str,
    error_kind: str | None,
    error_msg: str,
    mut_root: Path,
    allowed_proof_rels: set[str],
    extracted_rel: str,
    decl_ranges_by_file: dict[str, list[dict]],
    functional_cone: set[str],
) -> tuple[str, str, bool]:
    """Classify a Lean mutant check with positive proof-failure evidence and functional attribution (LE2, LE4).

    Returns (status, detail, functional_killed) where status in {'killed', 'survived', 'invalid', 'error'}.
    """
    if error_kind == "timeout":
        return "error", f"Lean timed out: {error_msg}", False
    if error_kind == "start_failed":
        return "error", f"Lean failed to start: {error_msg}", False
    if rc is None or rc < 0:
        sig = -rc if rc is not None and rc < 0 else "unknown"
        return "error", f"Lean crashed (signal {sig})", False
    if rc == 0:
        return "survived", "Lean proof still passed", False

    clean = strip_ansi((stdout or "") + "\n" + (stderr or ""))
    mut_root_res = mut_root.resolve()
    proof_errors: list[tuple[str, int, str]] = []
    extracted_errors: list[str] = []
    infra_errors: list[str] = []
    for raw_line in clean.splitlines():
        m = LEAN_ERROR_RE.match(raw_line.strip())
        if not m:
            continue
        raw_p = m.group("path")
        line_no = int(m.group("line"))
        msg = m.group("msg").strip()
        if LEAN_INFRA_ERR_RE.search(msg):
            infra_errors.append(raw_line.strip())
            continue
        try:
            rel = Path(raw_p).resolve().relative_to(mut_root_res).as_posix()
        except (OSError, ValueError):
            rel = Path(raw_p).as_posix()
        if rel in allowed_proof_rels:
            proof_errors.append((rel, line_no, msg))
        elif rel == extracted_rel:
            extracted_errors.append(raw_line.strip())

    if infra_errors and not proof_errors:
        return "error", f"Lean infrastructure error: {infra_errors[0][:250]}", False
    if extracted_errors and not proof_errors:
        return "invalid", f"extracted mutant did not typecheck in Lean: {extracted_errors[0][:200]}", False
    if not proof_errors:
        detail = clean.strip()[:300]
        return "error", f"Lean exited {rc} without proof failure diagnostic: {detail}", False

    if not decl_ranges_by_file:
        return "killed", "Lean proof failed", True

    matched_decls: set[str] = set()
    for rel, line_no, _ in proof_errors:
        for dr in decl_ranges_by_file.get(rel, []):
            if dr["start_line"] <= line_no <= dr["end_line"]:
                matched_decls.add(dr["name"])

    func_hits = sorted(matched_decls & functional_cone)
    if func_hits:
        return "killed", f"Lean proof failed (functional: {', '.join(func_hits)})", True
    other = ", ".join(sorted(matched_decls)) if matched_decls else "outside functional cone"
    return "killed", f"Lean proof failed (non-functional only: {other})", False


def _is_odin_test_file(path: Path) -> bool:
    if path.name.endswith("_test.odin"):
        return True
    try:
        src = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return False
    pkg_idx = src.find("package ")
    header = src[:pkg_idx] if pkg_idx >= 0 else src
    for line in header.splitlines():
        t = line.strip()
        if t == "#+test" or t.startswith("#+test "):
            return True
    return False


def resolve_tool_binary(name: str, default_path: Path | None = None, env: dict[str, str] | None = None) -> str:
    cur_env = base_env(env)
    env_key = "RAVEN_TOOL_" + re.sub(r"[-.]", "_", name.upper())
    override = cur_env.get(env_key, "").strip()
    if override:
        return override
    if default_path is not None:
        return str(default_path)
    return shutil.which(name, path=cur_env.get("PATH")) or name


def strip_quint_comments(text: str) -> str:
    out: list[str] = []
    i = 0
    n = len(text)
    in_str = False
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == '"':
                in_str = False
            i += 1
        else:
            if ch == '"':
                in_str = True
                out.append(ch)
                i += 1
            elif ch == "/" and i + 1 < n and text[i + 1] == "/":
                while i < n and text[i] != "\n":
                    i += 1
            elif ch == "/" and i + 1 < n and text[i + 1] == "*":
                i += 2
                while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                    if text[i] == "\n":
                        out.append("\n")
                    i += 1
                i = min(n, i + 2)
            else:
                out.append(ch)
                i += 1
    return "".join(out)


def parse_quint_import_paths(text: str) -> list[str]:
    clean = strip_quint_comments(text)
    targets: list[str] = []
    n = len(clean)
    kw_re = re.compile(r"\b(?:import|export)\b")
    stop_kw_re = re.compile(r"\b(?:module|val|var|def|pure|action|temporal|type|const|assume|run|import|export)\b")
    from_re = re.compile(r'\bfrom\s+"([^"]+)"')
    pos = 0
    while pos < n:
        m = kw_re.search(clean, pos)
        if not m:
            break
        cur = m.end()
        paren = 0
        brace = 0
        in_str = False
        seg_end = n
        while cur < n:
            ch = clean[cur]
            if in_str:
                if ch == "\\" and cur + 1 < n:
                    cur += 2
                    continue
                if ch == '"':
                    in_str = False
                cur += 1
                continue
            if ch == '"':
                in_str = True
                cur += 1
                continue
            if ch == "(":
                paren += 1
            elif ch == ")" and paren > 0:
                paren -= 1
            elif ch == "{":
                brace += 1
            elif ch == "}":
                if brace > 0:
                    brace -= 1
                elif paren == 0:
                    seg_end = cur
                    break
            elif paren == 0 and brace == 0:
                if ch == "\n":
                    # Check if the remaining text on this segment already has `from "..."`
                    m_from = from_re.search(clean, m.end(), cur)
                    if m_from:
                        seg_end = cur
                        break
                    # Otherwise continue across newlines only if the next non-space token isn't a new decl
                    nxt = cur + 1
                    while nxt < n and clean[nxt] in " \t\r\n":
                        nxt += 1
                    if nxt < n and stop_kw_re.match(clean, nxt):
                        seg_end = cur
                        break
                elif ch == ";":
                    seg_end = cur
                    break
            cur += 1
        m_from = from_re.search(clean, m.end(), seg_end)
        if m_from:
            targets.append(m_from.group(1))
        pos = max(m.end(), seg_end)
    return targets


def collect_quint_files(
    project_root: Path,
    spec_rel: str,
    extracted_rel: str | None = None,
) -> tuple[list[list[str]], list[str]]:
    """Collect (sorted [[rel_or_abs, sha256], ...], sorted missing_targets) for a Quint spec and all transitive imports."""
    root_res = project_root.resolve()
    files_map: dict[str, str] = {}
    missing: set[str] = set()
    visited: set[Path] = set()
    queue: list[Path] = [(project_root / spec_rel).resolve()]
    if extracted_rel:
        queue.append((project_root / extracted_rel).resolve())

    def _key_for(p: Path) -> str:
        try:
            return p.relative_to(root_res).as_posix()
        except ValueError:
            return str(p)

    while queue:
        cur = queue.pop(0)
        if cur in visited:
            continue
        visited.add(cur)
        if not cur.is_file():
            missing.add(_key_for(cur))
            continue
        files_map[_key_for(cur)] = sha256_file(cur)
        try:
            text = cur.read_text(encoding="utf-8")
        except OSError:
            missing.add(_key_for(cur))
            continue
        for raw_target in parse_quint_import_paths(text):
            cand = cur.parent / raw_target
            if not cand.is_file() and not raw_target.endswith(".qnt"):
                cand = cur.parent / f"{raw_target}.qnt"
            if cand.is_file():
                queue.append(cand.resolve())
            else:
                missing.add(f"{_key_for(cur)} -> {raw_target}")

    return [[k, files_map[k]] for k in sorted(files_map)], sorted(missing)


def strip_lean_comments(text: str) -> str:
    out: list[str] = []
    i = 0
    n = len(text)
    in_str = False
    block_depth = 0
    while i < n:
        ch = text[i]
        if block_depth > 0:
            if ch == "/" and i + 1 < n and text[i + 1] == "-":
                block_depth += 1
                i += 2
            elif ch == "-" and i + 1 < n and text[i + 1] == "/":
                block_depth -= 1
                i += 2
            else:
                if ch == "\n":
                    out.append("\n")
                i += 1
        elif in_str:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == '"':
                in_str = False
            i += 1
        else:
            if ch == '"':
                in_str = True
                out.append(ch)
                i += 1
            elif ch == "/" and i + 1 < n and text[i + 1] == "-":
                block_depth = 1
                i += 2
            elif ch == "-" and i + 1 < n and text[i + 1] == "-":
                while i < n and text[i] != "\n":
                    i += 1
            else:
                out.append(ch)
                i += 1
    return "".join(out)


LEAN_IMPORT_LINE_RE = re.compile(r"^\s*(?:(?:public|meta)\s+)*import\s+(?:all\s+)?([A-Za-z_][A-Za-z0-9_.]*)\b")


def parse_lean_imports(text: str) -> list[str]:
    clean = strip_lean_comments(text)
    mods: list[str] = []
    for line in clean.splitlines():
        m = LEAN_IMPORT_LINE_RE.match(line)
        if m:
            mods.append(m.group(1))
    return mods


def collect_lean_files(project_root: Path, proof_rel: str) -> tuple[list[list[str]], list[str]]:
    """Collect (sorted [[rel_path, sha256], ...], sorted all_imported_modules) for a Lean proof and its local imports."""
    root_res = project_root.resolve()
    files_map: dict[str, str] = {}
    all_imports: set[str] = set()
    visited: set[str] = set()
    queue: list[str] = [Path(proof_rel).as_posix()]

    while queue:
        rel = queue.pop(0)
        if rel in visited:
            continue
        visited.add(rel)
        full = (project_root / rel).resolve()
        if not full.is_file():
            continue
        try:
            norm_rel = full.relative_to(root_res).as_posix()
        except ValueError:
            norm_rel = rel
        files_map[norm_rel] = sha256_file(full)
        try:
            text = full.read_text(encoding="utf-8")
        except OSError:
            continue
        for mod in parse_lean_imports(text):
            all_imports.add(mod)
            child_rel = mod.replace(".", "/") + ".lean"
            if (project_root / child_rel).is_file():
                queue.append(child_rel)

    return [[k, files_map[k]] for k in sorted(files_map)], sorted(all_imports)


def probe_apalache_version(env: dict[str, str], requested_version: str) -> dict:
    """Locate Apalache and extract its version, manifest, and jar digest."""
    candidates: list[Path] = []
    apalache_home = env.get("APALACHE_HOME", "").strip()
    if apalache_home:
        candidates.append(Path(apalache_home))
    home_dir = Path(env.get("HOME", str(Path.home())))
    if requested_version:
        candidates.append(home_dir / ".quint" / f"apalache-dist-{requested_version}" / "apalache")
    mc_on_path = shutil.which("apalache-mc", path=env.get("PATH"))
    if mc_on_path:
        candidates.append(Path(mc_on_path).resolve().parent.parent)

    chosen_mc: Path | None = None
    chosen_jar: Path | None = None
    for base in candidates:
        mc = base / "bin" / "apalache-mc"
        jar = base / "lib" / "apalache.jar"
        if chosen_mc is None and mc.is_file() and os.access(mc, os.X_OK):
            chosen_mc = mc
        if chosen_jar is None and jar.is_file():
            chosen_jar = jar
        if chosen_mc is not None and chosen_jar is not None:
            break

    mc_ver = ""
    if chosen_mc is not None:
        rc, out, err, ek, _ = run_cmd_safe([str(chosen_mc), "version"], env=env, timeout=30)
        if ek is None and rc == 0:
            mc_ver = (out or err).strip()

    jar_sha = ""
    manifest_ver = ""
    if chosen_jar is not None:
        try:
            jar_sha = sha256_file(chosen_jar)
            with zipfile.ZipFile(chosen_jar, "r") as zf:
                if "META-INF/MANIFEST.MF" in zf.namelist():
                    mf = zf.read("META-INF/MANIFEST.MF").decode("utf-8", errors="replace")
                    for line in mf.splitlines():
                        if line.startswith("Implementation-Version:"):
                            manifest_ver = line.split(":", 1)[1].strip()
                            break
        except (OSError, zipfile.BadZipFile):
            jar_sha = ""

    return {
        "requested_version": requested_version,
        "installed": bool(mc_ver or jar_sha),
        "apalache_mc_version": mc_ver,
        "jar_manifest_version": manifest_ver,
        "jar_sha256": jar_sha,
    }


def probe_quint_verify_tools(env: dict[str, str], apalache_version_override=None) -> dict:
    """Do not start Java to identify native tools."""
    quint = resolve_tool_binary("quint", env=env)
    raven = resolve_tool_binary("raven-quint", default_path=REPO_ROOT / "bin/raven-quint", env=env)
    rc, out, err, kind, _ = run_cmd_safe([quint, "--version"], env=env, timeout=30)
    version = (out or err).strip() if kind is None and rc == 0 else ""
    identity = tool_identity.identity(Path(raven))
    # Legacy executable overrides are inputs even when no JVM is launched.
    java = shutil.which("java", path=env.get("PATH"))
    ap = Path(env["APALACHE_HOME"]) / "bin/apalache-mc" if env.get("APALACHE_HOME") else None
    quint_digest = sha256_file(Path(quint)) if Path(quint).is_file() else ""
    return dict(ok=bool(version and identity and quint_digest),
                quint={"version": version, "sha256": quint_digest}, raven_quint_sha256=identity,
                java=sha256_file(Path(java)) if java else "",
                apalache=sha256_file(ap) if ap and ap.is_file() else "")


def probe_lean_compile_tools(env: dict[str, str]) -> dict:
    """Capture versions/hashes of lean, raven-lean, and audit scripts."""
    lean_bin = resolve_tool_binary("lean", env=env)
    raven_lean_bin = resolve_tool_binary("raven-lean", default_path=REPO_ROOT / "bin" / "raven-lean", env=env)

    rc_l, out_l, err_l, ek_l, _ = run_cmd_safe([lean_bin, "--version"], env=env, timeout=30)
    lean_ver = (out_l or err_l).strip() if (ek_l is None and rc_l == 0) else ""

    rl_path = Path(raven_lean_bin)
    rl_sha = tool_identity.identity(rl_path)

    audit_driver = REPO_ROOT / "vendor/raven/cli/audit.odin"
    audit_lean = REPO_ROOT / "vendor/raven/lean-odin/Audit.lean"
    if not audit_lean.is_file():
        audit_lean = REPO_ROOT / "lean-odin" / "Audit.lean"
    audit_driver_sha = sha256_file(audit_driver) if audit_driver.is_file() else ""
    audit_lean_sha = sha256_file(audit_lean) if audit_lean.is_file() else ""

    ok = bool(lean_ver and rl_sha and audit_driver_sha and audit_lean_sha)
    return {
        "ok": ok,
        "lean": lean_ver,
        "raven_lean_sha256": rl_sha,
        "audit_driver_sha256": audit_driver_sha,
        "audit_lean_sha256": audit_lean_sha,
    }


def canonical_cache_key(payload: dict) -> str:
    raw = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return sha256_bytes(raw)


def _safe_lean_artifact_rel(rel_path: str) -> bool:
    if not isinstance(rel_path, str) or not rel_path or rel_path.startswith("/") or "\\" in rel_path:
        return False
    parts = Path(rel_path).parts
    if not parts or any(p in ("", ".", "..") for p in parts):
        return False
    return any(rel_path.endswith(sfx) for sfx in ALLOWED_LEAN_ARTIFACT_SUFFIXES)


class CheckCacheStore:
    """Persistent, atomic, corruption-resilient cache for completed Quint Apalache and Lean proof checks."""

    def __init__(self, cache_dir: Path):
        self.cache_dir = cache_dir
        self.store_path = cache_dir / "store.json"
        self.blobs_dir = cache_dir / "blobs"
        self.lock = threading.Lock()
        self.entries: dict[str, dict] = {}
        self.load_warnings: list[str] = []
        self._load()

    def _load(self) -> None:
        if not self.store_path.is_file():
            return
        try:
            raw = json.loads(self.store_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            self.load_warnings.append(f"ignoring damaged check store {self.store_path}: {exc}")
            self.entries = {}
            return
        if (
            not isinstance(raw, dict)
            or raw.get("schema_version") != CHECK_CACHE_SCHEMA_VERSION
            or not isinstance(raw.get("entries"), dict)
        ):
            self.load_warnings.append(f"ignoring check store with invalid schema: {self.store_path}")
            self.entries = {}
            return
        self.entries = dict(raw["entries"])

    def _flush_locked(self) -> None:
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        atomic_write_json(
            self.store_path,
            {
                "schema_version": CHECK_CACHE_SCHEMA_VERSION,
                "entries": self.entries,
            },
        )

    def lookup_quint(self, key: str, expected_payload: dict) -> dict | None:
        with self.lock:
            entry = self.entries.get(key)
        if not isinstance(entry, dict):
            return None
        if (
            entry.get("schema_version") != CHECK_CACHE_SCHEMA_VERSION
            or entry.get("kind") != "quint_veil"
            or entry.get("status") != "ok"
            or entry.get("complete") is not True
            or entry.get("key") != key
            or entry.get("payload") != expected_payload
            or not isinstance(entry.get("ran_at"), str)
            or not entry["ran_at"]
            or not isinstance(entry.get("elapsed_seconds"), (int, float))
        ):
            return None
        return dict(entry)

    def put_quint(
        self,
        key: str,
        payload: dict,
        *,
        ran_at: str,
        elapsed_seconds: float,
        apalache_reported_version: str,
    ) -> None:
        rec = {
            "schema_version": CHECK_CACHE_SCHEMA_VERSION,
            "kind": "quint_veil",
            "key": key,
            "status": "ok",
            "complete": True,
            "ran_at": ran_at,
            "elapsed_seconds": round(float(elapsed_seconds), 2),
            "apalache_reported_version": apalache_reported_version,
            "payload": payload,
        }
        with self.lock:
            self.entries[key] = rec
            self._flush_locked()

    def lookup_lean(
        self,
        key: str,
        expected_payload: dict,
        target_olean_rel: str,
    ) -> tuple[dict, list[tuple[str, bytes]]] | None:
        with self.lock:
            entry = self.entries.get(key)
        if not isinstance(entry, dict):
            return None
        if (
            entry.get("schema_version") != CHECK_CACHE_SCHEMA_VERSION
            or entry.get("kind") != "lean_proof"
            or entry.get("status") != "ok"
            or entry.get("complete") is not True
            or entry.get("key") != key
            or entry.get("payload") != expected_payload
            or not isinstance(entry.get("ran_at"), str)
            or not entry["ran_at"]
            or not isinstance(entry.get("elapsed_seconds"), (int, float))
        ):
            return None
        artifacts = entry.get("artifacts")
        if not isinstance(artifacts, list) or not artifacts:
            return None
        loaded: list[tuple[str, bytes]] = []
        seen_rels: set[str] = set()
        for item in artifacts:
            if not isinstance(item, dict):
                return None
            rel = item.get("rel_path")
            digest = item.get("sha256")
            if not _safe_lean_artifact_rel(rel) or not isinstance(digest, str) or not HEX64_RE.match(digest):
                return None
            blob_path = self.blobs_dir / digest
            if not blob_path.is_file():
                return None
            try:
                data = blob_path.read_bytes()
            except OSError:
                return None
            if sha256_bytes(data) != digest:
                return None
            loaded.append((rel, data))
            seen_rels.add(rel)
        if target_olean_rel not in seen_rels:
            return None
        return dict(entry), loaded

    def put_lean(
        self,
        key: str,
        payload: dict,
        artifact_bytes: list[tuple[str, bytes]],
        *,
        ran_at: str,
        elapsed_seconds: float,
    ) -> None:
        self.blobs_dir.mkdir(parents=True, exist_ok=True)
        artifacts_meta: list[dict[str, str]] = []
        for rel, data in sorted(artifact_bytes, key=lambda pair: pair[0]):
            if not _safe_lean_artifact_rel(rel):
                continue
            digest = sha256_bytes(data)
            blob_path = self.blobs_dir / digest
            if not (blob_path.is_file() and sha256_file(blob_path) == digest):
                atomic_write_bytes(blob_path, data)
            artifacts_meta.append({"rel_path": rel, "sha256": digest})
        rec = {
            "schema_version": CHECK_CACHE_SCHEMA_VERSION,
            "kind": "lean_proof",
            "key": key,
            "status": "ok",
            "complete": True,
            "ran_at": ran_at,
            "elapsed_seconds": round(float(elapsed_seconds), 2),
            "artifacts": artifacts_meta,
            "payload": payload,
        }
        with self.lock:
            self.entries[key] = rec
            self._flush_locked()


def ensure_odin_scan(work_dir: Path) -> Path:
    scan_src = REPO_ROOT / "tools" / "odin_scan"
    scan_bin = work_dir / "odin_scan"
    stamp_file = work_dir / "odin_scan.stamp"
    fp = sha256_dir(scan_src)
    if scan_bin.is_file() and os.access(scan_bin, os.X_OK) and stamp_file.is_file():
        if stamp_file.read_text().strip() == fp:
            return scan_bin
    work_dir.mkdir(parents=True, exist_ok=True)
    tmp_bin = work_dir / f"odin_scan.tmp.{os.getpid()}"
    cmd = odin_build.shared(
        ["odin", "build", str(scan_src), *odin_flags.base_flags(REPO_ROOT), f"-out:{tmp_bin}"],
        cwd=REPO_ROOT,
    )
    res = run_cmd(cmd, cwd=REPO_ROOT)
    if res.returncode != 0:
        raise RuntimeError(f"failed to build tools/odin_scan:\n{res.stdout}\n{res.stderr}")
    os.replace(tmp_bin, scan_bin)
    stamp_file.write_text(fp + "\n")
    return scan_bin


def tool_version_fingerprint() -> str:
    h = hashlib.sha256()
    for cmd in (["odin", "version"], ["lean", "--version"], ["quint", "--version"]):
        _, out, err, _, _ = run_cmd_safe(cmd, timeout=30)
        h.update((out + err).strip().encode("utf-8"))
        h.update(b"\0")
    h.update(sha256_bytes(Path(__file__).read_bytes()).encode("utf-8"))
    h.update(b"\0")
    ir_worker = raven_output(REPO_ROOT) / "raven-ir"
    if ir_worker.is_file():
        h.update(tool_identity.identity(ir_worker).encode("utf-8"))
    return h.hexdigest()[:16]


def lean_module_of_path(rel_path: str) -> str:
    p = rel_path.removesuffix(".lean")
    return p.replace("/", ".").replace("\\", ".")


def parse_obligations_output(text: str) -> set[str]:
    # Format: file.odin:line:col-line:col: Kind proc_name (type)
    procs: set[str] = set()
    for line in text.splitlines():
        m = re.search(r":\s+[A-Za-z_]+\s+([A-Za-z_][A-Za-z0-9_]*)\s+\(", line)
        if m:
            procs.add(m.group(1))
    return procs


def generate_lean_checker(
    imports: list[str],
    checks: list[dict],
    out_json: Path,
) -> str:
    lines: list[str] = []
    for mod in imports:
        lines.append(f"import {mod}")
    lines.extend([
        "import Lean",
        "open Lean Meta",
        "",
        "partial def ravenClosure (env : Environment) (todo : List Name) (seen : NameSet := {}) : NameSet :=",
        "  match todo with",
        "  | [] => seen",
        "  | n :: rest =>",
        "    if seen.contains n then ravenClosure env rest seen else",
        "    let more := match env.find? n with",
        "      | some (.defnInfo d) => d.type.getUsedConstants.toList ++ d.value.getUsedConstants.toList",
        "      | some (.opaqueInfo d) => d.type.getUsedConstants.toList ++ d.value.getUsedConstants.toList",
        "      | some (.inductInfo d) => d.type.getUsedConstants.toList ++ d.ctors",
        "      | some c => c.type.getUsedConstants.toList",
        "      | none => []",
        "    ravenClosure env (more ++ rest) (seen.insert n)",
        "",
        "def ravenFaults (ns : Name) (env : Environment) (n : Name) : Bool :=",
        "  match env.find? n with",
        "  | some (.defnInfo d) => ns.isPrefixOf n && (d.type.getForallBody.isAppOf ``Except || d.type.getForallBody.isAppOf ``Option)",
        "  | _ => false",
        "",
        "def resolveProc (env : Environment) (ns : Name) (proc : String) : Name :=",
        "  let direct := ns ++ Name.mkSimple proc",
        "  if (env.find? direct).isSome then direct",
        "  else",
        "    let mangled := ns ++ Name.mkSimple (\"u_\" ++ proc)",
        "    if (env.find? mangled).isSome then mangled",
        "    else direct",
        "",
        "def isTautologicalForTarget (target : Name) (ty : Expr) : MetaM (Option String) := do",
        "  let env ← getEnv",
        "  let some cinfo := env.find? target | return none",
        "  if !cinfo.levelParams.isEmpty then return none",
        "  withLocalDeclD `target_abs cinfo.type fun fAbs => do",
        "    let absTy := ty.replace fun e =>",
        "      match e with",
        "      | .const n _ => if n == target then some fAbs else none",
        "      | _ => none",
        "    forallTelescope absTy fun xs concl => do",
        "      let c ← whnfR concl",
        "      if c.isConstOf ``True then",
        "        return some \"conclusion is trivially True\"",
        "      if let some (_, lhs, rhs) := c.eq? then",
        "        if ← isDefEq lhs rhs then",
        "          return some s!\"definitionally reflexive equality (holds for any implementation of {target})\"",
        "      if let some (a, b) := c.iff? then",
        "        if ← isDefEq a b then",
        "          return some s!\"definitionally reflexive equivalence (holds for any implementation of {target})\"",
        "      if c.isAppOfArity ``HEq 4 then",
        "        let a := c.getAppArgs[0]!",
        "        let lhs := c.getAppArgs[1]!",
        "        let b := c.getAppArgs[2]!",
        "        let rhs := c.getAppArgs[3]!",
        "        if (← isDefEq a b) && (← isDefEq lhs rhs) then",
        "          return some s!\"definitionally reflexive HEq (holds for any implementation of {target})\"",
        "      if c.isAppOfArity ``Exists 2 then",
        "        let body := c.getAppArgs[1]!",
        "        if let .lam _ _ b _ := body then",
        "          let bwh ← whnfR b",
        "          if let some (_, lhs, rhs) := bwh.eq? then",
        "            if (lhs == .bvar 0 && !rhs.hasLooseBVars) || (rhs == .bvar 0 && !lhs.hasLooseBVars) then",
        "              return some s!\"trivial existential equality (holds for any implementation of {target})\"",
        "      for x in xs do",
        "        let xty ← inferType x",
        "        if ← isDefEq xty c then",
        "          return some s!\"conclusion merely restates hypothesis (holds for any implementation of {target})\"",
        "      return none",
        "",
        "def checkTheorem (ns : Name) (proc : String) (thm : Name) : MetaM Json := do",
        "  let env ← getEnv",
        "  let target := resolveProc env ns proc",
        "  match env.find? thm with",
        "  | none => return Json.mkObj [(\"name\", Json.str thm.toString), (\"ok\", Json.bool false), (\"error\", Json.str s!\"missing theorem {thm}\")]",
        "  | some (.thmInfo t) =>",
        "    if !t.type.getUsedConstants.contains target then",
        "      return Json.mkObj [(\"name\", Json.str thm.toString), (\"ok\", Json.bool false), (\"error\", Json.str s!\"theorem {thm} statement does not mention {target}\")]",
        "    if let some reason ← isTautologicalForTarget target t.type then",
        "      return Json.mkObj [(\"name\", Json.str thm.toString), (\"ok\", Json.bool false), (\"error\", Json.str s!\"theorem {thm} is vacuous/reflexive: {reason}\")]",
        "    return Json.mkObj [(\"name\", Json.str thm.toString), (\"ok\", Json.bool true)]",
        "  | some _ =>",
        "    return Json.mkObj [(\"name\", Json.str thm.toString), (\"ok\", Json.bool false), (\"error\", Json.str s!\"{thm} is not a theorem\")]",
        "",
        "def checkNoFault (ns : Name) (proc : String) (thmOpt witnessOpt : Option Name) : MetaM Json := do",
        "  let env ← getEnv",
        "  let target := resolveProc env ns proc",
        "  let goal := target.appendAfter \"_no_fault\"",
        "  let hasDef := (env.find? goal).isSome",
        "  if !hasDef then",
        "    return Json.mkObj [(\"has_no_fault_def\", Json.bool false), (\"ok\", Json.bool true), (\"preconditions\", Json.arr #[])]",
        "  let some thm := thmOpt |",
        "    return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool false), (\"error\", Json.str s!\"missing no_fault entry for {target}\"), (\"preconditions\", Json.arr #[])]",
        "  let some (.thmInfo t) := env.find? thm |",
        "    return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool false), (\"error\", Json.str s!\"no_fault {thm} is not a theorem\"), (\"preconditions\", Json.arr #[])]",
        "  forallTelescope t.type fun xs concl => do",
        "    if !concl.isAppOf goal then",
        "      return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool false), (\"error\", Json.str s!\"no_fault {thm}: conclusion is not {goal}\"), (\"preconditions\", Json.arr #[])]",
        "    let args := concl.getAppArgs",
        "    if !(args.all (fun a => a.isFVar && xs.any (fun x => x.fvarId! == a.fvarId!))) || (args.toList.map (·.fvarId!)).eraseDups.length != args.size then",
        "      return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool false), (\"error\", Json.str s!\"no_fault {thm}: arguments are not distinct bound variables\"), (\"preconditions\", Json.arr #[])]",
        "    let argIds := args.toList.map (·.fvarId!)",
        "    let extra := xs.filter (fun x => !(argIds.contains x.fvarId!))",
        "    let badRaw := (ravenClosure env [target]).toList.filter (ravenFaults ns env)",
        "    let bad := target :: badRaw.filter (· != target)",
        "    let mut preconds : Array Json := #[]",
        "    for x in extra do",
        "      let ty ← inferType x",
        "      let fmt ← ppExpr ty",
        "      preconds := preconds.push (Json.str fmt.pretty)",
        "      let c := ravenClosure env ty.getUsedConstants.toList",
        "      for b in bad do",
        "        if c.contains b then",
        "          return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool false), (\"error\", Json.str s!\"no_fault {thm}: hypothesis assumes the result of {b}\"), (\"preconditions\", Json.arr preconds)]",
        "    for x in extra do",
        "      let ty ← inferType x",
        "      if !(← isProp ty) then",
        "        let fmt ← ppExpr ty",
        "        return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool false), (\"error\", Json.str s!\"no_fault {thm}: non-Prop extra binder {fmt.pretty}\"), (\"preconditions\", Json.arr preconds)]",
        "    if extra.size == 0 then",
        "      return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool true), (\"preconditions\", Json.arr preconds)]",
        "    let some w := witnessOpt |",
        "      return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool false), (\"error\", Json.str s!\"no_fault {thm}: hypotheses without a witness\"), (\"preconditions\", Json.arr preconds)]",
        "    let some (.thmInfo wt) := env.find? w |",
        "      return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool false), (\"error\", Json.str s!\"no_fault {thm}: witness {w} is not a theorem\"), (\"preconditions\", Json.arr preconds)]",
        "    let mut e := mkConst ``True",
        "    for x in xs.reverse do",
        "      e ← mkAppM ``Exists #[← mkLambdaFVars #[x] e]",
        "    if ← isDefEq wt.type e then",
        "      return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool true), (\"preconditions\", Json.arr preconds)]",
        "    else",
        "      return Json.mkObj [(\"has_no_fault_def\", Json.bool true), (\"ok\", Json.bool false), (\"error\", Json.str s!\"no_fault {thm}: witness {w} does not match hypotheses\"), (\"preconditions\", Json.arr preconds)]",
        "",
        "partial def collectUserCone (env : Environment) (allowed : NameSet) (todo : List Name) (seen : NameSet := {}) : NameSet :=",
        "  match todo with",
        "  | [] => seen",
        "  | n :: rest =>",
        "    if seen.contains n || !allowed.contains n then collectUserCone env allowed rest seen",
        "    else",
        "      let deps := match env.find? n with",
        "        | some info => info.getUsedConstantsAsSet.toList.filter allowed.contains",
        "        | none => []",
        "      collectUserCone env allowed (deps ++ rest) (seen.insert n)",
        "",
        "def collectDeclRanges (env : Environment) (userMods : Array (Name × Array Name)) : MetaM Json := do",
        "  let mut entries : List (String × Json) := []",
        "  for (modName, names) in userMods do",
        "    let mut arr : Array Json := #[]",
        "    for n in names do",
        "      if let some dr ← Lean.findDeclarationRanges? n then",
        "        arr := arr.push (Json.mkObj [",
        "          (\"name\", Json.str n.toString),",
        "          (\"start_line\", Json.num dr.range.pos.line),",
        "          (\"end_line\", Json.num dr.range.endPos.line)",
        "        ])",
        "    let modFile := (modName.toString.replace \".\" \"/\") ++ \".lean\"",
        "    entries := (modFile, Json.arr arr) :: entries",
        "  return Json.mkObj entries",
        "",
        "def checkEntry (userDeclSet : NameSet) (key : String) (ns : Name) (proc : String) (thms : List Name) (nfOpt witOpt : Option Name) : MetaM Json := do",
        "  let env ← getEnv",
        "  let mut thmRes : Array Json := #[]",
        "  for t in thms do",
        "    thmRes := thmRes.push (← checkTheorem ns proc t)",
        "  let nfRes ← checkNoFault ns proc nfOpt witOpt",
        "  let cone := collectUserCone env userDeclSet thms",
        "  let coneArr := (cone.toList.map (·.toString)).toArray.qsort (· < ·)",
        "  return Json.mkObj [",
        "    (\"key\", Json.str key),",
        "    (\"theorems\", Json.arr thmRes),",
        "    (\"no_fault\", nfRes),",
        "    (\"functional_cone\", Json.arr (coneArr.map Json.str))",
        "  ]",
        "",
        "def runChecks (userDeclSet : NameSet) (userMods : Array (Name × Array Name)) : MetaM Json := do",
        "  let mut results : Array Json := #[]",
    ])

    for item in checks:
        key = item["key"]
        ns = item["namespace"]
        proc = item["proc"]
        thms = "[" + ", ".join(f"`{t}" for t in item["theorems"]) + "]"
        nf = item.get("no_fault")
        nf_thm = f"(some `{nf['theorem']})" if nf and nf.get("theorem") else "none"
        nf_wit = f"(some `{nf['witness']})" if nf and nf.get("witness") else "none"
        lines.append(
            f"  results := results.push (← checkEntry userDeclSet {json.dumps(key)} `{ns} {json.dumps(proc)} {thms} {nf_thm} {nf_wit})"
        )

    lines.extend([
        "  let declRanges ← collectDeclRanges (← getEnv) userMods",
        "  return Json.mkObj [(\"results\", Json.arr results), (\"decl_ranges\", declRanges)]",
        "",
        "partial def collectAxiomsMemo (env : Environment) (n : Name) (visited : NameSet) (axioms : NameSet) : NameSet × NameSet :=",
        "  if visited.contains n then (visited, axioms)",
        "  else",
        "    let visited := visited.insert n",
        "    match env.find? n with",
        "    | none => (visited, axioms)",
        "    | some (.axiomInfo _) => (visited, axioms.insert n)",
        "    | some info =>",
        "      info.getUsedConstantsAsSet.foldl (init := (visited, axioms)) fun (v, a) d => collectAxiomsMemo env d v a",
        "",
        "partial def usesConstant (env : Environment) (target : Name) (n : Name) (visited : NameSet) : Bool × NameSet :=",
        "  if n == target then (true, visited)",
        "  else if visited.contains n then (false, visited)",
        "  else",
        "    let visited := visited.insert n",
        "    match env.find? n with",
        "    | none => (false, visited)",
        "    | some info =>",
        "      info.getUsedConstantsAsSet.foldl (init := (false, visited)) fun (hit, v) d =>",
        "        if hit then (true, v) else usesConstant env target d v",
        "",
        "def auditModules (env : Environment) (topMods : Array Name) : IO (Json × NameSet × Array (Name × Array Name)) := do",
        "  let lib ← IO.FS.realPath (← getLibDir (← findSysroot))",
        "  let allowed : List Name := [``propext, ``Classical.choice, ``Quot.sound]",
        "  let csimp := (Compiler.CSimp.ext.getState env).map.toList.map (·.2)",
        "  let mut problems : Array String := #[]",
        "  let mut checkedMods : Nat := 0",
        "  let mut checkedDecls : Nat := 0",
        "  let mut visited : NameSet := {}",
        "  let mut foundAxioms : NameSet := {}",
        "  let mut userDecls : Array (Name × ConstantInfo) := #[]",
        "  let mut userDeclSet : NameSet := {}",
        "  let mut userMods : Array (Name × Array Name) := #[]",
        "  for idx in [0:env.header.moduleNames.size] do",
        "    let imported := env.header.moduleNames[idx]!",
        "    let file ← findOLean imported",
        "    let mut paths : Array System.FilePath := #[file]",
        "    for extra in #[OLeanLevel.server.adjustFileName file, OLeanLevel.private.adjustFileName file, file.withExtension \"ir.sig\", file.withExtension \"ir\"] do",
        "      if ← extra.pathExists then",
        "        paths := paths.push extra",
        "    let mut trusted := !(topMods.contains imported)",
        "    for p in paths do",
        "      let canonical ← IO.FS.realPath p",
        "      if !lib.components.isPrefixOf canonical.components then trusted := false",
        "    if trusted then continue",
        "    checkedMods := checkedMods + 1",
        "    let md := env.header.moduleData[idx]!",
        "    userMods := userMods.push (imported, md.constNames)",
        "    let mut modTheorems : Nat := 0",
        "    for i in [0:md.constNames.size] do",
        "      let name := md.constNames[i]!",
        "      let info := md.constants[i]!",
        "      checkedDecls := checkedDecls + 1",
        "      userDecls := userDecls.push (name, info)",
        "      userDeclSet := userDeclSet.insert name",
        "      if info matches .thmInfo _ then modTheorems := modTheorems + 1",
        "      let classifier := match name with",
        "        | .str (.str parent \"ctorIdx\") \"_impl\" =>",
        "          (Compiler.getImplementedBy? env (.str parent \"ctorIdx\") == some name) &&",
        "            (match env.find? parent with | some (.inductInfo _) => true | _ => false) &&",
        "            (getExportNameFor? env name).isNone",
        "        | _ => false",
        "      if info.isUnsafe && !classifier then",
        "        problems := problems.push s!\"{name} is unsafe\"",
        "      if info matches .axiomInfo _ then",
        "        problems := problems.push s!\"{name} is a custom axiom\"",
        "      for dep in info.getUsedConstantsAsSet do",
        "        let (v', a') := collectAxiomsMemo env dep visited foundAxioms",
        "        visited := v'",
        "        foundAxioms := a'",
        "      match Compiler.getImplementedBy? env name with",
        "      | some target =>",
        "        let generated := match name with",
        "          | .str p \"ctorIdx\" =>",
        "            target == .str name \"_impl\" && (match env.find? p with | some (.inductInfo _) => true | _ => false)",
        "          | _ => false",
        "        if !(info matches .opaqueInfo _) && !generated then",
        "          problems := problems.push s!\"{name} is marked @[implemented_by {target}]\"",
        "      | none => pure ()",
        "      if isExtern env name then",
        "        problems := problems.push s!\"{name} is marked @[extern]\"",
        "      for ent in csimp do",
        "        if ent.thmName == name || ent.fromDeclName == name || ent.toDeclName == name then",
        "          problems := problems.push s!\"{name} takes part in @[csimp] {ent.thmName}\"",
        "    if topMods.contains imported && modTheorems == 0 then",
        "      problems := problems.push s!\"{imported} declares no theorems; nothing is proved\"",
        "  for ax in foundAxioms do",
        "    if !allowed.contains ax then",
        "      let mut matched := false",
        "      for (name, info) in userDecls do",
        "        let mut hit := false",
        "        let mut v : NameSet := {}",
        "        for dep in info.getUsedConstantsAsSet do",
        "          if !hit then",
        "            let (h, v') := usesConstant env ax dep v",
        "            hit := h",
        "            v := v'",
        "        if hit then",
        "          matched := true",
        "          problems := problems.push s!\"{name} depends on {ax}\"",
        "      if !matched then",
        "        problems := problems.push s!\"disallowed axiom used: {ax}\"",
        "  let dedup := (problems.qsort (· < ·)).foldl (fun acc p => if acc.contains p then acc else acc.push p) #[]",
        "  let auditJson := Json.mkObj [",
        "    (\"checked_modules\", Json.num checkedMods),",
        "    (\"checked_declarations\", Json.num checkedDecls),",
        "    (\"problems\", Json.arr (dedup.map Json.str))",
        "  ]",
        "  return (auditJson, userDeclSet, userMods)",
        "",
        "def main : IO Unit := do",
        "  initSearchPath (← findSysroot)",
        f"  let topMods : Array Name := #[{', '.join('`' + m for m in imports)}]",
        "  let env ← importModules (topMods.map fun m => { module := m }) {} 0",
        "  let (auditJson, userDeclSet, userMods) ← auditModules env topMods",
        "  let ((res, _), _) ← ((runChecks userDeclSet userMods).run).toIO { fileName := \"CheckAll.lean\", fileMap := default } { env := env }",
        "  let combined := match res with",
        "    | .obj kvs => Json.mkObj ((\"audit\", auditJson) :: kvs.toList)",
        "    | _ => Json.mkObj [(\"audit\", auditJson), (\"results\", res)]",
        f"  IO.FS.writeFile {json.dumps(str(out_json))} (combined.pretty ++ \"\\n\")",
    ])
    return "\n".join(lines) + "\n"


def extract_itf_action_tags(trace_path: Path) -> set[str]:
    data = json.loads(trace_path.read_text(encoding="utf-8"))
    tags: set[str] = set()
    for state in data.get("states", []):
        last = state.get("last")
        if isinstance(last, dict) and "tag" in last:
            tags.add(str(last["tag"]))
        elif isinstance(last, str):
            tags.add(last)
    return tags


def run_exemption_test(project_root: Path, pkg: str, test_spec: str, work_dir: Path) -> tuple[bool, str]:
    if not test_spec or not isinstance(test_spec, str):
        return False, "exemption missing test name"
    test_name = test_spec.split(".")[-1].strip()
    if not test_name:
        return False, "exemption test name is empty"
    pkg_dir = project_root / "core" / pkg
    out_bin = work_dir / f"exempt_test_{pkg}_{test_name}"
    cmd = odin_build.shared(
        [
            "odin",
            "test",
            str(pkg_dir),
            *odin_flags.test_flags(project_root),
            f"-out:{out_bin}",
            f"-define:ODIN_TEST_NAMES={test_name}",
        ],
        cwd=REPO_ROOT,
    )
    res = run_cmd(cmd, cwd=REPO_ROOT)
    combined = (res.stdout or "") + "\n" + (res.stderr or "")
    if res.returncode != 0:
        return False, f"exemption test {test_spec} failed:\n{combined.strip()}"
    m = re.search(r"Finished\s+(\d+)\s+tests?", combined)
    if not m or int(m.group(1)) == 0:
        return False, f"exemption test {test_spec} did not run any test"
    return True, f"ran {m.group(1)} test(s)"


def native_verdict(name, result, *, refute=False):
    """Only a named final verdict with the matching exit code counts."""
    rc, out, err, kind, detail = result
    if kind:
        return "error", detail
    line = strip_ansi(out).strip().splitlines()[-1:] or [""]
    target = re.escape(name)
    if refute and rc == 0 and re.fullmatch(
            rf"violated {target}: simulator, [1-9][0-9]* states?, seed 42", line[0]):
        return "violated", line[0]
    match = re.fullmatch(rf"(holds|violated) {target}: veil, [1-9][0-9]* states?", line[0])
    if match and rc == int((match[1] == "violated") != refute):
        return match[1], line[0]
    return "error", "without complete verification confirmation: " + (err or out or f"exit {rc}").strip()[-600:]


_QUINT_CHILD_EXIT_RE = re.compile(
    r"(?:\bquint\s+(?P<cmd1>run|compile|verify)\s+ended\s+with\s+exit\s+(?P<code1>-?\d+)(?P<nomsg>\s+and\s+no\s+message)?\b"
    r"|\(quint\s+(?P<cmd2>run|compile|verify)\s+exit\s+(?P<code2>-?\d+)\))"
)

_RAVEN_QUINT_SETUP_ERROR_MARKERS = (
    "Veil requires Quint",
    "Veil requires Darwin or Linux",
    "Veil is not installed",
    "raven veil install",
    "cannot prepare the Raven output directory",
    "cannot create a Veil run directory",
    "cannot lock ",
    "cannot find quint on PATH",
    "is a mise shim",
    "does not point to an executable",
    "cannot open /dev/null",
    "cannot suppress Quint output",
    "cannot write Veil wrapper",
    "Veil is missing ",
    "Veil's private home is not a directory",
    "Veil's git cannot run",
    "Veil's pinned toolchain cannot run",
    "Veil's workspace",
    "Veil's Lean build settings are outdated or missing",
    "Veil could not run git",
    "cannot allocate a local Quint verification endpoint",
    "cannot start ",
    "waiting for ",
    "prior log missing or damaged",
)


def is_native_no_verdict(result) -> bool:
    rc, _out, _err, kind, _detail = result
    return kind == "timeout" or rc == 3


def _is_native_tool_crash_or_setup_error(result) -> bool:
    """Return True if a raven-quint result wraps a child tool crash, simulator failure, or setup error."""
    rc, _out, err, kind, _detail = result
    if kind == "timeout":
        return False
    if kind is not None or rc != 3:
        return True
    text = strip_ansi(err or "")
    for marker in _RAVEN_QUINT_SETUP_ERROR_MARKERS:
        if marker in text:
            return True
    for m in _QUINT_CHILD_EXIT_RE.finditer(text):
        cmd = m.group("cmd1") or m.group("cmd2")
        code = int(m.group("code1") or m.group("code2"))
        if cmd == "run":
            return True
        if code < 0 or code >= 126:
            return True
        if m.group("nomsg"):
            return True
    return False


def is_mutant_veil_no_verdict(result, *, refute: bool = False) -> bool:
    """Return True only for a genuine Veil no-verdict result after simulator non-refutation.

    Simulator failures/timeouts, child tool signal exits (>= 128) or exec errors (126/127),
    silent child exits, and Raven/Veil setup errors wrapped into exit 3 stay 'error'.
    """
    if not is_native_no_verdict(result):
        return False
    if _is_native_tool_crash_or_setup_error(result):
        return False
    if refute:
        text = strip_ansi(result[2] or "")
        if (
            "checking every reachable state with veil" not in text
            and "engine veil" not in text
        ):
            return False
    return True


def native_verify_key(command: list[str], limit: int) -> str | None:
    spec = Path(command[2]).resolve()
    files, missing = collect_quint_files(spec.parent, spec.name)
    if missing or not Path(command[0]).is_file():
        return None
    closure = [(spec.parent / p, h) for p, h in files]
    key, _ = quint_search.identity(
        REPO_ROOT,
        closure,
        [command[0], str(spec), command[1], *command[3:]],
        limit,
    )
    return key


def format_bounded_fallback_cmd(pkg: str, module: str, invariant: str, init: str | None) -> str:
    cmd = f"python3 -B scripts/bounded_fallback.py {pkg} {module} {invariant}"
    if init:
        cmd += f" --init {init}"
    cmd += ' --reason "Veil no verdict"'
    return cmd


def validate_bounded_fallback(
    native_key: str | None,
    pkg: str,
    module: str,
    invariant: str,
    init: str | None,
    depth: int,
    options: list[str],
) -> tuple[bool, str, dict | None]:
    """Validate a recorded bounded Java (Apalache) pass beside native no-verdict evidence."""
    if not native_key:
        return False, "could not compute native evidence key", None
    store = verification.evidence_store(REPO_ROOT)
    native_path = quint_search.native_record_path(store, native_key)
    if not native_path.is_file():
        return False, f"native evidence record missing: {native_path}", None
    try:
        native_rec = json.loads(native_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return False, f"native evidence record is damaged: {exc}", None
    if not isinstance(native_rec, dict):
        return False, "native evidence record is damaged (expected JSON object)", None
    if native_rec.get("hash") != native_key:
        return False, "native evidence hash does not match current native key", None
    if native_rec.get("result") != "no verdict":
        return False, f"native evidence result is {native_rec.get('result')!r}, not 'no verdict'", None
    native_log_str = native_rec.get("log")
    native_log_hash = native_rec.get("log_hash")
    if (
        not isinstance(native_log_str, str)
        or not native_log_str
        or not isinstance(native_log_hash, str)
        or not HEX64_RE.match(native_log_hash)
    ):
        return False, "native evidence log metadata is missing or damaged", None
    native_log = Path(native_log_str)
    if not native_log.is_file():
        return False, f"native log is missing: {native_log}", None
    if sha256_file(native_log) != native_log_hash:
        return False, f"native log is damaged (SHA-256 mismatch): {native_log}", None
    try:
        native_tuple = json.loads(native_log.read_text(encoding="utf-8"))
        if not isinstance(native_tuple, list) or len(native_tuple) != 5:
            return False, f"native log is damaged (unexpected payload): {native_log}", None
        nv_tuple = tuple(native_tuple)
        nv_status, _ = native_verdict(invariant, nv_tuple)
        if nv_status == "violated":
            return False, "native log records a violation", None
        if not is_native_no_verdict(nv_tuple) or _is_native_tool_crash_or_setup_error(nv_tuple):
            return False, "native log does not record a Veil no verdict", None
    except (OSError, json.JSONDecodeError):
        return False, f"native log is damaged (unreadable JSON): {native_log}", None

    bounded_path = quint_search.bounded_record_path(store, native_key)
    if not bounded_path.is_file():
        return False, f"no bounded fallback record found at {bounded_path}", None
    try:
        rec = json.loads(bounded_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return False, f"bounded fallback record is damaged: {exc}", None
    if not isinstance(rec, dict):
        return False, "bounded fallback record is damaged (expected JSON object)", None
    if rec.get("native_key") != native_key:
        return False, f"stale or mismatched native_key in bounded record ({rec.get('native_key')!r} != {native_key!r})", None
    if rec.get("package") != pkg:
        return False, f"mismatched package in bounded record ({rec.get('package')!r} != {pkg!r})", None
    if rec.get("module") != module:
        return False, f"mismatched module in bounded record ({rec.get('module')!r} != {module!r})", None
    if rec.get("invariant") != invariant:
        return False, f"mismatched invariant in bounded record ({rec.get('invariant')!r} != {invariant!r})", None
    if rec.get("initializer") != init:
        return False, f"mismatched initializer in bounded record ({rec.get('initializer')!r} != {init!r})", None
    rec_depth = rec.get("depth")
    if type(rec_depth) is not int:
        return False, f"damaged depth in bounded record ({rec_depth!r})", None
    if rec_depth < depth:
        return False, f"bounded record depth {rec_depth} is shorter than required depth {depth}", None
    if rec_depth != depth:
        return False, f"mismatched depth in bounded record ({rec_depth} != {depth})", None
    if rec.get("options") != list(options):
        return False, f"mismatched options in bounded record ({rec.get('options')!r} != {list(options)!r})", None
    if rec.get("result") != "passed":
        return False, f"bounded record result is {rec.get('result')!r}, not 'passed'", None
    date_val = rec.get("date")
    if not isinstance(date_val, str) or not date_val.strip():
        return False, "bounded record is missing date", None
    java_log_str = rec.get("log")
    java_log_hash = rec.get("log_hash")
    if (
        not isinstance(java_log_str, str)
        or not java_log_str
        or not isinstance(java_log_hash, str)
        or not HEX64_RE.match(java_log_hash)
    ):
        return False, "bounded record Java log metadata is missing or damaged", None
    java_log = Path(java_log_str)
    if not java_log.is_file():
        return False, f"Java bounded log is missing: {java_log}", None
    if sha256_file(java_log) != java_log_hash:
        return False, f"Java bounded log is damaged (SHA-256 mismatch): {java_log}", None
    try:
        java_text = java_log.read_text(encoding="utf-8", errors="replace")
    except OSError as exc:
        return False, f"Java bounded log is unreadable: {exc}", None
    ok_java, detail_java, rep_ver = verify_apalache_bounded_log(java_text)
    if not ok_java:
        return False, detail_java, None
    return True, "NoError", {
        "native_key": native_key,
        "native_log": str(native_log),
        "native_log_hash": native_log_hash,
        "date": date_val,
        "log": str(java_log),
        "log_hash": java_log_hash,
        "apalache_version": rep_ver,
    }


def named_search(command, limit):
    refuting = command[1] == "refute"
    spec = Path(command[2]).resolve()
    files, missing = collect_quint_files(spec.parent, spec.name)
    if missing or not Path(command[0]).is_file():
        return run_cmd_safe(command, timeout=limit)
    closure = [(spec.parent / p, h) for p, h in files]
    name = command[3] if refuting else command[command.index("--invariant") + 1]

    def classify(result):
        if is_mutant_veil_no_verdict(result, refute=refuting):
            return "no verdict"
        status, _ = native_verdict(name, result, refute=refuting)
        return "passed" if status == ("violated" if refuting else "holds") else "failed"

    # Positive invariant results are also checked by CheckCacheStore against
    # the complete coverage payload, including depth and tool versions.
    return quint_search.search(REPO_ROOT, closure, [command[0], str(spec), command[1], *command[3:]],
                               limit, lambda: run_cmd_safe(command, timeout=limit),
                               classify, cold=not refuting or COLD_SEARCHES)


COLD_SEARCHES = False


def refute(spec, module, invariant, limit):
    raven = resolve_tool_binary("raven-quint", default_path=REPO_ROOT / "bin/raven-quint")
    result = named_search([raven, "refute", str(spec), invariant, "--main", module], limit)
    return native_verdict(invariant, result, refute=True)


def run_witness(
    spec_path: Path,
    spec_rel: str,
    module: str,
    witness: str,
    *,
    quint_bin: str = "quint",
    quint_timeout: int = 180,
) -> tuple[bool, str]:
    if quint_bin == "quint":
        status, detail = refute(spec_path, module, witness, quint_timeout)
        if status == "violated":
            return True, detail
        return False, f"Quint witness without positive violation evidence: {witness} in {spec_rel}: {detail}"
    # Explicit simulator overrides exercise the original failure-injection path.
    rc, out, err, err_kind, err_msg = run_cmd_safe(
        [
            quint_bin,
            "run",
            str(spec_path),
            "--main",
            module,
            "--backend",
            "rust",
            "--invariant",
            witness,
            "--max-samples",
            "5000",
            "--max-steps",
            "40",
            "--seed",
            "42",
            "--verbosity",
            "1",
        ],
        timeout=quint_timeout,
    )
    ok, kind, detail = verify_quint_invariant_violated(witness, rc, out, err, err_kind, err_msg)
    if ok:
        return True, detail
    if kind == "not_violated":
        return False, f"Quint witness not reached (not violated): {witness} in {spec_rel}"
    return False, f"Quint witness check failed ({witness} in {spec_rel}): {detail}"


def _copy_quint_spec_tree(project_root: Path, dst_root: Path, pkg_cfg: dict) -> Path:
    """Copy a Quint spec and all its non-extracted transitive local imports into dst_root."""
    spec_rel = Path(pkg_cfg["spec"])
    ext_rel = Path(pkg_cfg["extracted"]).as_posix()
    spec_files, _ = collect_quint_files(project_root, pkg_cfg["spec"], pkg_cfg["extracted"])
    for rel, _ in spec_files:
        if rel == ext_rel or os.path.isabs(rel):
            continue
        src = project_root / rel
        if src.is_file():
            dst = dst_root / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, dst)
    spec_dst = dst_root / spec_rel
    spec_dst.parent.mkdir(parents=True, exist_ok=True)
    if not spec_dst.is_file():
        shutil.copyfile(project_root / spec_rel, spec_dst)
    return spec_dst


def _copy_lean_proof_tree(project_root: Path, dst_root: Path, pkg_cfg: dict) -> Path:
    """Copy a Lean proof and all its non-extracted transitive local imports into dst_root."""
    proof_rel = Path(pkg_cfg["proof"])
    ext_rel = Path(pkg_cfg["extracted"]).as_posix()
    lean_files, _ = collect_lean_files(project_root, pkg_cfg["proof"])
    for rel, _ in lean_files:
        if rel == ext_rel or os.path.isabs(rel):
            continue
        src = project_root / rel
        if src.is_file():
            dst = dst_root / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, dst)
    proof_dst = dst_root / proof_rel
    proof_dst.parent.mkdir(parents=True, exist_ok=True)
    if not proof_dst.is_file():
        shutil.copyfile(project_root / proof_rel, proof_dst)
    return proof_dst


def run_fault_probe(
    project_root: Path,
    pkg: str,
    pkg_cfg: dict,
    proc_info: dict,
    work_dir: Path,
    *,
    quint_bin: str = "quint",
    quint_timeout: int = 180,
) -> tuple[bool, str]:
    proc_name = proc_info["name"]
    probe_dir = work_dir / "probe" / f"{pkg}_{proc_name}"
    if probe_dir.exists():
        shutil.rmtree(probe_dir)
    pkg_copy = probe_dir / "pkg"
    shutil.copytree(project_root / "core" / pkg, pkg_copy)

    src_file = Path(proc_info["file"])
    dst_file = pkg_copy / src_file.name
    src_bytes = dst_file.read_bytes()
    off = proc_info["body_insert_offset"]
    if off < 0 or off > len(src_bytes):
        return False, f"cannot locate body start for {pkg}.{proc_name}"
    probe_bytes = b"\n\t_raven_probe_a: u8 = 255\n\t_raven_probe_b := _raven_probe_a + 1\n\tif _raven_probe_b == 0 {}\n"
    dst_file.write_bytes(src_bytes[:off] + probe_bytes + src_bytes[off:])

    extracted_rel = Path(pkg_cfg["extracted"])
    ext_dst = probe_dir / extracted_rel
    ext_dst.parent.mkdir(parents=True, exist_ok=True)
    spec_dst = _copy_quint_spec_tree(project_root, probe_dir, pkg_cfg)

    rc_ext, out_ext, err_ext, ek_ext, em_ext = run_cmd_safe([
        str(REPO_ROOT / "bin" / "raven-ir"),
        "extract-quint",
        "--fragment=advanced",
        str(pkg_copy),
        "-o",
        str(ext_dst),
    ])
    if ek_ext or rc_ext != 0:
        detail = em_ext or (err_ext.strip() or out_ext.strip())
        return False, f"fault probe extraction failed for {pkg}.{proc_name}: {detail}"

    replay_cfg = pkg_cfg.get("replay", {})
    seed = str(replay_cfg.get("seed", 42))
    steps = str(replay_cfg.get("steps", 30))
    inv_name = str(pkg_cfg.get("invariant") or "safe")
    if quint_bin == "quint" and int(steps) <= 60 and seed == "42":
        status, detail = refute(spec_dst, pkg_cfg["module"], inv_name, quint_timeout)
        if status == "violated":
            return True, detail
        if status == "holds":
            return False, f"fault probe not caught: {detail}"
        return False, f"fault probe tool failed for {pkg}.{proc_name}: {detail}"
    rc_sim, out_sim, err_sim, ek_sim, em_sim = run_cmd_safe(
        [
            quint_bin,
            "run",
            str(spec_dst),
            "--main",
            pkg_cfg["module"],
            "--backend",
            "rust",
            "--invariant",
            inv_name,
            "--max-samples",
            "300",
            "--max-steps",
            steps,
            "--seed",
            seed,
            "--verbosity",
            "1",
        ],
        timeout=quint_timeout,
    )
    ok, kind, detail = verify_quint_invariant_violated(inv_name, rc_sim, out_sim, err_sim, ek_sim, em_sim)
    if ok:
        return True, f"{inv_name} violated on injected fault"
    if kind == "not_violated":
        return False, f"fault probe not caught: {inv_name} did not fail on injected fault in {pkg}.{proc_name}"
    return False, f"fault probe tool failed for {pkg}.{proc_name}: {detail}"


def _topo_sort_lean_files(project_root: Path, root_rel: str) -> list[str]:
    """Return local Lean source paths in post-order (dependencies before dependents)."""
    order: list[str] = []
    visited: set[str] = set()

    def _visit(rel: str) -> None:
        norm = Path(rel).as_posix()
        if norm in visited:
            return
        visited.add(norm)
        full = project_root / norm
        if not full.is_file():
            return
        try:
            text = full.read_text(encoding="utf-8")
        except OSError:
            return
        for mod in parse_lean_imports(text):
            child_rel = mod.replace(".", "/") + ".lean"
            if (project_root / child_rel).is_file():
                _visit(child_rel)
        order.append(norm)

    _visit(root_rel)
    return order


def _lean_dependents_in_topo_order(src_root: Path, root_rel: str, target_rel: str) -> list[str]:
    """Return local Lean modules in topological order from target_rel through all transitive dependents."""
    target = Path(target_rel).as_posix()
    root = Path(root_rel).as_posix()
    topo = _topo_sort_lean_files(src_root, root)
    dirty: set[str] = {target}
    to_compile: list[str] = []
    for rel in topo:
        if rel == target:
            to_compile.append(rel)
            continue
        full = src_root / rel
        imports: set[str] = set()
        if full.is_file():
            try:
                for mod in parse_lean_imports(full.read_text(encoding="utf-8")):
                    child_rel = mod.replace(".", "/") + ".lean"
                    if (src_root / child_rel).is_file():
                        imports.add(Path(child_rel).as_posix())
            except OSError:
                pass
        if imports & dirty:
            dirty.add(rel)
            to_compile.append(rel)
    if target not in to_compile:
        to_compile.insert(0, target)
    if root not in to_compile:
        to_compile.append(root)
    return to_compile


def _compile_lean_file_direct(
    lean_bin: str,
    src_root: Path,
    src_rel: str,
    olean_dir: Path,
    timeout: int = 900,
) -> tuple[int | None, str, str, str | None, str]:
    """Compile one Lean module directly with `lean -DwarningAsError=true` into olean_dir."""
    src_path = src_root / src_rel
    out_olean = olean_dir / Path(src_rel).with_suffix(".olean")
    out_olean.parent.mkdir(parents=True, exist_ok=True)
    return run_cmd_safe(
        [
            lean_bin,
            "-DwarningAsError=true",
            f"--root={src_root}",
            "-o",
            str(out_olean),
            str(src_path),
        ],
        env={"LEAN_PATH": str(olean_dir)},
        timeout=timeout,
    )


def _copy_unchanged_oleans(base_olean_dir: Path, dst_olean_dir: Path, exclude_rels: set[str]) -> None:
    """Copy precompiled .olean/.ir artifacts from base_olean_dir except excluded Lean source relpaths."""
    excluded_stems = {Path(rel).with_suffix("").as_posix() for rel in exclude_rels}
    for src in sorted(base_olean_dir.rglob("*")):
        if not src.is_file():
            continue
        rel = src.relative_to(base_olean_dir).as_posix()
        if not _safe_lean_artifact_rel(rel):
            continue
        stem = rel
        for sfx in (".olean.server", ".olean.private", ".olean", ".ir.sig", ".ir"):
            if stem.endswith(sfx):
                stem = stem[: -len(sfx)]
                break
        if stem in excluded_stems:
            continue
        dst = dst_olean_dir / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)


def evaluate_mutant(
    project_root: Path,
    pkg: str,
    pkg_cfg: dict,
    site: dict,
    work_dir: Path,
    mutant_id: str,
    *,
    quint_bin: str = "quint",
    quint_timeout: int = 180,
    apalache_timeout: int = 180,
    decl_ranges_by_file: dict[str, list[dict]] | None = None,
    functional_cone: set[str] | None = None,
    base_olean_dir: Path | None = None,
) -> tuple[str, str, bool]:
    """Return (status, detail, functional_killed) where status in {'killed', 'survived', 'invalid', 'error'}."""
    mut_root = work_dir / "mut" / mutant_id
    if mut_root.exists():
        shutil.rmtree(mut_root)
    mut_pkg = mut_root / "core" / pkg
    shutil.copytree(project_root / "core" / pkg, mut_pkg)

    src_file = Path(site["file"])
    dst_file = mut_pkg / src_file.name
    src_bytes = dst_file.read_bytes()
    start = site["start"]
    end = site["end"]
    if start < 0 or end < start or end > len(src_bytes):
        return "invalid", f"invalid mutant byte span [{start}:{end}]", False
    repl_bytes = site["replacement"].encode("utf-8")
    dst_file.write_bytes(src_bytes[:start] + repl_bytes + src_bytes[end:])

    kind = pkg_cfg["kind"]
    raven_ir_bin = resolve_tool_binary("raven-ir", default_path=REPO_ROOT / "bin" / "raven-ir")
    raven_lean_bin = resolve_tool_binary("raven-lean", default_path=REPO_ROOT / "bin" / "raven-lean")
    raven_quint_bin = resolve_tool_binary("raven-quint", default_path=REPO_ROOT / "bin" / "raven-quint")
    lean_bin = resolve_tool_binary("lean")
    custom_raven_lean = bool(os.environ.get("RAVEN_TOOL_RAVEN_LEAN", "").strip())
    try:
        with raven_verify_slot():
            if kind == "lean":
                ext_rel = Path(pkg_cfg["extracted"]).as_posix()
                proof_rel = Path(pkg_cfg["proof"]).as_posix()
                ext_dst = mut_root / ext_rel
                ext_dst.parent.mkdir(parents=True, exist_ok=True)
                rc_ext, out_ext, err_ext, ek_ext, em_ext = run_cmd_safe([
                    raven_ir_bin,
                    "extract-lean",
                    "--fragment=advanced",
                    str(mut_pkg),
                    "-o",
                    str(ext_dst),
                ])
                if ek_ext or rc_ext is None or rc_ext < 0:
                    detail = em_ext or f"signal {-rc_ext if rc_ext is not None else 'unknown'}"
                    return "error", f"raven-ir extract-lean failed: {detail}", False
                if rc_ext != 0:
                    return "invalid", "did not compile/extract", False
                proof_dst = _copy_lean_proof_tree(project_root, mut_root, pkg_cfg)
                lean_files, _ = collect_lean_files(project_root, pkg_cfg["proof"])
                allowed_proof_rels = {rel for rel, _ in lean_files if rel != ext_rel}
                allowed_proof_rels.add(proof_rel)
                olean_dir = mut_root / "olean"
                olean_dir.mkdir(parents=True, exist_ok=True)
                if base_olean_dir is not None and base_olean_dir.is_dir() and not custom_raven_lean:
                    # Reuse all precompiled unchanged local .oleans once; compile the mutated
                    # extracted module and every module transitively importing it in topological order.
                    compile_order = _lean_dependents_in_topo_order(mut_root, proof_rel, ext_rel)
                    _copy_unchanged_oleans(base_olean_dir, olean_dir, set(compile_order))
                    rc_l, out_l, err_l, ek_l, em_l = 0, "", "", None, ""
                    for rel in compile_order:
                        rc_l, out_l, err_l, ek_l, em_l = _compile_lean_file_direct(
                            lean_bin, mut_root, rel, olean_dir, timeout=900
                        )
                        if ek_l or rc_l is None or rc_l != 0:
                            break
                else:
                    rc_l, out_l, err_l, ek_l, em_l = run_cmd_safe(
                        [raven_lean_bin, "olean", str(proof_dst)],
                        env={"RAVEN_LEAN_SRC": str(mut_root), "RAVEN_LEAN_OLEAN": str(olean_dir)},
                        timeout=900,
                    )
                return verify_lean_mutant_result(
                    rc_l,
                    out_l,
                    err_l,
                    ek_l,
                    em_l,
                    mut_root,
                    allowed_proof_rels,
                    ext_rel,
                    decl_ranges_by_file or {},
                    functional_cone or set(),
                )
            else:
                ext_dst = mut_root / pkg_cfg["extracted"]
                ext_dst.parent.mkdir(parents=True, exist_ok=True)
                rc_ext, out_ext, err_ext, ek_ext, em_ext = run_cmd_safe([
                    raven_ir_bin,
                    "extract-quint",
                    "--fragment=advanced",
                    str(mut_pkg),
                    "-o",
                    str(ext_dst),
                ])
                if ek_ext or rc_ext is None or rc_ext < 0:
                    detail = em_ext or f"signal {-rc_ext if rc_ext is not None else 'unknown'}"
                    return "error", f"raven-ir extract-quint failed: {detail}", False
                if rc_ext != 0:
                    return "invalid", "did not compile/extract", False
                spec_dst = _copy_quint_spec_tree(project_root, mut_root, pkg_cfg)
                inv_name = str(pkg_cfg.get("invariant") or "safe")
                verify_mods = pkg_cfg.get("verify_modules") or [pkg_cfg["module"]]
                checks = []
                for ventry in verify_mods:
                    vmod = ventry["module"] if isinstance(ventry, dict) else ventry
                    vinit = ventry.get("init") if isinstance(ventry, dict) else None
                    vinv = (ventry.get("invariant") if isinstance(ventry, dict) else None) or inv_name
                    vopts = list((ventry.get("options") if isinstance(ventry, dict) else None) or pkg_cfg.get("apalache_options") or [])
                    label = f"{vmod}:{vinit}" if vinit else vmod
                    vcmd = [
                        raven_quint_bin,
                        "verify",
                        str(spec_dst),
                        "--main",
                        vmod,
                        "--invariant",
                        vinv,
                    ]
                    if vinit:
                        vcmd.extend(["--init", vinit])
                    vcmd.extend(vopts)
                    checks.append((vmod, vinit, vinv, vopts, label, vcmd))
                same_single_verify = (
                    len(checks) == 1
                    and checks[0][0] == pkg_cfg["module"]
                    and checks[0][1] is None
                    and checks[0][2] == inv_name
                    and not checks[0][3]
                )
                if quint_bin == "quint":
                    raw_ref = named_search(
                        [raven_quint_bin, "refute", str(spec_dst), inv_name, "--main", pkg_cfg["module"]],
                        quint_timeout,
                    )
                    status, detail = native_verdict(inv_name, raw_ref, refute=True)
                    if status == "violated":
                        return "killed", f"Quint invariant violated ({detail})", True
                    if status == "holds" and same_single_verify:
                        return "survived", "Quint invariant held", False
                    if status == "error":
                        if is_mutant_veil_no_verdict(raw_ref, refute=True):
                            if same_single_verify:
                                return "not_decided", f"Quint mutant not decided (Veil: no verdict: {detail})", False
                            # pkg_cfg["module"] is a simulation module and verify_modules defines
                            # distinct Veil-checkable module(s); proceed to verify_modules below.
                        else:
                            return "error", f"Quint mutant refutation failed: {detail}", False
                else:
                    rc_sim, out_sim, err_sim, ek_sim, em_sim = run_cmd_safe(
                        [
                            quint_bin,
                            "run",
                            str(spec_dst),
                            "--main",
                            pkg_cfg["module"],
                            "--backend",
                            "rust",
                            "--invariant",
                            inv_name,
                            "--max-samples",
                            "2000",
                            "--max-steps",
                            "35",
                            "--seed",
                            "42",
                            "--verbosity",
                            "1",
                        ],
                        timeout=quint_timeout,
                    )
                    ok_v, kind_v, detail_v = verify_quint_invariant_violated(
                        inv_name, rc_sim, out_sim, err_sim, ek_sim, em_sim
                    )
                    if ok_v:
                        return "killed", "Quint invariant violated (simulation)", True
                    if kind_v in ("timeout", "start_failed", "crashed", "no_evidence"):
                        return "error", f"Quint mutant simulation failed: {detail_v}", False
                had_no_verdict = False
                no_verdict_detail = ""
                for _vmod, _vinit, inv, _vopts, label, command in checks:
                    raw_v = named_search(command, apalache_timeout)
                    status, detail = native_verdict(inv, raw_v)
                    if status == "violated":
                        return "killed", f"Quint invariant violated ({label}.{inv})", True
                    if status == "error":
                        if is_mutant_veil_no_verdict(raw_v, refute=False):
                            had_no_verdict = True
                            no_verdict_detail = f"{label}.{inv}: {detail}"
                            continue
                        return "error", f"Quint mutant check failed ({label}.{inv}): {detail}", False
                if had_no_verdict:
                    return "not_decided", f"Quint mutant not decided (Veil: no verdict: {no_verdict_detail})", False
                return "survived", "Quint invariant held", False
    finally:
        shutil.rmtree(mut_root, ignore_errors=True)


def _extract_quint_module_body(code: str, mod_name: str) -> str | None:
    """Return the balanced-brace body of `module <mod_name> { ... }`, or None if missing/ambiguous."""
    matches = list(re.finditer(rf"\bmodule\s+{re.escape(mod_name)}\s*\{{", code))
    if len(matches) != 1:
        return None
    start = matches[0].end()
    depth = 1
    i = start
    n = len(code)
    in_str = False
    while i < n and depth > 0:
        ch = code[i]
        if in_str:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == '"':
                in_str = False
        else:
            if ch == '"':
                in_str = True
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return code[start:i]
        i += 1
    return None


def invariant_parts_problem(spec_text: str, whole: str, entries: list) -> str | None:
    """Entries may name parts of the invariant, to be checked side by side. Together they must be all of it:
    for each (module, init) the spec has to define the whole as exactly the conjunction of the named parts."""
    groups: dict[tuple, list[str]] = {}
    for e in entries:
        inv = (e.get("invariant") if isinstance(e, dict) else None) or whole
        where = (e["module"], e.get("init")) if isinstance(e, dict) else (e, None)
        groups.setdefault(where, []).append(inv)
    code = re.sub(r"//[^\n]*|/\*.*?\*/", "", spec_text, flags=re.S)
    has_modules = re.search(r"\bmodule\s+\w+\s*\{", code) is not None
    for where, parts in groups.items():
        if whole in parts:
            continue
        scope = _extract_quint_module_body(code, where[0]) if has_modules else code
        if scope is None:
            return f"checked invariants {sorted(parts)} of {where[0]} are not all parts of '{whole}' (module not found)"
        defs = re.findall(rf"\bval\s+{re.escape(whole)}\s*=\s*and\s*\{{([\w\s,]*)\}}", scope)
        named = [n.strip() for n in defs[0].split(",") if n.strip()] if len(defs) == 1 else None
        if named is None or sorted(named) != sorted(parts):
            return f"checked invariants {sorted(parts)} of {where[0]} are not all parts of '{whole}' ({named})"
    return None


def _extract_apalache_version_opt(opts: list[str]) -> str | None:
    for i, opt in enumerate(opts):
        if opt.startswith("--apalache-version="):
            return opt.split("=", 1)[1].strip() or None
        if opt == "--apalache-version" and i + 1 < len(opts):
            return opts[i + 1].strip() or None
    return None


def run_coverage(args: argparse.Namespace) -> int:
    global COLD_SEARCHES
    COLD_SEARCHES = args.no_cache
    t0 = time.monotonic()
    project_root = Path(args.root).resolve()
    map_path = Path(args.map).resolve() if args.map else project_root / "coverage" / "map.json"
    thresh_path = Path(args.thresholds).resolve() if args.thresholds else project_root / "coverage" / "thresholds.json"
    work_dir = Path(args.work_dir).resolve() if args.work_dir else raven_output(project_root) / "coverage"
    out_path = Path(args.out).resolve() if args.out else work_dir / "report.json"
    check_cache_dir = Path(args.check_cache_dir).resolve() if args.check_cache_dir else (work_dir / "check_cache")

    work_dir.mkdir(parents=True, exist_ok=True)
    out_path.parent.mkdir(parents=True, exist_ok=True)

    cov_map = json.loads(map_path.read_text(encoding="utf-8"))
    thresholds = json.loads(thresh_path.read_text(encoding="utf-8"))
    scan_bin = ensure_odin_scan(raven_output(REPO_ROOT) / "coverage")
    check_store = CheckCacheStore(check_cache_dir)
    cur_env = base_env()
    raven_commit = subprocess.check_output(
        ["git", "-C", str(REPO_ROOT / "vendor/raven"), "rev-parse", "HEAD"], text=True
    ).strip()
    raven_lean_bin = resolve_tool_binary("raven-lean", default_path=REPO_ROOT / "bin" / "raven-lean", env=cur_env)
    raven_quint_bin = resolve_tool_binary("raven-quint", default_path=REPO_ROOT / "bin" / "raven-quint", env=cur_env)
    lean_bin = resolve_tool_binary("lean", env=cur_env)

    phase_timings: dict[str, float] = {}
    failures: list[str] = []
    packages_cfg: dict[str, dict] = cov_map.get("packages", {})
    procedures_cfg: dict[str, dict] = cov_map.get("procedures", {})

    # ------------------------------------------------------------------
    # Step 1: Enumerate core/ recursively and enforce flat package layout (LE7)
    # ------------------------------------------------------------------
    t_step1 = time.monotonic()
    core_dir = project_root / "core"
    core_pkg_dirs: list[Path] = []
    inventoried_core_files: list[str] = []
    nested_core_dirs: set[Path] = set()
    if not core_dir.is_dir():
        failures.append(f"core directory not found: {core_dir}")
    else:
        top_pkgs_with_prod: set[str] = set()
        for odin_file in sorted(core_dir.rglob("*.odin")):
            rel = odin_file.relative_to(core_dir)
            if any(part.startswith(".") for part in rel.parts):
                continue
            if _is_odin_test_file(odin_file):
                continue
            if len(rel.parts) == 1:
                failures.append(f"unsupported core layout: loose production file core/{rel.as_posix()}")
            elif len(rel.parts) > 2:
                nested_core_dirs.add(odin_file.parent)
                failures.append(
                    f"unsupported core layout: nested core package core/{rel.parent.as_posix()} (file core/{rel.as_posix()})"
                )
            else:
                top_pkgs_with_prod.add(rel.parts[0])
                inventoried_core_files.append(f"core/{rel.as_posix()}")

        for child in sorted(core_dir.iterdir()):
            if child.is_dir() and not child.name.startswith("."):
                if child.name in top_pkgs_with_prod:
                    core_pkg_dirs.append(child)
                else:
                    failures.append(f"empty core package directory: core/{child.name}")

    enumerated: dict[str, dict] = {}
    pkg_procs: dict[str, list[dict]] = {}
    for pkg_dir in core_pkg_dirs:
        pkg = pkg_dir.name
        r = run_cmd([str(scan_bin), "procs", str(pkg_dir)])
        try:
            parsed = json.loads(r.stdout) if r.stdout.strip() else {"procs": [], "errors": [r.stderr.strip()]}
        except json.JSONDecodeError:
            failures.append(f"odin_scan failed on core/{pkg}: {r.stderr.strip() or r.stdout.strip()}")
            continue
        for err in parsed.get("errors", []):
            failures.append(f"scan error in core/{pkg}: {err}")
        pkg_procs[pkg] = parsed.get("procs", [])
        for p in pkg_procs[pkg]:
            key = f"{pkg}.{p['name']}"
            enumerated[key] = {"pkg": pkg, **p}

    for ndir in sorted(nested_core_dirs):
        nrel = ndir.relative_to(core_dir).as_posix()
        r = run_cmd([str(scan_bin), "procs", str(ndir)])
        if r.stdout.strip():
            try:
                parsed = json.loads(r.stdout)
                for p in parsed.get("procs", []):
                    failures.append(f"unmapped procedure in nested package: {nrel}.{p['name']}")
            except json.JSONDecodeError:
                pass

    if not enumerated:
        failures.append("empty core procedure inventory: no procedures found under core/")

    enum_keys = set(enumerated.keys())
    map_keys = set(procedures_cfg.keys())
    unmapped = sorted(enum_keys - map_keys)
    stale = sorted(map_keys - enum_keys)
    for k in unmapped:
        failures.append(f"unmapped procedure: {k}")
    for k in stale:
        failures.append(f"stale entry: {k}")

    exempt_keys: set[str] = set()
    lean_mapped: dict[str, dict] = {}
    quint_mapped: dict[str, dict] = {}
    mapped_item_total = 0
    mapped_item_passed = 0

    min_reason = int(thresholds.get("min_exemption_reason_chars", 40))
    for key in sorted(enum_keys & map_keys):
        entry = procedures_cfg[key]
        pkg = enumerated[key]["pkg"]
        if "exempt" in entry:
            exempt_keys.add(key)
            reason = str(entry.get("exempt", "")).strip()
            if len(reason) < min_reason:
                failures.append(f"exemption reason too short for {key} ({len(reason)} < {min_reason} chars)")
            test_name = entry.get("test")
            if not test_name:
                failures.append(f"exemption without test for {key}")
            else:
                ok_t, msg_t = run_exemption_test(project_root, pkg, test_name, work_dir)
                if not ok_t:
                    failures.append(f"exemption without test ({key}): {msg_t}")
        else:
            has_lean = bool(entry.get("lean"))
            has_quint = bool(entry.get("quint"))
            if not has_lean and not has_quint:
                failures.append(f"empty mapping for {key}: must specify lean, quint, or exempt")
            if has_lean:
                nf_thm = (entry.get("no_fault") or {}).get("theorem")
                non_nf = [t for t in entry["lean"] if t != nf_thm]
                if not non_nf:
                    failures.append(f"Lean mapping for {key} must include a theorem other than no_fault")
                lean_mapped[key] = entry
            if has_quint:
                quint_mapped[key] = entry
    phase_timings["step1_enumerate_seconds"] = round(time.monotonic() - t_step1, 2)

    # ------------------------------------------------------------------
    # Raven verify (single source of truth when raven.json is present)
    # ------------------------------------------------------------------
    use_raven_verify = _can_use_raven_verify(args, project_root)
    rv: dict | None = None
    manifest_problems: list[str] = []
    if use_raven_verify:
        manifest_problems = raven_manifest.validate_manifest(project_root, cov_map)
        for mp in manifest_problems:
            failures.append(f"raven.json consistency error: {mp}")
        rv = _run_raven_verify(project_root, HEAVY_WORKERS, bool(args.no_cache))
        phase_timings["raven_verify_seconds"] = rv["elapsed"]
        if not rv["ok"]:
            detail = rv["error_msg"] or (rv["stderr"] or rv["stdout"]).strip()[-600:]
            failures.append(f"raven verify failed (exit {rv['rc']}): {detail}")

    # ------------------------------------------------------------------
    # Step 2: Freshness of extractions
    # ------------------------------------------------------------------
    t_step2 = time.monotonic()
    freshness_ok: dict[str, bool] = {}
    for pkg, cfg in sorted(packages_cfg.items()):
        if pkg not in pkg_procs:
            continue
        ext_rel = Path(cfg["extracted"]).as_posix()
        rv_ext = rv["extractions"].get(ext_rel) if (rv and rv["ok"]) else None
        if rv_ext is not None and rv_ext["ok"]:
            freshness_ok[pkg] = True
            continue
        pkg_dir = project_root / "core" / pkg
        ext_file = project_root / cfg["extracted"]
        if cfg["kind"] == "lean":
            r = run_cmd([
                str(REPO_ROOT / "bin" / "raven-ir"),
                "check-lean",
                "--fragment=advanced",
                str(pkg_dir),
                str(ext_file),
            ])
        else:
            r = run_cmd([
                str(REPO_ROOT / "bin" / "raven-ir"),
                "check-quint",
                "--fragment=advanced",
                str(pkg_dir),
                str(ext_file),
            ])
        ok_f = r.returncode == 0
        freshness_ok[pkg] = ok_f
        if not ok_f:
            detail = (r.stderr or r.stdout).strip()
            failures.append(f"edited or stale extraction for core/{pkg} ({cfg['extracted']}): {detail}")
    phase_timings["step2_freshness_seconds"] = round(time.monotonic() - t_step2, 2)

    # ------------------------------------------------------------------
    # Step 3: Compile Lean proofs (reusing verified .olean artifacts when unchanged)
    # ------------------------------------------------------------------
    t_step3 = time.monotonic()
    olean_dir = work_dir / "olean"
    if olean_dir.exists():
        shutil.rmtree(olean_dir)
    olean_dir.mkdir(parents=True, exist_ok=True)

    proof_files: list[str] = []
    proof_to_pkgs: dict[str, list[str]] = {}
    for key, entry in sorted(lean_mapped.items()):
        pkg = enumerated[key]["pkg"]
        pf = entry.get("proof") or packages_cfg.get(pkg, {}).get("proof")
        if pf:
            if pf not in proof_files:
                proof_files.append(pf)
            if pkg not in proof_to_pkgs.setdefault(pf, []):
                proof_to_pkgs[pf].append(pkg)

    lean_compiled_ok = True
    lean_proof_checks: list[dict] = []
    lean_proof_check_by_file: dict[str, dict] = {}
    if proof_files:
        lean_tools = probe_lean_compile_tools(cur_env)
        lean_options = ["-DwarningAsError=true", "olean"]
        lean_stage_root = work_dir / "lean_stage"
        if lean_stage_root.exists():
            shutil.rmtree(lean_stage_root)
        lean_stage_root.mkdir(parents=True, exist_ok=True)

        def _compile_or_reuse_proof(pf: str) -> tuple[dict, list[tuple[str, bytes]], str | None]:
            pt0 = time.monotonic()
            norm_pf = Path(pf).as_posix()
            target_olean_rel = Path(norm_pf).with_suffix(".olean").as_posix()
            lean_files, raw_imports = collect_lean_files(project_root, norm_pf)
            payload = {
                "schema_version": CHECK_CACHE_SCHEMA_VERSION,
                "kind": "lean_proof",
                "raven_commit": raven_commit,
                "proof": norm_pf,
                "files": lean_files,
                "imports": raw_imports,
                "options": lean_options,
                "tool_versions": {
                    "lean": lean_tools["lean"],
                    "raven_lean_sha256": lean_tools["raven_lean_sha256"],
                    "audit_driver_sha256": lean_tools["audit_driver_sha256"],
                    "audit_lean_sha256": lean_tools["audit_lean_sha256"],
                },
            }
            cache_key = canonical_cache_key(payload)
            if not args.no_cache and lean_tools["ok"]:
                hit = check_store.lookup_lean(cache_key, payload, target_olean_rel)
                if hit is not None:
                    entry_rec, loaded_artifacts = hit
                    rec = {
                        "proof": norm_pf,
                        "packages": sorted(proof_to_pkgs.get(pf, [])),
                        "ok": True,
                        "reused": True,
                        "status": "reused",
                        "ran_at": entry_rec["ran_at"],
                        "elapsed_seconds": round(time.monotonic() - pt0, 2),
                        "original_elapsed_seconds": entry_rec["elapsed_seconds"],
                        "cache_key": cache_key,
                    }
                    return rec, loaded_artifacts, None

            stage_dir = lean_stage_root / f"{re.sub(r'[^A-Za-z0-9_.-]+', '_', norm_pf)}_{os.getpid()}"
            if stage_dir.exists():
                shutil.rmtree(stage_dir)
            stage_dir.mkdir(parents=True, exist_ok=True)
            ran_at = utc_now_iso()
            rv_proof = rv["proofs"].get(norm_pf) if (rv and rv["ok"]) else None
            try:
                if rv_proof is not None and rv_proof["ok"]:
                    # Already proved & audited by `raven verify`; compile local imports then proof
                    # directly into stage_dir for Step 4's CheckAll.lean without re-running Audit.lean.
                    topo_files = _topo_sort_lean_files(project_root, norm_pf)
                    rc_ol, out_ol, err_ol, ek_ol, em_ol = 0, "", "", None, ""
                    for dep_rel in topo_files:
                        rc_ol, out_ol, err_ol, ek_ol, em_ol = _compile_lean_file_direct(
                            lean_bin, project_root, dep_rel, stage_dir, timeout=900
                        )
                        if ek_ol or rc_ol != 0:
                            break
                else:
                    rc_ol, out_ol, err_ol, ek_ol, em_ol = run_cmd_safe(
                        [raven_lean_bin, "olean", str(project_root / norm_pf)],
                        env={"RAVEN_LEAN_SRC": str(project_root), "RAVEN_LEAN_OLEAN": str(stage_dir)},
                        timeout=900,
                    )
                dt = round(time.monotonic() - pt0, 2)
                if ek_ol or rc_ol != 0:
                    detail = em_ol or (err_ol or out_ol).strip()
                    rec = {
                        "proof": norm_pf,
                        "packages": sorted(proof_to_pkgs.get(pf, [])),
                        "ok": False,
                        "reused": False,
                        "status": "no verdict" if ek_ol == "timeout" else "failed",
                        "ran_at": ran_at,
                        "elapsed_seconds": dt,
                        "original_elapsed_seconds": dt,
                        "cache_key": cache_key,
                    }
                    return rec, [], f"Lean proof compilation/audit failed ({pf}): {detail}"
                produced: list[tuple[str, bytes]] = []
                for fpath in sorted(stage_dir.rglob("*")):
                    if fpath.is_file():
                        rel = fpath.relative_to(stage_dir).as_posix()
                        if _safe_lean_artifact_rel(rel):
                            produced.append((rel, fpath.read_bytes()))
                if not any(rel == target_olean_rel for rel, _ in produced):
                    rec = {
                        "proof": norm_pf,
                        "packages": sorted(proof_to_pkgs.get(pf, [])),
                        "ok": False,
                        "reused": False,
                        "status": "no verdict" if ek_ol == "timeout" else "failed",
                        "ran_at": ran_at,
                        "elapsed_seconds": dt,
                        "original_elapsed_seconds": dt,
                        "cache_key": cache_key,
                    }
                    return rec, [], f"Lean proof compilation produced no {target_olean_rel} ({pf})"
                if lean_tools["ok"]:
                    check_store.put_lean(
                        cache_key,
                        payload,
                        produced,
                        ran_at=ran_at,
                        elapsed_seconds=dt,
                    )
                rec = {
                    "proof": norm_pf,
                    "packages": sorted(proof_to_pkgs.get(pf, [])),
                    "ok": True,
                    "reused": False,
                    "status": "ran",
                    "ran_at": ran_at,
                    "elapsed_seconds": dt,
                    "original_elapsed_seconds": dt,
                    "cache_key": cache_key,
                }
                return rec, produced, None
            finally:
                shutil.rmtree(stage_dir, ignore_errors=True)

        ol_results: dict[str, tuple[dict, list[tuple[str, bytes]], str | None]] = {}
        with ThreadPoolExecutor(max_workers=min(HEAVY_WORKERS, len(proof_files))) as pool:
            futs = {pool.submit(_compile_or_reuse_proof, pf): pf for pf in proof_files}
            for fut in as_completed(futs):
                ol_results[futs[fut]] = fut.result()

        # Materialize all verified/fresh .olean artifacts into olean_dir in deterministic order.
        for pf in proof_files:
            rec, artifacts, err_msg = ol_results[pf]
            lean_proof_checks.append(rec)
            lean_proof_check_by_file[pf] = rec
            if err_msg is not None:
                lean_compiled_ok = False
                failures.append(err_msg)
            else:
                for rel, data in artifacts:
                    dst = olean_dir / rel
                    atomic_write_bytes(dst, data)
        shutil.rmtree(lean_stage_root, ignore_errors=True)
    phase_timings["step3_lean_compile_seconds"] = round(time.monotonic() - t_step3, 2)

    # ------------------------------------------------------------------
    # Step 4: Always-on Lean axiom/sorry audit, mapped theorem & obligation checks
    # ------------------------------------------------------------------
    t_step4 = time.monotonic()
    # Cross-check raven-ir obligations per Lean package
    ir_obligations: dict[str, set[str]] = {}
    for pkg, cfg in sorted(packages_cfg.items()):
        if cfg["kind"] == "lean" and pkg in pkg_procs:
            r_ob = run_cmd([
                str(REPO_ROOT / "bin" / "raven-ir"),
                "obligations",
                "--fragment=advanced",
                str(project_root / "core" / pkg),
            ])
            if r_ob.returncode != 0:
                detail = (r_ob.stderr or r_ob.stdout).strip()
                failures.append(f"raven-ir obligations failed for core/{pkg}: {detail}")
                ir_obligations[pkg] = set()
            else:
                ir_obligations[pkg] = parse_obligations_output(r_ob.stdout)

    obligations_total = 0
    obligations_covered = 0
    obligations_uncovered: list[str] = []
    preconditions_report: dict[str, list[str]] = {}
    lean_pkg_stats: dict[str, dict] = {}
    lean_audit_report: dict = {"ran": False, "ok": False, "checked_modules": 0, "checked_declarations": 0, "problems": []}
    lean_decl_ranges: dict[str, list[dict]] = {}
    lean_functional_cones: dict[str, set[str]] = {}

    if lean_mapped and lean_compiled_ok:
        checker_items = []
        imports: list[str] = []
        for pf in proof_files:
            mod = lean_module_of_path(pf)
            if mod not in imports:
                imports.append(mod)
        for key, entry in sorted(lean_mapped.items()):
            pkg = enumerated[key]["pkg"]
            proc = enumerated[key]["name"]
            ns = packages_cfg[pkg]["namespace"]
            checker_items.append({
                "key": key,
                "namespace": ns,
                "proc": proc,
                "theorems": entry["lean"],
                "no_fault": entry.get("no_fault"),
            })
        check_lean_path = work_dir / "CheckAll.lean"
        check_json_path = work_dir / "lean_check.json"
        if check_json_path.exists():
            check_json_path.unlink()
        check_lean_path.write_text(
            generate_lean_checker(imports, checker_items, check_json_path),
            encoding="utf-8",
        )
        # Lean's module loader also invokes "lean" by name to locate its sysroot.
        # Keep it on the compiler that produced the .olean files, even with elan on PATH.
        checker_env = {"LEAN_PATH": str(olean_dir)}
        if Path(lean_bin).is_absolute():
            lean_tools_dir = work_dir / "lean-tools"
            lean_tools_dir.mkdir(exist_ok=True)
            for name in ("lean", "lake"):
                tool = lean_tools_dir / name
                tool.unlink(missing_ok=True)
                tool.symlink_to(Path(lean_bin).with_name(name))
            checker_env["PATH"] = str(lean_tools_dir) + os.pathsep + cur_env["PATH"]
        r_chk = run_cmd(
            [lean_bin, "--run", str(check_lean_path)],
            env=checker_env,
        )
        if r_chk.returncode != 0 or not check_json_path.is_file():
            failures.append(f"Lean theorem/obligation checker failed: {(r_chk.stderr or r_chk.stdout).strip()}")
        else:
            chk_data = json.loads(check_json_path.read_text(encoding="utf-8"))
            audit_info = chk_data.get("audit") or {}
            audit_problems = list(audit_info.get("problems", []))
            lean_audit_report = {
                "ran": True,
                "ok": len(audit_problems) == 0,
                "checked_modules": int(audit_info.get("checked_modules", 0)),
                "checked_declarations": int(audit_info.get("checked_declarations", 0)),
                "problems": audit_problems,
            }
            for prob in audit_problems:
                failures.append(f"Lean axiom/sorry audit failed: {prob}")
            raw_ranges = chk_data.get("decl_ranges") or {}
            if isinstance(raw_ranges, dict):
                lean_decl_ranges = {str(k): list(v) for k, v in raw_ranges.items() if isinstance(v, list)}
            for item in chk_data.get("results", []):
                key = item["key"]
                pkg = enumerated[key]["pkg"]
                proc = enumerated[key]["name"]
                cone_list = item.get("functional_cone") or []
                lean_functional_cones[key] = {str(x) for x in cone_list}
                pstat = lean_pkg_stats.setdefault(pkg, {
                    "procedures": 0,
                    "theorems_total": 0,
                    "theorems_passed": 0,
                    "obligations_total": 0,
                    "obligations_covered": 0,
                })
                pstat["procedures"] += 1
                for tr in item["theorems"]:
                    mapped_item_total += 1
                    pstat["theorems_total"] += 1
                    if tr.get("ok"):
                        mapped_item_passed += 1
                        pstat["theorems_passed"] += 1
                    else:
                        failures.append(f"Lean theorem check failed ({key}): {tr.get('error')}")
                nf = item["no_fault"]
                has_nf = bool(nf.get("has_no_fault_def"))
                if proc in ir_obligations.get(pkg, set()) and not has_nf:
                    failures.append(f"obligations cross-check failed: raven-ir reported obligations for {key} but {proc}_no_fault was not emitted")
                if has_nf:
                    obligations_total += 1
                    pstat["obligations_total"] += 1
                    preconditions_report[key] = nf.get("preconditions", [])
                    if nf.get("ok"):
                        obligations_covered += 1
                        pstat["obligations_covered"] += 1
                    else:
                        obligations_uncovered.append(key)
                        failures.append(f"no_fault obligation check failed ({key}): {nf.get('error')}")
    elif lean_mapped:
        for key, entry in sorted(lean_mapped.items()):
            mapped_item_total += len(entry["lean"])
    phase_timings["step4_lean_check_and_obligations_seconds"] = round(time.monotonic() - t_step4, 2)

    # ------------------------------------------------------------------
    # Step 5: Quint typecheck, Apalache verify (with check reuse), witnesses, fault probes
    # ------------------------------------------------------------------
    quint_pkg_stats: dict[str, dict] = {}
    quint_spec_ok: dict[str, bool] = {}
    quint_model_checks: list[dict] = []
    accepted_bounded_checks: list[dict] = []
    quint_wp_jobs: list[dict] = []
    quint_workers = max(1, min(HEAVY_WORKERS, int(args.quint_workers)))
    quint_timeout = max(1, int(args.quint_timeout))
    apalache_timeout = max(1, int(args.apalache_timeout))
    quint_bin = args.quint_bin
    quint_verify_tools_cache: dict[str | None, dict] = {}
    t_step5a_total = 0.0
    t_step5b_total = 0.0

    def _get_quint_verify_tools(ap_ver_opt: str | None) -> dict:
        if ap_ver_opt not in quint_verify_tools_cache:
            quint_verify_tools_cache[ap_ver_opt] = probe_quint_verify_tools(cur_env, ap_ver_opt)
        return quint_verify_tools_cache[ap_ver_opt]

    for pkg, cfg in sorted(packages_cfg.items()):
        if cfg["kind"] != "quint" or pkg not in pkg_procs:
            continue
        spec_path = project_root / cfg["spec"]
        module = cfg["module"]
        depth = int(cfg.get("depth", 6))
        default_inv = str(cfg.get("invariant") or "safe")
        qstat = quint_pkg_stats.setdefault(pkg, {
            "procedures": 0,
            "actions_total": 0,
            "actions_reached": 0,
            "witnesses_total": len(cfg.get("witnesses", [])),
            "witnesses_reached": 0,
            "obligations_total": 0,
            "obligations_covered": 0,
            "branches_total": 0,
            "branches_reached": 0,
            "missed_branches": [],
            "engine": QUINT_BACKEND,
            "scope": "all reachable states",
            "apalache_depth": depth,
            "apalache_ok": False,
            "apalache_reused": False,
            "apalache_checks": [],
        })

        # 5a. Typecheck (serialized; skipped when raven verify already checked this spec)
        spec_rel_norm = Path(cfg["spec"]).as_posix()
        rv_spec_models = rv["models"].get(spec_rel_norm) if (rv and rv["ok"]) else None
        if not (rv_spec_models and all(m["ok"] for m in rv_spec_models)):
            t_tc0 = time.monotonic()
            r_tc = run_cmd([raven_quint_bin, "check", str(spec_path)])
            t_step5a_total += time.monotonic() - t_tc0
            if r_tc.returncode != 0:
                failures.append(f"Quint typecheck failed ({cfg['spec']}): {(r_tc.stderr or r_tc.stdout).strip()}")
                quint_spec_ok[pkg] = False
                continue

        # Check mapped actions exist in spec text
        spec_text = spec_path.read_text(encoding="utf-8")
        pkg_quint_procs = [k for k in sorted(quint_mapped) if enumerated[k]["pkg"] == pkg]
        qstat["procedures"] = len(pkg_quint_procs)
        for key in pkg_quint_procs:
            for act in quint_mapped[key]["quint"]:
                mapped_item_total += 1
                if re.search(rf"\baction\s+{re.escape(act)}\b", spec_text):
                    mapped_item_passed += 1
                else:
                    failures.append(f"missing Quint action {act} in {cfg['spec']} (mapped from {key})")

        # 5b. Veil model check (taken from raven verify when available; otherwise direct + check_store)
        verify_mods = cfg.get("verify_modules") or [module]
        spec_files, missing_imports = collect_quint_files(project_root, cfg["spec"], cfg.get("extracted"))
        ap_t0 = time.monotonic()
        ap_all_ok = True
        pkg_ap_checks: list[dict] = []
        parts_problem = invariant_parts_problem(spec_text, default_inv, verify_mods)
        if parts_problem:
            failures.append(f"{cfg['spec']}: {parts_problem}")

        rv_spec_checks = rv["checks"].get(spec_rel_norm) if (rv and rv["ok"] and not manifest_problems) else None
        if rv_spec_checks and all(c["ok"] for c in rv_spec_checks):
            any_reused = all(c["reused"] for c in rv_spec_checks)
            total_rv_sec = round(sum(c["seconds"] for c in rv_spec_checks), 2)
            for ventry in verify_mods:
                vmod = ventry["module"] if isinstance(ventry, dict) else ventry
                vinit = ventry.get("init") if isinstance(ventry, dict) else None
                vinv = (ventry.get("invariant") if isinstance(ventry, dict) else None) or default_inv
                chk_rec = {
                    "pkg": pkg,
                    "spec": spec_rel_norm,
                    "module": vmod,
                    "init": vinit,
                    "invariant": vinv,
                    "depth": depth,
                    "engine": "veil",
                    "scope": "all reachable states",
                    "native_status": "holds",
                    "cold": bool(args.no_cache),
                    "bounded_fallback": False,
                    "ok": True,
                    "reused": any_reused,
                    "status": "reused" if any_reused else "ran",
                    "ran_at": rv["ran_at"],
                    "elapsed_seconds": total_rv_sec,
                    "original_elapsed_seconds": total_rv_sec,
                    "source": "raven_verify",
                }
                pkg_ap_checks.append(chk_rec)
                quint_model_checks.append(chk_rec)
            ap_elapsed = time.monotonic() - ap_t0
            t_step5b_total += ap_elapsed
            qstat["apalache_seconds"] = round(ap_elapsed, 2)
            qstat["apalache_ok"] = True
            qstat["apalache_checks"] = pkg_ap_checks
            qstat["apalache_reused"] = any_reused
            qstat["engine"] = "veil"
            qstat["scope"] = "all reachable states"
            qstat["bounded_fallback_count"] = 0
            quint_spec_ok[pkg] = True
            for w in cfg.get("witnesses", []):
                rv_ref = rv["refutes"].get((spec_rel_norm, w))
                if rv_ref is not None and rv_ref["ok"]:
                    qstat["witnesses_reached"] += 1
                else:
                    quint_wp_jobs.append({
                        "kind": "witness",
                        "pkg": pkg,
                        "cfg": cfg,
                        "spec_path": spec_path,
                        "module": module,
                        "witness": w,
                    })
            for key in pkg_quint_procs:
                quint_wp_jobs.append({
                    "kind": "probe",
                    "pkg": pkg,
                    "cfg": cfg,
                    "key": key,
                    "proc_info": enumerated[key],
                })
            continue

        def _run_apalache(vcmd: list[str]) -> tuple[str, float, tuple]:
            started, begun = utc_now_iso(), time.monotonic()
            result = named_search(vcmd, apalache_timeout)
            return started, round(time.monotonic() - begun, 2), result

        planned = []
        for ventry in verify_mods:
            vmod = ventry["module"] if isinstance(ventry, dict) else ventry
            vinit = ventry.get("init") if isinstance(ventry, dict) else None
            vinv = (ventry.get("invariant") if isinstance(ventry, dict) else None) or default_inv
            vopts = list((ventry.get("options") if isinstance(ventry, dict) else None) or cfg.get("apalache_options") or [])
            label = f"{vmod}({vinit})" if vinit else vmod
            ap_ver_opt = _extract_apalache_version_opt(vopts)
            q_tools = _get_quint_verify_tools(ap_ver_opt)
            canonical_opts = [
                "verify",
                "--main",
                vmod,
                "--invariant",
                vinv,

                *(["--init", vinit] if vinit else []),
                *vopts,
            ]
            payload = {
                "schema_version": CHECK_CACHE_SCHEMA_VERSION,
                "kind": "quint_veil",
                "timeout": apalache_timeout,
                "raven_commit": raven_commit,
                "pkg": pkg,
                "spec": Path(cfg["spec"]).as_posix(),
                "extracted": Path(cfg["extracted"]).as_posix() if cfg.get("extracted") else "",
                "files": spec_files,
                "missing_imports": missing_imports,
                "module": vmod,
                "init": vinit,
                "invariant": vinv,
                "depth": depth,
                "options": canonical_opts,
                "tool_versions": {
                    "quint": q_tools["quint"],
                    "apalache": q_tools["apalache"],
                    "java": q_tools["java"],
                    "raven_quint_sha256": q_tools["raven_quint_sha256"],
                },
            }
            cache_key = canonical_cache_key(payload)
            check_t0 = time.monotonic()
            can_reuse = (not args.no_cache) and q_tools["ok"] and not missing_imports
            hit = check_store.lookup_quint(cache_key, payload) if can_reuse else None
            vcmd = [raven_quint_bin, "verify", str(spec_path), *canonical_opts[1:]]
            planned.append((vmod, vinit, vinv, vopts, label, ap_ver_opt, q_tools, payload, cache_key, check_t0, hit, vcmd))

        ap_pool = ThreadPoolExecutor(max_workers=APALACHE_WORKERS)
        ap_runs = [None if plan[-2] is not None else ap_pool.submit(_run_apalache, plan[-1]) for plan in planned]
        for plan, ap_run in zip(planned, ap_runs):
            vmod, vinit, vinv, vopts, label, ap_ver_opt, q_tools, payload, cache_key, check_t0, hit, vcmd = plan
            if hit is not None:
                chk_rec = {
                    "pkg": pkg,
                    "spec": Path(cfg["spec"]).as_posix(),
                    "module": vmod,
                    "init": vinit,
                    "invariant": vinv,
                    "depth": depth,
                    "engine": "veil",
                    "scope": "all reachable states",
                    "native_status": "holds",
                    "cold": False,
                    "bounded_fallback": False,
                    "ok": True,
                    "reused": True,
                    "status": "reused",
                    "ran_at": hit["ran_at"],
                    "elapsed_seconds": round(time.monotonic() - check_t0, 2),
                    "original_elapsed_seconds": hit["elapsed_seconds"],
                    "cache_key": cache_key,
                }
                pkg_ap_checks.append(chk_rec)
                quint_model_checks.append(chk_rec)
                continue

            ran_at, chk_dt, raw_ap = ap_run.result()
            rc_ap, out_ap, err_ap, ek_ap, em_ap = raw_ap
            verdict, detail_ap = native_verdict(vinv, raw_ap)
            ok_ap = verdict == "holds"
            rep_ap_ver = "veil"
            if not ok_ap:
                no_verdict_ap = verdict != "violated" and is_native_no_verdict(raw_ap)
                if no_verdict_ap:
                    nkey = native_verify_key(vcmd, apalache_timeout)
                    ok_bounded, bounded_reason, bounded_info = validate_bounded_fallback(
                        nkey, pkg, vmod, vinv, vinit, depth, vopts
                    )
                    if ok_bounded and bounded_info is not None:
                        chk_rec = {
                            "pkg": pkg,
                            "spec": Path(cfg["spec"]).as_posix(),
                            "module": vmod,
                            "init": vinit,
                            "invariant": vinv,
                            "depth": depth,
                            "engine": "apalache",
                            "scope": f"up to {depth} steps",
                            "native_engine": "veil",
                            "native_status": "no verdict",
                            "veil_verdict": "Veil: no verdict",
                            "cold": False,
                            "bounded_fallback": True,
                            "ok": True,
                            "reused": True,
                            "status": "recorded_bounded",
                            "ran_at": bounded_info["date"],
                            "date": bounded_info["date"],
                            "elapsed_seconds": chk_dt,
                            "original_elapsed_seconds": chk_dt,
                            "cache_key": cache_key,
                            "native_key": bounded_info["native_key"],
                            "native_log": bounded_info["native_log"],
                            "native_log_hash": bounded_info["native_log_hash"],
                            "bounded_log": bounded_info["log"],
                            "bounded_log_hash": bounded_info["log_hash"],
                        }
                        pkg_ap_checks.append(chk_rec)
                        quint_model_checks.append(chk_rec)
                        accepted_bounded_checks.append({
                            "pkg": pkg,
                            "spec": Path(cfg["spec"]).as_posix(),
                            "module": vmod,
                            "init": vinit,
                            "invariant": vinv,
                            "depth": depth,
                            "engine": "apalache",
                            "scope": f"up to {depth} steps",
                            "veil": "Veil: no verdict",
                            "date": bounded_info["date"],
                            "cold": False,
                            "native_key": bounded_info["native_key"],
                            "native_log": bounded_info["native_log"],
                            "bounded_log": bounded_info["log"],
                        })
                        continue
                    chk_rec = {
                        "pkg": pkg,
                        "spec": Path(cfg["spec"]).as_posix(),
                        "module": vmod,
                        "init": vinit,
                        "invariant": vinv,
                        "depth": depth,
                        "engine": "veil",
                        "scope": "none",
                        "native_status": "no verdict",
                        "cold": bool(args.no_cache),
                        "bounded_fallback": False,
                        "ok": False,
                        "reused": False,
                        "status": "no verdict",
                        "bounded_error": bounded_reason,
                        "ran_at": ran_at,
                        "elapsed_seconds": chk_dt,
                        "original_elapsed_seconds": chk_dt,
                        "cache_key": cache_key,
                    }
                    pkg_ap_checks.append(chk_rec)
                    quint_model_checks.append(chk_rec)
                    cmd_hint = format_bounded_fallback_cmd(pkg, vmod, vinv, vinit)
                    failures.append(
                        f"Quint Veil no verdict in {cfg['spec']} ({label}.{vinv}, depth {depth}): "
                        f"{detail_ap}; bounded fallback rejected: {bounded_reason}. Run: {cmd_hint}"
                    )
                    ap_all_ok = False
                    continue

                chk_rec = {
                    "pkg": pkg,
                    "spec": Path(cfg["spec"]).as_posix(),
                    "module": vmod,
                    "init": vinit,
                    "invariant": vinv,
                    "depth": depth,
                    "engine": "veil",
                    "scope": "all reachable states" if verdict == "violated" else "none",
                    "native_status": verdict,
                    "cold": bool(args.no_cache),
                    "bounded_fallback": False,
                    "ok": False,
                    "reused": False,
                    "status": "failed",
                    "ran_at": ran_at,
                    "elapsed_seconds": chk_dt,
                    "original_elapsed_seconds": chk_dt,
                    "cache_key": cache_key,
                }
                pkg_ap_checks.append(chk_rec)
                quint_model_checks.append(chk_rec)
                if verdict != "violated":
                    failures.append(
                        f"Quint Veil verify failed in {cfg['spec']} ({label}.{vinv}, depth {depth}): {detail_ap}"
                    )
                else:
                    failures.append(
                        f"Quint invariant violated in {cfg['spec']} ({label}.{vinv}, depth {depth}): {detail_ap}"
                    )
                ap_all_ok = False
                continue

            store_payload, store_key = payload, cache_key
            if q_tools["ok"] and not missing_imports:
                check_store.put_quint(
                    store_key,
                    store_payload,
                    ran_at=ran_at,
                    elapsed_seconds=chk_dt,
                    apalache_reported_version=rep_ap_ver,
                )
            chk_rec = {
                "pkg": pkg,
                "spec": Path(cfg["spec"]).as_posix(),
                "module": vmod,
                "init": vinit,
                "invariant": vinv,
                "depth": depth,
                "engine": "veil",
                "scope": "all reachable states",
                "native_status": "holds",
                "cold": bool(args.no_cache),
                "bounded_fallback": False,
                "ok": True,
                "reused": False,
                "status": "ran",
                "ran_at": ran_at,
                "elapsed_seconds": chk_dt,
                "original_elapsed_seconds": chk_dt,
                "cache_key": store_key,
            }
            pkg_ap_checks.append(chk_rec)
            quint_model_checks.append(chk_rec)

        ap_pool.shutdown(wait=True, cancel_futures=True)
        ap_elapsed = time.monotonic() - ap_t0
        t_step5b_total += ap_elapsed
        qstat["apalache_seconds"] = round(ap_elapsed, 2)
        qstat["apalache_ok"] = ap_all_ok
        qstat["apalache_checks"] = pkg_ap_checks
        qstat["apalache_reused"] = bool(pkg_ap_checks) and all(c["reused"] for c in pkg_ap_checks)
        bounded_in_pkg = [c for c in pkg_ap_checks if c.get("bounded_fallback")]
        veil_ok_in_pkg = [c for c in pkg_ap_checks if c.get("engine") == "veil" and c.get("ok")]
        if not pkg_ap_checks:
            qstat["engine"] = QUINT_BACKEND
            qstat["scope"] = "none"
        elif bounded_in_pkg and veil_ok_in_pkg:
            qstat["engine"] = "mixed (veil, apalache)"
            qstat["scope"] = f"mixed (all reachable states; up to {depth} steps)"
        elif bounded_in_pkg:
            qstat["engine"] = "apalache"
            qstat["scope"] = f"up to {depth} steps"
        elif ap_all_ok:
            qstat["engine"] = "veil"
            qstat["scope"] = "all reachable states"
        else:
            qstat["engine"] = "veil"
            qstat["scope"] = "incomplete"
        qstat["bounded_fallback_count"] = len(bounded_in_pkg)
        quint_spec_ok[pkg] = ap_all_ok

        # Collect 5c (witnesses) and 5d (fault probes) for bounded concurrent execution
        for w in cfg.get("witnesses", []):
            quint_wp_jobs.append({
                "kind": "witness",
                "pkg": pkg,
                "cfg": cfg,
                "spec_path": spec_path,
                "module": module,
                "witness": w,
            })
        for key in pkg_quint_procs:
            quint_wp_jobs.append({
                "kind": "probe",
                "pkg": pkg,
                "cfg": cfg,
                "key": key,
                "proc_info": enumerated[key],
            })

    phase_timings["step5a_quint_typecheck_seconds"] = round(t_step5a_total, 2)
    phase_timings["step5b_quint_veil_seconds"] = round(t_step5b_total, 2)

    # Execute 5c (witnesses) and 5d (fault probes) in a bounded pool; aggregate in fixed order.
    t_wp0 = time.monotonic()
    probe_cache_path = work_dir / "probe_cache.json"
    probe_cache: dict[str, dict] = {}
    can_cache_probes = (
        not args.no_cache
        and quint_bin == "quint"
        and not os.environ.get("RAVEN_TOOL_QUINT", "").strip()
        and not os.environ.get("RAVEN_TOOL_RAVEN_QUINT", "").strip()
        and not os.environ.get("RAVEN_TOOL_RAVEN_IR", "").strip()
    )
    probe_tool_fp = tool_version_fingerprint() if can_cache_probes else ""
    probe_pkg_hashes: dict[str, str] = {}
    if can_cache_probes:
        if probe_cache_path.is_file():
            try:
                raw_pc = json.loads(probe_cache_path.read_text(encoding="utf-8"))
                if isinstance(raw_pc, dict) and raw_pc.get("schema_version") == 1 and isinstance(raw_pc.get("entries"), dict):
                    probe_cache = dict(raw_pc["entries"])
            except (OSError, json.JSONDecodeError):
                probe_cache = {}
        for pkg, cfg in sorted(packages_cfg.items()):
            if cfg["kind"] == "quint" and pkg in pkg_procs:
                sf, _ = collect_quint_files(project_root, cfg["spec"], cfg.get("extracted"))
                probe_pkg_hashes[pkg] = canonical_cache_key({
                    "kind": "quint_probe_pkg",
                    "v": 2,
                    "raven_commit": raven_commit,
                    "tool_fp": probe_tool_fp,
                    "core_sha256": sha256_dir(project_root / "core" / pkg),
                    "spec": cfg.get("spec", ""),
                    "extracted": cfg.get("extracted", ""),
                    "module": cfg.get("module", ""),
                    "invariant": cfg.get("invariant") or "safe",
                    "replay": cfg.get("replay", {}),
                    "files": sf,
                })

    probe_cache_lock = threading.Lock()
    probe_cache_dirty = False
    wp_results: list[tuple[bool, str] | None] = [None] * len(quint_wp_jobs)
    if quint_wp_jobs:
        def _exec_wp_job(job: dict) -> tuple[bool, str]:
            nonlocal probe_cache_dirty
            if job["kind"] == "witness":
                with raven_verify_slot():
                    return run_witness(
                        job["spec_path"],
                        job["cfg"]["spec"],
                        job["module"],
                        job["witness"],
                        quint_bin=quint_bin,
                        quint_timeout=quint_timeout,
                    )
            pkey = None
            if can_cache_probes and job["pkg"] in probe_pkg_hashes:
                pinfo = job["proc_info"]
                try:
                    pfile_rel = Path(pinfo["file"]).resolve().relative_to(project_root.resolve()).as_posix()
                except ValueError:
                    pfile_rel = Path(pinfo["file"]).name
                pkey = canonical_cache_key({
                    "kind": "quint_probe",
                    "v": 2,
                    "pkg_hash": probe_pkg_hashes[job["pkg"]],
                    "file": pfile_rel,
                    "name": pinfo["name"],
                    "body_insert_offset": pinfo["body_insert_offset"],
                })
                with probe_cache_lock:
                    hit = probe_cache.get(pkey)
                if isinstance(hit, dict) and hit.get("ok") is True:
                    return True, str(hit.get("detail", "cached"))
            with raven_verify_slot():
                ok_p, msg_p = run_fault_probe(
                    project_root,
                    job["pkg"],
                    job["cfg"],
                    job["proc_info"],
                    work_dir,
                    quint_bin=quint_bin,
                    quint_timeout=quint_timeout,
                )
            if ok_p and pkey is not None:
                with probe_cache_lock:
                    probe_cache[pkey] = {"ok": True, "detail": msg_p}
                    probe_cache_dirty = True
            return ok_p, msg_p

        pool_size = max(1, min(HEAVY_WORKERS, quint_workers, len(quint_wp_jobs)))
        with ThreadPoolExecutor(max_workers=pool_size) as pool:
            fut_map = {pool.submit(_exec_wp_job, job): idx for idx, job in enumerate(quint_wp_jobs)}
            for fut in as_completed(fut_map):
                wp_results[fut_map[fut]] = fut.result()

    if can_cache_probes and probe_cache_dirty:
        atomic_write_json(probe_cache_path, {"schema_version": 1, "entries": probe_cache})

    for idx, job in enumerate(quint_wp_jobs):
        ok_j, msg_j = wp_results[idx] or (False, "missing job result")
        qstat = quint_pkg_stats[job["pkg"]]
        if job["kind"] == "witness":
            if ok_j:
                qstat["witnesses_reached"] += 1
            else:
                failures.append(msg_j)
        else:
            key = job["key"]
            obligations_total += 1
            qstat["obligations_total"] += 1
            if ok_j:
                obligations_covered += 1
                qstat["obligations_covered"] += 1
            else:
                obligations_uncovered.append(key)
                failures.append(f"Quint fault probe failed ({key}): {msg_j}")
    quint_wp_elapsed = round(time.monotonic() - t_wp0, 2)
    phase_timings["step5cd_quint_witnesses_and_probes_seconds"] = quint_wp_elapsed

    # ------------------------------------------------------------------
    # Step 6: Replay and instrumented branch coverage
    # ------------------------------------------------------------------
    t_step6 = time.monotonic()
    actions_total = 0
    actions_reached = 0
    branches_total = 0
    branches_reached = 0

    for pkg, cfg in sorted(packages_cfg.items()):
        if cfg["kind"] != "quint" or pkg not in pkg_procs or "replay" not in cfg:
            continue
        qstat = quint_pkg_stats[pkg]
        replay_cfg = cfg["replay"]
        manifest_path = project_root / replay_cfg["manifest"]
        replay_dir = project_root / replay_cfg["dir"]
        spec_path = project_root / cfg["spec"]
        module = cfg["module"]

        # 6a. check-codegen (skipped when raven verify already checked this manifest)
        manifest_rel = Path(replay_cfg["manifest"]).as_posix()
        rv_cg = rv["codegens"].get(manifest_rel) if (rv and rv["ok"]) else None
        if not (rv_cg is not None and rv_cg["ok"]):
            r_cg = run_cmd(
                [raven_quint_bin, "check-codegen", str(manifest_path)],
                cwd=project_root,
            )
            if r_cg.returncode != 0:
                failures.append(f"stale replay codegen ({replay_cfg['manifest']}): {(r_cg.stderr or r_cg.stdout).strip()}")

        # 6b. Simulate traces with fixed seed
        trace_dir = work_dir / f"traces_{pkg}"
        if trace_dir.exists():
            shutil.rmtree(trace_dir)
        trace_dir.mkdir(parents=True, exist_ok=True)
        n_traces = int(replay_cfg.get("traces", 40))
        n_steps = int(replay_cfg.get("steps", 35))
        seed = int(replay_cfg.get("seed", 42))
        replay_inv = str(cfg.get("invariant") or "safe")
        rc_sim, out_sim, err_sim, ek_sim, em_sim = run_cmd_safe(
            [
                quint_bin,
                "run",
                str(spec_path),
                "--main",
                module,
                "--backend",
                "rust",
                "--invariant",
                replay_inv,
                "--max-samples",
                str(n_traces),
                "--n-traces",
                str(n_traces),
                "--max-steps",
                str(n_steps),
                "--seed",
                str(seed),
                "--out-itf",
                str(trace_dir / "{seq}.itf.json"),
                "--verbosity",
                "1",
            ],
            timeout=quint_timeout,
        )
        trace_files = sorted(trace_dir.glob("*.itf.json"))
        if ek_sim or rc_sim != 0 or len(trace_files) != n_traces:
            detail = em_sim or (err_sim or out_sim).strip()[:300]
            failures.append(f"Quint simulation failed for {cfg['spec']} (got {len(trace_files)}/{n_traces} traces): {detail}")
            continue

        # 6c. Check model actions reached in traces
        seen_tags: set[str] = set()
        for tf in trace_files:
            seen_tags |= extract_itf_action_tags(tf)
        action_tags = cfg.get("action_tags", {})
        mapped_actions: list[str] = []
        for key in sorted(quint_mapped):
            if enumerated[key]["pkg"] == pkg:
                for act in quint_mapped[key]["quint"]:
                    if act not in mapped_actions:
                        mapped_actions.append(act)
        for act in mapped_actions:
            actions_total += 1
            qstat["actions_total"] += 1
            tag = action_tags.get(act, act)
            if tag in seen_tags:
                actions_reached += 1
                qstat["actions_reached"] += 1
            else:
                failures.append(f"unreached model action: {act} (tag {tag}) in {cfg['spec']}")

        # 6d. Instrument copy under .raven/coverage/src (tree sources untouched)
        inst_root = work_dir / "src"
        if inst_root.exists():
            shutil.rmtree(inst_root)
        cov_pkg_dir = inst_root / "__cov"
        cov_pkg_dir.mkdir(parents=True, exist_ok=True)
        (cov_pkg_dir / "cov.odin").write_text(COV_RUNTIME_ODIN, encoding="utf-8")

        manifest_out = work_dir / f"inst_manifest_{pkg}.json"
        r_inst = run_cmd([
            str(scan_bin),
            "instrument",
            str(project_root / "core" / pkg),
            str(inst_root / "core" / pkg),
            str(manifest_out),
        ])
        if r_inst.returncode != 0:
            failures.append(f"instrumentation failed for core/{pkg}: {(r_inst.stderr or r_inst.stdout).strip()}")
            continue

        # 6e. Build and run replay runner against instrumented copy
        replay_bin = work_dir / f"replay_{pkg}"
        build_cmd = [
            "odin",
            "build",
            str(replay_dir),
            *odin_flags.base_flags(inst_root),
            f"-out:{replay_bin}",
        ]
        r_bld = run_cmd(build_cmd, cwd=REPO_ROOT)
        if r_bld.returncode != 0:
            failures.append(f"instrumented replay build failed ({replay_cfg['dir']}): {(r_bld.stderr or r_bld.stdout).strip()}")
            continue

        hits_out = work_dir / f"hits_{pkg}.json"
        if hits_out.exists():
            hits_out.unlink()
        r_rep = run_cmd(
            [str(replay_bin), *[str(tf) for tf in trace_files]],
            env={"KONBU_COV_OUT": str(hits_out)},
        )
        if r_rep.returncode != 0:
            failures.append(f"replay failed for {pkg}: {(r_rep.stderr or r_rep.stdout).strip()[:400]}")
            continue

        inst_manifest = json.loads(manifest_out.read_text(encoding="utf-8"))
        hits = json.loads(hits_out.read_text(encoding="utf-8")) if hits_out.is_file() else []
        mapped_proc_names = {enumerated[k]["name"] for k in quint_mapped if enumerated[k]["pkg"] == pkg}
        for pt in inst_manifest.get("points", []):
            if pt["proc"] not in mapped_proc_names:
                continue
            if pt["kind"] not in ("if_true", "if_false", "for_true", "for_false", "case"):
                continue
            branches_total += 1
            qstat["branches_total"] += 1
            cid = pt["id"]
            count = hits[cid] if cid < len(hits) else 0
            if count > 0:
                branches_reached += 1
                qstat["branches_reached"] += 1
            else:
                qstat["missed_branches"].append(pt)
    phase_timings["step6_quint_replay_seconds"] = round(time.monotonic() - t_step6, 2)

    # ------------------------------------------------------------------
    # Step 7: Mutants (versioned cache unless --no-cache; LE2 & LE4)
    # ------------------------------------------------------------------
    t_step7 = time.monotonic()
    tool_fp = tool_version_fingerprint()
    cache_path = Path(args.cache_file).resolve() if args.cache_file else (work_dir / "mutant_cache.json")
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    cache: dict[str, dict] = {}
    if not args.no_cache and cache_path.is_file():
        try:
            raw_cache = json.loads(cache_path.read_text(encoding="utf-8"))
            if (
                isinstance(raw_cache, dict)
                and raw_cache.get("schema_version") == MUTANT_CACHE_SCHEMA_VERSION
                and isinstance(raw_cache.get("entries"), dict)
            ):
                for ck, cv in raw_cache["entries"].items():
                    if (
                        isinstance(cv, dict)
                        and cv.get("status") in ("killed", "survived", "invalid", "not_decided")
                        and isinstance(cv.get("functional_killed"), bool)
                    ):
                        cache[ck] = cv
        except (OSError, json.JSONDecodeError):
            cache = {}

    equiv_entries = cov_map.get("equivalent_mutants", [])
    equiv_lookup: dict[tuple[str, str], str] = {}
    for eq in equiv_entries:
        if eq.get("proc") and eq.get("desc") and eq.get("reason"):
            equiv_lookup[(eq["proc"], eq["desc"])] = eq["reason"]

    pkg_sites: dict[str, list[dict]] = {}
    pkg_hashes: dict[str, str] = {}
    for pkg, cfg in sorted(packages_cfg.items()):
        if pkg not in pkg_procs:
            continue
        r_m = run_cmd([str(scan_bin), "mutants", str(project_root / "core" / pkg)])
        if r_m.returncode == 0 and r_m.stdout.strip():
            pkg_sites[pkg] = json.loads(r_m.stdout).get("sites", [])
        else:
            pkg_sites[pkg] = []
        if cfg["kind"] == "lean":
            aux_files, _ = collect_lean_files(project_root, cfg["proof"])
            pkg_hashes[pkg] = canonical_cache_key({
                "kind": "lean_mutant_pkg",
                "raven_commit": raven_commit,
                "tool_fp": tool_fp,
                "core_sha256": sha256_dir(project_root / "core" / pkg),
                "extracted": cfg.get("extracted", ""),
                "proof": cfg.get("proof", ""),
                "files": aux_files,
            })
        else:
            aux_files, _ = collect_quint_files(project_root, cfg["spec"], cfg.get("extracted"))
            pkg_hashes[pkg] = canonical_cache_key({
                "kind": "quint_mutant_pkg",
                "raven_commit": raven_commit,
                "tool_fp": tool_fp,
                "core_sha256": sha256_dir(project_root / "core" / pkg),
                "spec": cfg.get("spec", ""),
                "extracted": cfg.get("extracted", ""),
                "module": cfg.get("module", ""),
                "depth": cfg.get("depth", ""),
                "invariant": cfg.get("invariant") or "safe",
                "verify_modules": cfg.get("verify_modules") or [],
                "apalache_options": cfg.get("apalache_options") or [],
                "files": aux_files,
            })

    mapped_keys = sorted(set(lean_mapped.keys()) | set(quint_mapped.keys()))
    mutant_results: dict[str, list[dict]] = {k: [] for k in mapped_keys}
    pending_jobs: list[tuple[str, str, dict, dict, str, str]] = []
    # For each procedure, sort candidate sites deterministically by hash and pick up to 3 counted.
    # To avoid running extra candidates needlessly, evaluate up to 3 per proc first; if any is invalid, top up.
    proc_candidates: dict[str, list[tuple[str, dict]]] = {}
    for key in mapped_keys:
        pkg = enumerated[key]["pkg"]
        proc = enumerated[key]["name"]
        sites = [s for s in pkg_sites.get(pkg, []) if s["proc"] == proc]
        ordered = sorted(
            ((sha256_text(f"{key}:{s['op']}:{s['start']}:{s['replacement']}"), s) for s in sites),
            key=lambda pair: pair[0],
        )
        proc_candidates[key] = ordered

    # Evaluate mutants in rounds (up to 3 counted per proc) using bounded parallelism.
    proc_cursor = {k: 0 for k in mapped_keys}
    with ThreadPoolExecutor(max_workers=HEAVY_WORKERS) as pool:
        while True:
            batch = []
            for key in mapped_keys:
                counted = [m for m in mutant_results[key] if m["status"] != "invalid"]
                need = 3 - len(counted)
                cands = proc_candidates[key]
                while need > 0 and proc_cursor[key] < len(cands):
                    h_site, site = cands[proc_cursor[key]]
                    proc_cursor[key] += 1
                    pkg = enumerated[key]["pkg"]
                    cfg = packages_cfg[pkg]
                    cone_key = ",".join(sorted(lean_functional_cones.get(key, set()))) if cfg["kind"] == "lean" else ""
                    cache_key = sha256_text(f"v{MUTANT_CACHE_SCHEMA_VERSION}:{pkg_hashes[pkg]}:{h_site}:{cone_key}")
                    if not args.no_cache and cache_key in cache:
                        rec = dict(cache[cache_key])
                        rec["cached"] = True
                        mutant_results[key].append(rec)
                        if rec["status"] != "invalid":
                            need -= 1
                    else:
                        batch.append((key, pkg, cfg, site, h_site[:12], cache_key))
                        need -= 1
            if not batch:
                break
            fut_map = {
                pool.submit(
                    evaluate_mutant,
                    project_root,
                    pkg,
                    cfg,
                    site,
                    work_dir,
                    f"{pkg}_{h_short}",
                    quint_bin=quint_bin,
                    quint_timeout=quint_timeout,
                    apalache_timeout=apalache_timeout,
                    decl_ranges_by_file=lean_decl_ranges if cfg["kind"] == "lean" else None,
                    functional_cone=lean_functional_cones.get(key, set()) if cfg["kind"] == "lean" else None,
                    base_olean_dir=olean_dir if cfg["kind"] == "lean" else None,
                ): (
                    key, site, cache_key
                )
                for key, pkg, cfg, site, h_short, cache_key in batch
            }
            for fut in as_completed(fut_map):
                key, site, cache_key = fut_map[fut]
                status, detail, func_killed = fut.result()
                rec = {
                    "op": site["op"],
                    "line": site["line"],
                    "desc": site["desc"],
                    "status": status,
                    "detail": detail,
                    "functional_killed": bool(func_killed),
                    "cached": False,
                }
                if status == "error":
                    failures.append(f"mutant evaluation tool error ({key}): {detail}")
                else:
                    cache[cache_key] = rec
                    atomic_write_json(
                        cache_path,
                        {
                            "schema_version": MUTANT_CACHE_SCHEMA_VERSION,
                            "entries": cache,
                        },
                    )  # a stopped run continues from here
                mutant_results[key].append(rec)

    atomic_write_json(
        cache_path,
        {
            "schema_version": MUTANT_CACHE_SCHEMA_VERSION,
            "entries": cache,
        },
    )
    procs_with_kill = 0
    mutants_counted = 0
    mutants_killed = 0
    mutants_equiv = 0
    mutants_not_decided = 0
    per_pkg_mutants: dict[str, dict] = {}
    for key in mapped_keys:
        pkg = enumerated[key]["pkg"]
        is_lean = packages_cfg[pkg]["kind"] == "lean"
        pm = per_pkg_mutants.setdefault(
            pkg,
            {"counted": 0, "killed": 0, "functional_killed": 0, "survived": 0, "not_decided": 0, "equivalent": 0},
        )
        counted_list = [m for m in mutant_results[key] if m["status"] != "invalid"]
        proc_killed = 0
        proc_func_killed = 0
        for m in counted_list:
            mutants_counted += 1
            pm["counted"] += 1
            if m["status"] == "killed":
                mutants_killed += 1
                proc_killed += 1
                pm["killed"] += 1
                if m.get("functional_killed", not is_lean):
                    proc_func_killed += 1
                    pm["functional_killed"] += 1
            elif (key, m["desc"]) in equiv_lookup:
                mutants_equiv += 1
                pm["equivalent"] += 1
                m["status"] = "equivalent"
                m["equivalent_reason"] = equiv_lookup[(key, m["desc"])]
            elif m["status"] == "not_decided":
                mutants_not_decided += 1
                pm["not_decided"] += 1
            else:
                pm["survived"] += 1
        if proc_killed >= 1 and (not is_lean or proc_func_killed >= 1):
            procs_with_kill += 1
        elif proc_killed >= 1 and is_lean and proc_func_killed == 0:
            failures.append(
                f"procedure has no mutant killing its mapped functional theorem: {key} (counted={len(counted_list)}, safety/other kills={proc_killed})"
            )
        else:
            failures.append(f"procedure has no killed mutant: {key} (counted={len(counted_list)})")
    phase_timings["step7_mutants_seconds"] = round(time.monotonic() - t_step7, 2)

    # ------------------------------------------------------------------
    # Stats: share of core lines and 10 largest non-core procedures
    # ------------------------------------------------------------------
    t_stats = time.monotonic()
    r_stats = run_cmd([str(scan_bin), "stats", str(project_root)])
    if r_stats.returncode != 0 or not r_stats.stdout.strip():
        failures.append(f"odin_scan stats failed: {(r_stats.stderr or r_stats.stdout).strip()}")
        stats = {
            "core_lines": 0,
            "product_lines": 0,
            "core_share_pct": 0.0,
            "core_files": [],
            "largest_non_core": [],
        }
    else:
        stats = json.loads(r_stats.stdout)
        stats_core_files = sorted(stats.get("core_files", []))
        inv_core_files = sorted(inventoried_core_files)
        if stats_core_files != inv_core_files:
            failures.append(
                f"core file inventory mismatch: stats={stats_core_files} vs enumerated={inv_core_files}"
            )
    phase_timings["stats_seconds"] = round(time.monotonic() - t_stats, 2)

    # ------------------------------------------------------------------
    # Compute summary percentages and compare against thresholds.json
    # ------------------------------------------------------------------
    def pct(num: int, den: int) -> float:
        return 100.0 if den == 0 else (100.0 * num / den)

    total_core = len(enum_keys)
    entries_pct = pct(len(enum_keys & map_keys), total_core)
    mapped_pct = pct(len(mapped_keys), total_core)
    passed_pct = pct(mapped_item_passed, mapped_item_total)
    proc_kill_pct = pct(procs_with_kill, len(mapped_keys))
    effective_mutants = mutants_counted - mutants_equiv
    mutants_kill_pct = pct(mutants_killed, effective_mutants)
    equiv_pct = 0.0 if mutants_counted == 0 else (100.0 * mutants_equiv / mutants_counted)
    obligations_pct = pct(obligations_covered, obligations_total)
    actions_pct = pct(actions_reached, actions_total)
    branches_pct = pct(branches_reached, branches_total)

    metrics = {
        "core_entries_pct": round(entries_pct, 2),
        "core_mapped_pct": round(mapped_pct, 2),
        "mapped_passed_pct": round(passed_pct, 2),
        "procs_with_killed_mutant_pct": round(proc_kill_pct, 2),
        "mutants_killed_pct": round(mutants_kill_pct, 2),
        "equivalent_mutants_pct": round(equiv_pct, 2),
        "obligations_covered_pct": round(obligations_pct, 2),
        "model_actions_reached_pct": round(actions_pct, 2),
        "quint_branches_reached_pct": round(branches_pct, 2),
    }

    checks_thresh = [
        ("core_entries_pct", ">=", thresholds["core_entries_pct"]),
        ("core_mapped_pct", ">=", thresholds["core_mapped_pct"]),
        ("mapped_passed_pct", ">=", thresholds["mapped_passed_pct"]),
        ("procs_with_killed_mutant_pct", ">=", thresholds["procs_with_killed_mutant_pct"]),
        ("mutants_killed_pct", ">=", thresholds["mutants_killed_pct"]),
        ("equivalent_mutants_pct", "<=", thresholds["max_equivalent_mutants_pct"]),
        ("obligations_covered_pct", ">=", thresholds["obligations_covered_pct"]),
        ("model_actions_reached_pct", ">=", thresholds["model_actions_reached_pct"]),
        ("quint_branches_reached_pct", ">=", thresholds["quint_branches_reached_pct"]),
    ]
    for name, op, target in checks_thresh:
        val = metrics[name]
        ok_t = (val >= target) if op == ">=" else (val <= target)
        if not ok_t:
            failures.append(f"threshold failed: {name} = {val:.2f}% (required {op} {target:.2f}%)")

    elapsed = round(time.monotonic() - t0, 2)
    report = {
        "passed": len(failures) == 0,
        "elapsed_seconds": elapsed,
        "timings": {
            "total_seconds": elapsed,
            "phases": phase_timings,
            "quint_witnesses_and_probes_seconds": quint_wp_elapsed,
            "quint_workers": quint_workers,
        },
        "no_cache": bool(args.no_cache),
        "has_bounded_verdicts": bool(accepted_bounded_checks),
        "checks": {
            "lean_proofs": lean_proof_checks,
            "quint_models": quint_model_checks,
            "bounded_checks": accepted_bounded_checks,
            "store_warnings": check_store.load_warnings,
        },
        "lean_audit": lean_audit_report,
        "metrics": metrics,
        "thresholds": thresholds,
        "counts": {
            "core_procedures": total_core,
            "mapped_procedures": len(mapped_keys),
            "exempt_procedures": len(exempt_keys),
            "mapped_items_total": mapped_item_total,
            "mapped_items_passed": mapped_item_passed,
            "obligations_total": obligations_total,
            "obligations_covered": obligations_covered,
            "obligations_uncovered": obligations_uncovered,
            "actions_total": actions_total,
            "actions_reached": actions_reached,
            "branches_total": branches_total,
            "branches_reached": branches_reached,
            "mutants_counted": mutants_counted,
            "mutants_killed": mutants_killed,
            "mutants_not_decided": mutants_not_decided,
            "mutants_equivalent": mutants_equiv,
            "procs_with_killed_mutant": procs_with_kill,
        },
        "packages": {
            "lean": {
                pkg: {
                    **lean_pkg_stats.get(pkg, {}),
                    "fresh": freshness_ok.get(pkg, False),
                    "mutants": per_pkg_mutants.get(pkg, {}),
                    "proof_reused": bool(lean_proof_check_by_file.get(cfg.get("proof", ""), {}).get("reused", False)),
                    "proof_ran_at": lean_proof_check_by_file.get(cfg.get("proof", ""), {}).get("ran_at", ""),
                }
                for pkg, cfg in sorted(packages_cfg.items())
                if cfg["kind"] == "lean"
            },
            "quint": {
                pkg: {
                    **quint_pkg_stats.get(pkg, {}),
                    "fresh": freshness_ok.get(pkg, False),
                    "mutants": per_pkg_mutants.get(pkg, {}),
                }
                for pkg, cfg in sorted(packages_cfg.items())
                if cfg["kind"] == "quint"
            },
        },
        "preconditions": preconditions_report,
        "mutants": mutant_results,
        "code_stats": stats,
        "failures": failures,
    }
    # Keep per-check evidence even when the next invocation replaces report.json.
    history = work_dir / "formal-runs.jsonl"
    with history.open("a", encoding="utf-8") as log:
        for check in lean_proof_checks + quint_model_checks:
            check["log"] = str(history.resolve())
            check["raven_commit"] = raven_commit
            log.write(json.dumps(check, sort_keys=True) + "\n")
    atomic_write_json(out_path, report)

    # ------------------------------------------------------------------
    # Print summary table
    # ------------------------------------------------------------------
    cache_label = "off" if args.no_cache else "on"
    if args.no_cache and accepted_bounded_checks:
        cache_label = "off (bounded fallback checks are recorded evidence, not cold results)"
    print(f"konbu coverage ({elapsed:.2f}s, cache={cache_label})")
    print("=" * 72)
    print(f"{'Measure':<44} {'Value':>8} {'Threshold':>12} {'Status':>6}")
    print("-" * 72)
    for name, op, target in checks_thresh:
        val = metrics[name]
        ok_t = (val >= target) if op == ">=" else (val <= target)
        print(f"{name:<44} {val:>7.2f}% {op + ' ' + f'{target:.1f}%':>12} {'OK' if ok_t else 'FAIL':>6}")
    print("-" * 72)
    for pkg, info in sorted(report["packages"]["lean"].items()):
        m = info.get("mutants", {})
        mode = "reused" if info.get("proof_reused") else "ran"
        ran_at = info.get("proof_ran_at") or "-"
        print(
            f"Lean  core/{pkg:<14} procs={info.get('procedures', 0)} "
            f"thms={info.get('theorems_passed', 0)}/{info.get('theorems_total', 0)} "
            f"no_fault={info.get('obligations_covered', 0)}/{info.get('obligations_total', 0)} "
            f"mutants={m.get('killed', 0)}/{m.get('counted', 0)} "
            f"[{mode} @ {ran_at}]"
        )
    for pkg, info in sorted(report["packages"]["quint"].items()):
        m = info.get("mutants", {})
        ap_checks = info.get("apalache_checks", [])
        n_total = len(ap_checks)
        n_bounded = sum(1 for c in ap_checks if c.get("bounded_fallback"))
        n_veil_ok = sum(1 for c in ap_checks if c.get("engine") == "veil" and c.get("ok"))
        n_reused = sum(1 for c in ap_checks if c.get("reused") and not c.get("bounded_fallback"))
        engine_tag = (
            f"[veil={n_veil_ok}/{n_total}, bounded={n_bounded}/{n_total}]"
            if n_bounded > 0
            else f"[veil reused={n_reused}/{n_total}]"
        )
        nd_part = f" not_decided={m.get('not_decided', 0)}" if m.get("not_decided", 0) else ""
        print(
            f"Quint core/{pkg:<14} procs={info.get('procedures', 0)} "
            f"engine={info.get('engine', QUINT_BACKEND)} "
            f"scope={info.get('scope', 'all reachable states')} "
            f"actions={info.get('actions_reached', 0)}/{info.get('actions_total', 0)} "
            f"branches={info.get('branches_reached', 0)}/{info.get('branches_total', 0)} "
            f"probe={info.get('obligations_covered', 0)}/{info.get('obligations_total', 0)} "
            f"mutants={m.get('killed', 0)}/{m.get('counted', 0)}{nd_part} "
            f"{engine_tag}"
        )
        for c in ap_checks:
            lbl = f"{c['module']}({c['init']})" if c.get("init") else c["module"]
            extra = ", Veil: no verdict" if c.get("bounded_fallback") else ""
            cold_note = ", recorded (not cold)" if (c.get("bounded_fallback") and args.no_cache) else ""
            print(
                f"  check {lbl} inv={c['invariant']} engine={c['engine']} scope={c['scope']} depth={c['depth']}: "
                f"{c['status']}{extra}{cold_note} (ran_at={c['ran_at']}, {c['elapsed_seconds']:.2f}s)"
            )
        for mb in info.get("missed_branches", []):
            print(f"  missed branch: {mb['proc']} {mb['file']}:{mb['line']} ({mb['kind']})")
    if accepted_bounded_checks:
        print("-" * 72)
        print("Accepted bounded checks (Veil: no verdict):")
        for b in accepted_bounded_checks:
            lbl = f"{b['module']}({b['init']})" if b.get("init") else b["module"]
            print(
                f"  core/{b['pkg']} {lbl} inv={b['invariant']} "
                f"engine={b['engine']} scope={b['scope']} "
                f"(Veil: no verdict, recorded {b['date']}, log={b['bounded_log']})"
            )
    print("-" * 72)
    print("Phase timings:")
    for pname, psec in phase_timings.items():
        print(f"  {pname:<44} {psec:>7.2f}s")
    if preconditions_report:
        print("-" * 72)
        print("Lean no_fault preconditions:")
        for key, hyps in sorted(preconditions_report.items()):
            desc = "; ".join(hyps) if hyps else "(none)"
            print(f"  {key}: {desc}")
    if obligations_uncovered:
        print(f"Uncovered faulting procedures: {', '.join(obligations_uncovered)}")
    print("-" * 72)
    print(
        f"Core lines: {stats.get('core_lines', 0)}/{stats.get('product_lines', 0)} "
        f"({stats.get('core_share_pct', 0.0):.1f}%)"
    )
    if stats.get("largest_non_core"):
        print("Largest procedures outside core/:")
        for lp in stats["largest_non_core"]:
            print(f"  {lp['lines']:4d} lines  {lp['package']}.{lp['name']} ({lp['file']}:{lp['line']})")
    print(f"Report written to {out_path}")
    if failures:
        print("\nFAILURES:", file=sys.stderr)
        for f in failures:
            print(f"  - {f}", file=sys.stderr)
        return 1
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=str(REPO_ROOT), help="Project root directory")
    parser.add_argument("--map", default=None, help="Path to coverage map JSON")
    parser.add_argument("--thresholds", default=None, help="Path to thresholds JSON")
    parser.add_argument("--out", default=None, help="Path to output report JSON")
    parser.add_argument("--work-dir", default=None, help="Working directory for scratch and cache")
    parser.add_argument("--cache-file", default=None, help="Optional path to mutant cache JSON")
    parser.add_argument("--check-cache-dir", default=None, help="Optional directory for Lean/Apalache check reuse store")
    parser.add_argument("--no-cache", action="store_true", help="Disable check reuse and mutant caches")
    parser.add_argument("--quint-workers", type=int, default=2, help="Bounded worker pool size for Quint witnesses and fault probes")
    parser.add_argument("--quint-timeout", type=int, default=180, help="Timeout in seconds for Quint simulation commands")
    parser.add_argument("--apalache-timeout", type=int, default=180, help="Timeout budget in seconds per search for Apalache checks")
    parser.add_argument("--quint-bin", default="quint", help="Quint executable for simulation commands")
    args = parser.parse_args(argv)
    if not 1 <= args.apalache_timeout <= 180 or not 1 <= args.quint_timeout <= 180:
        parser.error("Use a focused search with a written reason for limits above 180 seconds")
    return run_coverage(args)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
