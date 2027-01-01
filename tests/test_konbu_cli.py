#!/usr/bin/env python3
"""Run app/konbu unit tests (CLI table, bundle path, setup orchestration) and
verify symlinked invocation of bin/Konbu.app/Contents/MacOS/konbu with fake HOME."""
from __future__ import annotations

import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from raven_output import linker_object, output as raven_output  # noqa: E402
import bundle as bundle_script  # noqa: E402
import odin_flags  # noqa: E402


def run_odin_unit_tests() -> None:
    out_dir = raven_output(ROOT) / "imk"
    out_dir.mkdir(parents=True, exist_ok=True)
    obj_rel = raven_output() / "imk" / "client_call_app_test.o"
    clang_cmd = [
        "clang",
        "-c",
        "-O0",
        "-g",
        "-fobjc-arc",
        "-fobjc-arc-exceptions",
        "-Wall",
        "-Wextra",
        "-Werror",
        "imk/client_call.m",
        "-o",
        str(obj_rel),
    ]
    r = subprocess.run(clang_cmd, cwd=ROOT)
    if r.returncode != 0:
        raise SystemExit(r.returncode)

    with linker_object(obj_rel) as link:
        cmd = [
            sys.executable,
            "-B",
            "scripts/odin-build.py",
            "test",
            "app/konbu",
            *odin_flags.test_flags(ROOT),
            "-define:ODIN_TEST_INLINE=true",
            f"-extra-linker-flags:{link} -framework Carbon -framework Network",
        ]
        r2 = subprocess.run(cmd, cwd=ROOT)
        if r2.returncode != 0:
            raise SystemExit(r2.returncode)


def run_bundle_identity_checks() -> None:
    # 1. Checked-in Info.plist matches d3c6ce3 mode keys and carries the released identity template.
    src_pl = plistlib.loads((ROOT / "app" / "bundle" / "Info.plist").read_bytes())
    assert src_pl.get("CFBundleIdentifier") == bundle_script.RELEASE_BUNDLE_ID
    assert "TISInputSourceID" not in src_pl, "top-level TISInputSourceID must stay absent (d3c6ce3)"
    modes = src_pl["ComponentInputModeDict"]["tsInputModeListKey"]
    jp = modes[f"{bundle_script.RELEASE_BUNDLE_ID}.Japanese"]
    ka = modes[f"{bundle_script.RELEASE_BUNDLE_ID}.Kana"]
    ro = modes[f"{bundle_script.RELEASE_BUNDLE_ID}.Roman"]
    assert jp.get("tsInputModeDefaultStateKey") is True
    assert jp.get("tsInputModePrimaryInScriptKey") is True
    assert ka.get("tsInputModeDefaultStateKey") is False
    assert "tsInputModePrimaryInScriptKey" not in ka
    assert ro.get("tsInputModeDefaultStateKey") is True
    assert "tsInputModePrimaryInScriptKey" not in ro

    # 2. Pure dev plist & strings rewriting separates dev builds from released identity.
    dev_pl = bundle_script.rewrite_plist_for_dev(src_pl)
    assert dev_pl["CFBundleIdentifier"] == bundle_script.DEV_BUNDLE_ID
    assert dev_pl["InputMethodConnectionName"] == f"{bundle_script.DEV_BUNDLE_ID}_Connection"
    dev_modes = dev_pl["ComponentInputModeDict"]["tsInputModeListKey"]
    assert sorted(dev_modes.keys()) == sorted(bundle_script.bundle_identity(False)[2])
    assert dev_pl["ComponentInputModeDict"]["tsVisibleInputModeOrderedArrayKey"] == list(
        bundle_script.bundle_identity(False)[2]
    )
    for m in bundle_script.bundle_identity(False)[2]:
        assert dev_modes[m]["TISInputSourceID"] == m

    en_src = (ROOT / "app" / "bundle" / "en.lproj" / "InfoPlist.strings").read_text(encoding="utf-8")
    en_dev = bundle_script.rewrite_strings_for_dev(en_src)
    assert f'"{bundle_script.DEV_BUNDLE_ID}" = "Konbu";' in en_dev
    assert f'"{bundle_script.DEV_BUNDLE_ID}.Japanese" = "Konbu romaji";' in en_dev
    assert f'"{bundle_script.RELEASE_BUNDLE_ID}"' not in en_dev
    assert f'"{bundle_script.RELEASE_BUNDLE_ID}.Japanese"' not in en_dev


def run_dict_add_checks(exe: Path, home: Path) -> None:
    """Real processes: words added at the same time all arrive, and the file keeps its comment."""
    env = {"HOME": str(home), "KONBU_HOME": str(home), "PATH": "/usr/bin:/bin"}
    home.mkdir()
    toml = home / "dictionary.toml"
    toml.write_text("# mine\n[words]\n", encoding="utf-8")
    procs = [
        subprocess.Popen([str(exe), "dict", "add", "よろ", f"語{i}"], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        for i in range(12)
    ]
    for p in procs:
        _, err = p.communicate(timeout=30)
        assert p.returncode == 0, err.decode()
    text = toml.read_text(encoding="utf-8")
    assert text.startswith("# mine\n[words]\n"), text
    assert all(f'"語{i}"' in text for i in range(12)), text
    assert [p.name for p in home.iterdir()] == ["dictionary.toml"]

    again = subprocess.run([str(exe), "dict", "add", "よろ", "語1"], env=env, capture_output=True, text=True, timeout=30)
    assert again.returncode == 0 and "すでに" in again.stdout
    assert toml.read_text(encoding="utf-8") == text
    usage = subprocess.run([str(exe), "dict", "add", "よろ"], env=env, capture_output=True, text=True, timeout=30)
    assert usage.returncode == 2


def run_symlinked_bundle_cli_checks() -> None:
    app_path = ROOT / "bin" / "Konbu.app"
    exe = app_path / "Contents" / "MacOS" / "konbu"
    if not exe.is_file():
        print("[test_konbu_cli] skipping symlinked bundle CLI checks (bin/Konbu.app not built yet)")
        return

    try:
        # 0. Built test bundle carries the `.dev` identity and is rejected by `--release` check.
        built_pl = plistlib.loads((app_path / "Contents" / "Info.plist").read_bytes())
        assert built_pl.get("CFBundleIdentifier") == bundle_script.DEV_BUNDLE_ID, built_pl.get("CFBundleIdentifier")
        assert built_pl.get("InputMethodConnectionName") == f"{bundle_script.DEV_BUNDLE_ID}_Connection"
        r_rel = subprocess.run(
            [sys.executable, "-B", "scripts/bundle.py", "check", "--release", "--app", str(app_path), "--typing", "eval/typing.tsv"],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=30,
        )
        assert r_rel.returncode != 0, "bundle.py check --release must reject a .dev bundle"

        with tempfile.TemporaryDirectory(prefix="konbu-sym-cli-") as tmp:
            tmp_p = Path(tmp)
            fake_home = tmp_p / "home"
            konbu_home = tmp_p / "konbu_home"
            link_dir = tmp_p / "brew_bin"
            fake_home.mkdir()
            run_dict_add_checks(exe, tmp_p / "dict_home")
            konbu_home.mkdir()
            link_dir.mkdir()
            sym = link_dir / "konbu"
            sym.symlink_to(exe.resolve())

            env = dict(os.environ)
            env["HOME"] = str(fake_home)
            env["KONBU_HOME"] = str(konbu_home)

            # 1. Symlinked --version resolves real Info.plist version without touching HOME.
            r_ver = subprocess.run([str(sym), "--version"], cwd=tmp_p, env=env, capture_output=True, text=True, timeout=15)
            assert r_ver.returncode == 0, f"--version failed: {r_ver.stderr}"
            assert r_ver.stdout.strip().startswith("konbu "), f"unexpected --version: {r_ver.stdout!r}"

            # 2. Symlinked --help exits 0 and documents setup.
            r_help = subprocess.run([str(sym), "--help"], cwd=tmp_p, env=env, capture_output=True, text=True, timeout=15)
            assert r_help.returncode == 0, f"--help failed: {r_help.stderr}"
            assert "setup" in r_help.stdout and "--no-model" in r_help.stdout, r_help.stdout

            # 3. Unknown argument exits 2 and does NOT start an IMK server.
            r_unk = subprocess.run([str(sym), "--no-such-flag"], cwd=tmp_p, env=env, capture_output=True, text=True, timeout=15)
            assert r_unk.returncode == 2, f"unknown arg expected exit 2, got {r_unk.returncode}"

            # 4. Call without argument from non-launchd exits 2 and does NOT start an IMK server.
            r_noarg = subprocess.run([str(sym)], cwd=tmp_p, env=env, capture_output=True, text=True, timeout=15)
            assert r_noarg.returncode == 2, f"no-arg expected exit 2, got {r_noarg.returncode}"

            # 5. Unknown setup flag exits 2.
            r_sbad = subprocess.run([str(sym), "setup", "--bogus"], cwd=tmp_p, env=env, capture_output=True, text=True, timeout=15)
            assert r_sbad.returncode == 2, f"setup --bogus expected exit 2, got {r_sbad.returncode}"

            # 6. Symlinked --self-test resolves ../Resources/konbu.dict through the symlink without --dict!
            r_st = subprocess.run(
                [str(sym), "--self-test", "--typing", str(ROOT / "eval" / "typing.tsv")],
                cwd=tmp_p,
                env=env,
                capture_output=True,
                text=True,
                timeout=30,
            )
            assert r_st.returncode == 0 and "PASS" in r_st.stdout, (
                f"symlinked --self-test failed (rc={r_st.returncode}):\nstdout:\n{r_st.stdout}\nstderr:\n{r_st.stderr}"
            )

            # 7. Symlinked --server-check resolves the real bundle identifier through the symlink!
            r_sc = subprocess.run(
                [str(sym), "--server-check"],
                cwd=tmp_p,
                env=env,
                capture_output=True,
                text=True,
                timeout=15,
            )
            assert r_sc.returncode == 0 and "PASS" in r_sc.stdout, (
                f"symlinked --server-check failed (rc={r_sc.returncode}):\nstdout:\n{r_sc.stdout}\nstderr:\n{r_sc.stderr}"
            )

            # 8. Zero files touched under fake HOME.
            leftover = list(fake_home.rglob("*"))
            assert not leftover, f"konbu CLI wrote under HOME: {leftover}"
            print(f"PASS test_konbu_cli.py symlinked checks ({r_ver.stdout.strip()})")
    finally:
        bundle_script.unregister_bundle(app_path)


def main() -> int:
    run_bundle_identity_checks()
    run_odin_unit_tests()
    run_symlinked_bundle_cli_checks()
    print("PASS test_konbu_cli.py")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
