"""Verify the standalone konbu-ui binary in gekko unattended mode without touching ~/Library."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import odin_flags  # noqa: E402
from odin_paths import build_dir  # noqa: E402


def main() -> int:
    # Build app/konbu-ui using konbu's shared flags (before changing HOME).
    flags = odin_flags.base_flags()
    build_cmd = [sys.executable, "-B", "scripts/odin-build.py", "build", "app/konbu-ui", *flags]
    br = subprocess.run(build_cmd, cwd=ROOT)
    if br.returncode != 0:
        print("FAIL: building app/konbu-ui failed", file=sys.stderr)
        return 1

    bin_path = build_dir(ROOT / "app/konbu-ui") / "konbu-ui"
    if not bin_path.is_file():
        print(f"FAIL: konbu-ui binary not found at {bin_path}", file=sys.stderr)
        return 1

    # Isolate both HOME and KONBU_HOME so any write to ~/Library is caught immediately.
    with tempfile.TemporaryDirectory(prefix="konbu-ui-smoke-") as tmp:
        fake_home = Path(tmp) / "fake_home"
        konbu_home = Path(tmp) / "konbu_home"
        fake_home.mkdir()
        konbu_home.mkdir()

        env = dict(os.environ)
        env["HOME"] = str(fake_home)
        env["KONBU_HOME"] = str(konbu_home)

        r = subprocess.run(
            [str(bin_path), "--smoke", "--manifest", str(ROOT / "models/models.json")],
            cwd=ROOT,
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        if r.returncode != 0:
            print(f"FAIL: konbu-ui --smoke exited {r.returncode}\nstdout:\n{r.stdout}\nstderr:\n{r.stderr}", file=sys.stderr)
            return 1
        if "konbu-ui smoke ok" not in r.stdout:
            print(f"FAIL: missing smoke marker in stdout: {r.stdout!r}", file=sys.stderr)
            return 1

        # Verify --page keys --smoke also succeeds cleanly without touching HOME.
        r_keys = subprocess.run(
            [str(bin_path), "--page", "keys", "--smoke", "--manifest", str(ROOT / "models/models.json")],
            cwd=ROOT,
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        if r_keys.returncode != 0 or "konbu-ui smoke ok" not in r_keys.stdout:
            print(f"FAIL: konbu-ui --page keys --smoke failed (rc={r_keys.returncode})\nstdout:\n{r_keys.stdout}\nstderr:\n{r_keys.stderr}", file=sys.stderr)
            return 1

        # Verify --page check --smoke also succeeds cleanly without touching HOME.
        r_chk = subprocess.run(
            [str(bin_path), "--page", "check", "--smoke", "--manifest", str(ROOT / "models/models.json")],
            cwd=ROOT,
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        if r_chk.returncode != 0 or "konbu-ui smoke ok" not in r_chk.stdout:
            print(f"FAIL: konbu-ui --page check --smoke failed (rc={r_chk.returncode})\nstdout:\n{r_chk.stdout}\nstderr:\n{r_chk.stderr}", file=sys.stderr)
            return 1

        # Verify --page setup --smoke: unattended runs get no macOS operations, so nothing is read or changed.
        r_setup = subprocess.run(
            [str(bin_path), "--page", "setup", "--smoke", "--manifest", str(ROOT / "models/models.json")],
            cwd=ROOT,
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        if r_setup.returncode != 0 or "konbu-ui smoke ok" not in r_setup.stdout:
            print(f"FAIL: konbu-ui --page setup --smoke failed (rc={r_setup.returncode})\nstdout:\n{r_setup.stdout}\nstderr:\n{r_setup.stderr}", file=sys.stderr)
            return 1

        # Verify nothing was created under fake_home (including fake_home/Library).
        leftover = list(fake_home.rglob("*"))
        if leftover:
            print(f"FAIL: konbu-ui wrote under HOME instead of KONBU_HOME: {leftover}", file=sys.stderr)
            return 1

        # Verify unknown CLI flag exits with status 2.
        r_bad = subprocess.run(
            [str(bin_path), "--unknown-flag"],
            cwd=ROOT,
            env=env,
            capture_output=True,
            text=True,
            timeout=15,
        )
        if r_bad.returncode != 2:
            print(f"FAIL: expected exit 2 for unknown flag, got {r_bad.returncode}", file=sys.stderr)
            return 1

        print(f"PASS test_ui.py: {r.stdout.strip()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
