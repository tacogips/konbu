#!/usr/bin/env python3
"""Verify konbu-model CLI download lifecycle (LL1: SIGTERM/SIGINT/SIGKILL, stale cleanup)
and LL8(b): --no-f16-matrices refusal. Offline only, using local file:// URLs and FIFOs."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import urllib.parse

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import odin_flags  # noqa: E402
from odin_paths import build_dir  # noqa: E402


def build_konbu_model() -> Path:
    flags = odin_flags.base_flags(ROOT)
    r = subprocess.run(
        [sys.executable, "-B", "scripts/odin-build.py", "build", "cmd/konbu-model", *flags],
        cwd=ROOT,
    )
    if r.returncode != 0:
        raise RuntimeError("building cmd/konbu-model failed")
    p = build_dir(ROOT / "cmd/konbu-model") / "konbu-model"
    if not p.is_file():
        raise RuntimeError(f"konbu-model binary missing at {p}")
    return p


def _wait_for_staging(model_dir: Path, timeout: float = 5.0) -> list[Path]:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if model_dir.is_dir():
            found = [p for p in model_dir.iterdir() if p.name.startswith(".staging-")]
            if found:
                return found
        time.sleep(0.02)
    return []


def _any_process_matching(needle: str) -> str:
    r = subprocess.run(["pgrep", "-af", needle], capture_output=True, text=True)
    if r.returncode != 0:
        return ""
    lines = [
        ln for ln in r.stdout.splitlines()
        if ln.strip() and "pgrep" not in ln and str(os.getpid()) not in ln.split()[:1]
    ]
    return "\n".join(lines)


def _test_signal_interrupt(bin_path: Path, sig: signal.Signals, label: str, expect_staging_removed: bool) -> None:
    with tempfile.TemporaryDirectory(prefix=f"konbu-ll1-{label}-") as td:
        tmp = Path(td)
        repo = tmp / "repo"
        out_dir = tmp / "models"
        repo.mkdir()
        out_dir.mkdir()

        # File 1: real small file; File 2: FIFO that blocks forever so curl stays active.
        f1 = repo / "config.json"
        f1_bytes = b'{"ok":true}'
        f1.write_bytes(f1_bytes)
        f1_sha = hashlib.sha256(f1_bytes).hexdigest()

        fifo = repo / "tokenizer.json"
        os.mkfifo(fifo)
        dummy_sha = "0" * 64

        manifest = {
            "models": [
                {
                    "name": "tiny-sig",
                    "adapter": "gpt2",
                    "repository": "test/sig",
                    "revision": "rev1",
                    "licence": "test",
                    "files": [
                        {"name": "config.json", "size": len(f1_bytes), "sha256": f1_sha},
                        {"name": "tokenizer.json", "size": 64, "sha256": dummy_sha},
                    ],
                }
            ]
        }
        mpath = tmp / "manifest.json"
        mpath.write_text(json.dumps(manifest), encoding="utf-8")

        base_url = "file://" + urllib.parse.quote(str(repo))
        proc = subprocess.Popen(
            [
                str(bin_path),
                "fetch",
                "tiny-sig",
                "--dir",
                str(out_dir),
                "--manifest",
                str(mpath),
                "--base-url",
                base_url,
            ],
            cwd=ROOT,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

        model_dir = out_dir / "tiny-sig"
        staged = _wait_for_staging(model_dir, timeout=5.0)
        assert staged, f"{label}: fetch never created staging directory"
        # Wait briefly until curl is actually blocked on the FIFO.
        deadline = time.monotonic() + 5.0
        while time.monotonic() < deadline:
            if _any_process_matching(str(fifo)):
                break
            time.sleep(0.02)
        assert _any_process_matching(str(fifo)), f"{label}: curl never started reading FIFO"

        os.kill(proc.pid, sig)
        try:
            proc.wait(timeout=5.0)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            raise AssertionError(f"{label}: konbu-model did not exit after {sig.name}")

        # Give the kernel/wrapper a brief moment to finish reaping curl.
        deadline = time.monotonic() + 2.0
        leftover = ""
        while time.monotonic() < deadline:
            leftover = _any_process_matching(str(fifo))
            if not leftover:
                break
            time.sleep(0.05)
        assert not leftover, f"{label}: transfer process left running after {sig.name}:\n{leftover}"

        rem_staging = [p.name for p in model_dir.iterdir() if p.name.startswith(".staging-")]
        if expect_staging_removed:
            assert not rem_staging, f"{label}: staging entries left behind after {sig.name}: {rem_staging}"
        else:
            # After SIGKILL (crash), staging dir/lock remain until the next fetch cleans them up!
            assert rem_staging, f"{label}: expected crashed staging dir to exist before recovery fetch"
            # Replace FIFO with a bad file so the next fetch fails fast AFTER running cleanup_stale_staging.
            fifo.unlink()
            fifo.write_bytes(b"short")
            r2 = subprocess.run(
                [
                    str(bin_path),
                    "fetch",
                    "tiny-sig",
                    "--dir",
                    str(out_dir),
                    "--manifest",
                    str(mpath),
                    "--base-url",
                    base_url,
                ],
                cwd=ROOT,
                capture_output=True,
                text=True,
                timeout=15,
            )
            assert r2.returncode != 0
            rem_after = [p.name for p in model_dir.iterdir() if p.name.startswith(".staging-")]
            assert not rem_after, f"{label}: next fetch failed to clean up crashed staging entries: {rem_after}"


def _test_no_f16_flag_rejected(bin_path: Path) -> None:
    r = subprocess.run(
        [str(bin_path), "fetch", "genmai-90M", "--no-f16-matrices"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=15,
    )
    assert r.returncode == 2, f"expected exit 2 for removed --no-f16-matrices flag, got {r.returncode}: {r.stderr}"


def _test_clean_cli_and_running_download(bin_path: Path) -> None:
    """Verify `konbu-model clean` / `--delete` CLI end-to-end, including leaving a live download alone."""
    with tempfile.TemporaryDirectory(prefix="konbu-s14-clean-") as td:
        tmp = Path(td)
        repo = tmp / "repo"
        models_dir = tmp / "models"
        settings_path = tmp / "settings.json"
        repo.mkdir()
        models_dir.mkdir()
        settings_path.write_text('{"model": "genmai-90M"}\n', encoding="utf-8")

        # 1. Retired model files + preserved LICENSE and user file.
        zenz_src = models_dir / "zenz-v3.5-xsmall" / "source"
        zenz_src.mkdir(parents=True)
        zenz_w = models_dir / "zenz-v3.5-xsmall" / "konbu.weights"
        zenz_sf = zenz_src / "model.safetensors"
        zenz_lic = zenz_src / "LICENSE"
        zenz_user = models_dir / "zenz-v3.5-xsmall" / "notes.txt"
        zenz_w.write_bytes(b"retired-weights-bytes")
        zenz_sf.write_bytes(b"retired-source-bytes")
        zenz_lic.write_bytes(b"licence text must stay")
        zenz_user.write_bytes(b"user file must stay")

        # Dry run lists path, size, reason and deletes nothing.
        r_dry = subprocess.run(
            [
                str(bin_path),
                "clean",
                "--dir",
                str(models_dir),
                "--manifest",
                "models/models.json",
                "--settings",
                str(settings_path),
            ],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=15,
        )
        assert r_dry.returncode == 0, f"clean dry-run failed: {r_dry.stderr}"
        assert "zenz-v3.5-xsmall/konbu.weights" in r_dry.stdout, r_dry.stdout
        assert "zenz-v3.5-xsmall/source/model.safetensors" in r_dry.stdout, r_dry.stdout
        assert "retired model file" in r_dry.stdout, r_dry.stdout
        assert "LICENSE" not in r_dry.stdout and "notes.txt" not in r_dry.stdout, r_dry.stdout
        assert zenz_w.exists() and zenz_sf.exists(), "dry-run must delete nothing"

        # Named chosen model is refused.
        r_chosen = subprocess.run(
            [
                str(bin_path),
                "clean",
                "genmai-90M",
                "--dir",
                str(models_dir),
                "--manifest",
                "models/models.json",
                "--settings",
                str(settings_path),
                "--delete",
            ],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=15,
        )
        assert r_chosen.returncode != 0, "clean must refuse chosen model"

        # --delete removes ONLY the listed retired files; LICENSE & user file stay.
        r_del = subprocess.run(
            [
                str(bin_path),
                "clean",
                "--dir",
                str(models_dir),
                "--manifest",
                "models/models.json",
                "--settings",
                str(settings_path),
                "--delete",
            ],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=15,
        )
        assert r_del.returncode == 0, f"clean --delete failed: {r_del.stderr}"
        assert not zenz_w.exists() and not zenz_sf.exists(), "listed retired files should be deleted"
        assert zenz_lic.exists() and zenz_user.exists(), "LICENSE and user file must remain"

        # 2. Live FIFO download in progress: `konbu-model clean --delete` must leave it alone!
        fifo = repo / "tokenizer.json"
        os.mkfifo(fifo)
        manifest = {
            "models": [
                {
                    "name": "tiny-live",
                    "adapter": "gpt2",
                    "repository": "test/live",
                    "revision": "rev1",
                    "licence": "test",
                    "files": [{"name": "tokenizer.json", "size": 64, "sha256": "0" * 64}],
                }
            ]
        }
        mpath = tmp / "manifest.json"
        mpath.write_text(json.dumps(manifest), encoding="utf-8")
        base_url = "file://" + urllib.parse.quote(str(repo))

        dl_proc = subprocess.Popen(
            [
                str(bin_path),
                "fetch",
                "tiny-live",
                "--dir",
                str(models_dir),
                "--manifest",
                str(mpath),
                "--base-url",
                base_url,
            ],
            cwd=ROOT,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            live_dir = models_dir / "tiny-live"
            staged = _wait_for_staging(live_dir, timeout=5.0)
            assert staged, "live download never created staging dir"
            r_live = subprocess.run(
                [
                    str(bin_path),
                    "clean",
                    "--dir",
                    str(models_dir),
                    "--manifest",
                    str(mpath),
                    "--settings",
                    str(settings_path),
                    "--delete",
                ],
                cwd=ROOT,
                capture_output=True,
                text=True,
                timeout=15,
            )
            assert r_live.returncode == 0, f"clean during live download failed: {r_live.stderr}"
            assert "Skipped tiny-live: download in progress" in r_live.stdout, r_live.stdout
            still_staged = [p for p in live_dir.iterdir() if p.name.startswith(".staging-")]
            assert still_staged, "running download staging dir must not be deleted"
        finally:
            os.kill(dl_proc.pid, signal.SIGTERM)
            try:
                dl_proc.wait(timeout=5.0)
            except subprocess.TimeoutExpired:
                dl_proc.kill()
                dl_proc.wait()


def main() -> int:
    bin_path = build_konbu_model()
    _test_no_f16_flag_rejected(bin_path)
    _test_signal_interrupt(bin_path, signal.SIGTERM, "sigterm", expect_staging_removed=True)
    _test_signal_interrupt(bin_path, signal.SIGINT, "sigint", expect_staging_removed=True)
    _test_signal_interrupt(bin_path, signal.SIGKILL, "sigkill", expect_staging_removed=False)
    _test_clean_cli_and_running_download(bin_path)
    print("PASS test_model_fetch_lifecycle.py: SIGTERM, SIGINT, SIGKILL, stale cleanup, --no-f16-matrices refusal, and clean CLI")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
