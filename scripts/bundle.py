"""Build and verify bin/Konbu.app (InputMethodKit bundle, design 12 & 18).

Never installs, copies to ~/Library, or registers any input source.
"""
from __future__ import annotations

import argparse
import os
from pathlib import Path
from raven_output import linker_object, output as raven_output
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import odin_flags  # noqa: E402

REQUIRED_LICENSES = (
    "MOZC.txt",
    "IPADIC.txt",
    "ICOT.txt",
    "OKINAWA.txt",
    "CC-BY-SA-4.0.txt",
    "MODELS.md",
    "README.md",
)
EXPECTED_BUNDLE_ID = "dev.tacogips.inputmethod.konbu"
EXPECTED_CONNECTION = "dev.tacogips.inputmethod.konbu_Connection"
EXPECTED_CONTROLLER = "KonbuInputController"
EXPECTED_MODES = (
    "dev.tacogips.inputmethod.konbu.Japanese",
    "dev.tacogips.inputmethod.konbu.Kana",
    "dev.tacogips.inputmethod.konbu.Roman",
)


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)


def _make_png_rgba(size: int) -> bytes:
    """Generate a deterministic monochrome-accent Konbu icon PNG (RGBA8)."""
    rows = bytearray()
    cx = (size - 1) / 2.0
    cy = (size - 1) / 2.0
    r_outer = size * 0.44
    r_inner = size * 0.24
    for y in range(size):
        rows.append(0)  # PNG filter type 0 (None)
        for x in range(size):
            dx = x - cx
            dy = y - cy
            dist = (dx * dx + dy * dy) ** 0.5
            if dist <= r_outer:
                # Deep kelp green badge with a crisp white vertical leaf motif.
                in_stem = abs(dx) <= max(1.0, size * 0.06) and abs(dy) <= r_inner
                in_bar = abs(dy + size * 0.04) <= max(1.0, size * 0.05) and abs(dx) <= r_inner
                if in_stem or in_bar:
                    rows.extend((248, 250, 248, 255))
                else:
                    rows.extend((32, 74, 58, 255))
            else:
                rows.extend((0, 0, 0, 0))
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(rows), level=9)
    return (
        b"\x89PNG\r\n\x1a\n"
        + _png_chunk(b"IHDR", ihdr)
        + _png_chunk(b"IDAT", idat)
        + _png_chunk(b"IEND", b"")
    )


def generate_icns(dest: Path) -> None:
    """Write a valid Apple ICNS file containing PNG icon sizes (16..256 px)."""
    chunks = bytearray()
    for ostype, size in (
        (b"icp4", 16),
        (b"icp5", 32),
        (b"icp6", 64),
        (b"ic07", 128),
        (b"ic08", 256),
    ):
        png = _make_png_rgba(size)
        chunks.extend(ostype)
        chunks.extend(struct.pack(">I", len(png) + 8))
        chunks.extend(png)
    total_len = len(chunks) + 8
    dest.write_bytes(b"icns" + struct.pack(">I", total_len) + bytes(chunks))


def run(cmd: list[str], *, capture: bool = False) -> subprocess.CompletedProcess[str]:
    r = subprocess.run(
        cmd,
        cwd=ROOT,
        text=True,
        capture_output=capture,
    )
    if r.returncode != 0:
        if capture:
            if r.stdout:
                sys.stdout.write(r.stdout)
            if r.stderr:
                sys.stderr.write(r.stderr)
        raise SystemExit(r.returncode)
    return r


def build_bundle(dict_path: Path, out_app: Path) -> int:
    if not dict_path.is_file():
        print(f"error: dictionary not found at {dict_path}; run `mise run dict:build` first", file=sys.stderr)
        return 1

    plist_src = ROOT / "app" / "bundle" / "Info.plist"
    if not plist_src.is_file():
        print(f"error: missing {plist_src}", file=sys.stderr)
        return 1

    # Guard against accidental installation outside the repository checkout.
    resolved_out = out_app.resolve()
    if not resolved_out.is_relative_to(ROOT.resolve()):
        print(f"error: refusing to write bundle outside repository: {resolved_out}", file=sys.stderr)
        return 1

    raven_imk = raven_output(ROOT) / "imk"
    raven_imk.mkdir(parents=True, exist_ok=True)
    obj_rel = raven_output() / "imk" / "client_call_bundle.o"

    print("[bundle] compiling imk/client_call.m (release)", flush=True)
    run([
        "clang",
        "-c",
        "-O2",
        "-fobjc-arc",
        "-fobjc-arc-exceptions",
        "-Wall",
        "-Wextra",
        "-Werror",
        "imk/client_call.m",
        "-o",
        str(obj_rel),
    ])

    stage_root = raven_output(ROOT) / "bundle"
    stage_root.mkdir(parents=True, exist_ok=True)
    bin_out = raven_output() / "bundle" / "konbu"
    ui_bin_out = raven_output() / "bundle" / "konbu-ui"
    model_bin_out = raven_output() / "bundle" / "konbu-model"

    print("[bundle] building app/konbu (release)", flush=True)
    flags = odin_flags.base_flags(release=True)
    with linker_object(obj_rel) as link:
        run([
            "odin",
            "build",
            "app/konbu",
            *flags,
            f'-extra-linker-flags:{link}',
            f"-out:{bin_out}",
        ])

    print("[bundle] building app/konbu-ui (release)", flush=True)
    run([
        "odin",
        "build",
        "app/konbu-ui",
        *flags,
        f"-out:{ui_bin_out}",
    ])

    print("[bundle] building cmd/konbu-model (release)", flush=True)
    run([
        "odin",
        "build",
        "cmd/konbu-model",
        *flags,
        f"-out:{model_bin_out}",
    ])

    manifest_src = ROOT / "models" / "models.json"
    if not manifest_src.is_file():
        print(f"error: missing {manifest_src}", file=sys.stderr)
        return 1

    staging_app = stage_root / "Konbu.app.staging"
    if staging_app.exists():
        shutil.rmtree(staging_app)

    contents = staging_app / "Contents"
    macos_dir = contents / "MacOS"
    res_dir = contents / "Resources"
    lic_dir = res_dir / "licenses"
    macos_dir.mkdir(parents=True, exist_ok=True)
    lic_dir.mkdir(parents=True, exist_ok=True)

    shutil.copy2(plist_src, contents / "Info.plist")
    (contents / "PkgInfo").write_bytes(b"APPL????")

    for src_rel, name in (
        (bin_out, "konbu"),
        (ui_bin_out, "konbu-ui"),
        (model_bin_out, "konbu-model"),
    ):
        dst_bin = macos_dir / name
        shutil.copy2(ROOT / src_rel, dst_bin)
        dst_bin.chmod(0o755)

    shutil.copy2(dict_path, res_dir / "konbu.dict")
    shutil.copy2(manifest_src, res_dir / "models.json")
    generate_icns(res_dir / "konbu.icns")

    src_lic = ROOT / "licenses"
    for name in REQUIRED_LICENSES:
        src = src_lic / name
        if not src.is_file():
            print(f"error: missing licence file {src}", file=sys.stderr)
            return 1
        shutil.copy2(src, lic_dir / name)

    print("[bundle] ad-hoc signing Konbu.app", flush=True)
    run(["codesign", "--force", "--deep", "--sign", "-", str(staging_app)])

    out_app.parent.mkdir(parents=True, exist_ok=True)
    if out_app.exists():
        shutil.rmtree(out_app)
    shutil.move(str(staging_app), str(out_app))
    print(f"[bundle] built {out_app}", flush=True)
    return 0


def check_bundle(app_path: Path, typing_path: Path) -> int:
    if not app_path.is_dir():
        print(f"error: bundle not found at {app_path}; run `mise run bundle` first", file=sys.stderr)
        return 1

    contents = app_path / "Contents"
    exe = contents / "MacOS" / "konbu"
    ui_exe = contents / "MacOS" / "konbu-ui"
    model_exe = contents / "MacOS" / "konbu-model"
    plist_path = contents / "Info.plist"
    dict_file = contents / "Resources" / "konbu.dict"
    manifest_file = contents / "Resources" / "models.json"
    icon_file = contents / "Resources" / "konbu.icns"
    lic_dir = contents / "Resources" / "licenses"

    for p in (exe, ui_exe, model_exe, plist_path, dict_file, manifest_file, icon_file):
        if not p.is_file():
            print(f"error: missing bundle file {p}", file=sys.stderr)
            return 1

    # 1. Plist syntax and required keys (design 12, research 8).
    print("[bundle:check] verifying Info.plist", flush=True)
    run(["plutil", "-lint", str(plist_path)])
    with plist_path.open("rb") as fh:
        pl = plistlib.load(fh)

    checks = [
        ("CFBundleIdentifier", EXPECTED_BUNDLE_ID),
        ("CFBundleExecutable", "konbu"),
        ("InputMethodConnectionName", EXPECTED_CONNECTION),
        ("InputMethodServerControllerClass", EXPECTED_CONTROLLER),
        ("LSUIElement", True),
        ("NSPrincipalClass", "NSApplication"),
        ("TISIntendedLanguage", "ja"),
        ("tsInputMethodIconFileKey", "konbu.icns"),
    ]
    for key, want in checks:
        got = pl.get(key)
        if got != want:
            print(f"error: Info.plist {key}={got!r}, expected {want!r}", file=sys.stderr)
            return 1

    repertoire = pl.get("tsInputMethodCharacterRepertoireKey")
    if not isinstance(repertoire, list) or not repertoire:
        print("error: Info.plist missing non-empty tsInputMethodCharacterRepertoireKey", file=sys.stderr)
        return 1

    comp_modes = pl.get("ComponentInputModeDict")
    if not isinstance(comp_modes, dict):
        print("error: Info.plist missing ComponentInputModeDict", file=sys.stderr)
        return 1
    mode_list = comp_modes.get("tsInputModeListKey")
    ordered = comp_modes.get("tsVisibleInputModeOrderedArrayKey")
    if not isinstance(mode_list, dict) or not isinstance(ordered, list):
        print("error: Info.plist ComponentInputModeDict missing mode list or ordered array", file=sys.stderr)
        return 1
    for m in EXPECTED_MODES:
        entry = mode_list.get(m)
        if not isinstance(entry, dict) or entry.get("TISInputSourceID") != m:
            print(f"error: Info.plist missing valid input mode {m}", file=sys.stderr)
            return 1
        if m not in ordered:
            print(f"error: Info.plist ordered modes missing {m}", file=sys.stderr)
            return 1

    # 2. Icon header check.
    icon_bytes = icon_file.read_bytes()
    if len(icon_bytes) < 64 or icon_bytes[:4] != b"icns":
        print("error: invalid konbu.icns header", file=sys.stderr)
        return 1

    # 3. Notices byte-for-byte parity with licenses/ and required model licence content.
    print("[bundle:check] verifying bundled notices", flush=True)
    for name in REQUIRED_LICENSES:
        bundled = lic_dir / name
        src = ROOT / "licenses" / name
        if not bundled.is_file() or bundled.read_bytes() != src.read_bytes():
            print(f"error: bundled notice mismatch for {name}", file=sys.stderr)
            return 1
    cc_text = (lic_dir / "CC-BY-SA-4.0.txt").read_text(encoding="utf-8")
    if "Creative Commons Attribution-ShareAlike 4.0 International" not in cc_text:
        print("error: bundled CC-BY-SA-4.0.txt missing full licence text", file=sys.stderr)
        return 1
    models_md = (lic_dir / "MODELS.md").read_text(encoding="utf-8")
    for needle in (
        "subdiox/genmai-90M",
        "subdiox/genmai-310M",
        "Miwa-Keita/zenz-v3.2-small-gguf",
        "Miwa-Keita/zenz-v2.5-medium",
        "CC BY-SA 4.0",
        "Q8_G64",
        "8-bit",
    ):
        if needle not in models_md:
            print(f"error: bundled MODELS.md missing required attribution/conversion note {needle!r}", file=sys.stderr)
            return 1

    # 4. Ad-hoc signature verification.
    print("[bundle:check] verifying codesign signature", flush=True)
    run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app_path)])
    sig_info = run(["codesign", "-dvv", str(app_path)], capture=True)
    sig_text = (sig_info.stdout or "") + (sig_info.stderr or "")
    if "Signature=adhoc" not in sig_text:
        print(f"error: expected ad-hoc signature, got:\n{sig_text}", file=sys.stderr)
        return 1

    # 5. Linked libraries: system libraries only for all bundled executables.
    print("[bundle:check] verifying linked libraries (system only)", flush=True)
    for label, bin_p, need_imk in (
        ("konbu", exe, True),
        ("konbu-ui", ui_exe, False),
        ("konbu-model", model_exe, False),
    ):
        otool = run(["otool", "-L", str(bin_p)], capture=True)
        libs = []
        for line in otool.stdout.splitlines()[1:]:
            dep = line.strip().split(" (", 1)[0].strip()
            if not dep:
                continue
            libs.append(dep)
            if not (dep.startswith("/System/Library/") or dep.startswith("/usr/lib/")):
                print(f"error: non-system linked library detected in {label}: {dep}", file=sys.stderr)
                return 1
        if need_imk and not any("InputMethodKit.framework" in d for d in libs):
            print("error: konbu binary does not link InputMethodKit.framework", file=sys.stderr)
            return 1

    # 6. Run bundled binary --self-test (verifies selectors/encodings, lifecycle, eval/typing.tsv, scenarios).
    print("[bundle:check] running bundled konbu --self-test", flush=True)
    st = run([str(exe), "--self-test", "--typing", str(typing_path)], capture=True)
    sys.stdout.write(st.stdout)
    if "selectors=12/12" not in st.stdout or "path_ok_failures=0" not in st.stdout or "PASS" not in st.stdout:
        print("error: unexpected --self-test output", file=sys.stderr)
        return 1

    # The self-test uses a mock client, so the start of the real IMKServer is checked on its own.
    print("[bundle:check] creating the real IMKServer", flush=True)
    sc = subprocess.run([str(exe), "--server-check"], capture_output=True, text=True, timeout=30)
    if sc.returncode != 0 or "server-check PASS" not in sc.stdout:
        print(f"error: IMKServer did not start (rc={sc.returncode}): {sc.stderr}", file=sys.stderr)
        return 1

    # 7. Run bundled konbu-ui --smoke in unattended mode with isolated HOME and KONBU_HOME.
    print("[bundle:check] running bundled konbu-ui --smoke (unattended)", flush=True)
    with tempfile.TemporaryDirectory(prefix="konbu-bundle-ui-") as tmp:
        fake_home = Path(tmp) / "home"
        konbu_home = Path(tmp) / "konbu_home"
        fake_home.mkdir()
        konbu_home.mkdir()
        env = dict(os.environ)
        env["HOME"] = str(fake_home)
        env["KONBU_HOME"] = str(konbu_home)
        ui_r = subprocess.run(
            [str(ui_exe), "--smoke", "--manifest", str(manifest_file), "--dict", str(dict_file)],
            cwd=ROOT,
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        if ui_r.returncode != 0 or "konbu-ui smoke ok" not in (ui_r.stdout or ""):
            print(
                f"error: bundled konbu-ui --smoke failed (rc={ui_r.returncode}):\n"
                f"stdout:\n{ui_r.stdout}\nstderr:\n{ui_r.stderr}",
                file=sys.stderr,
            )
            return 1
        sys.stdout.write(ui_r.stdout)
        leftover = list(fake_home.rglob("*"))
        if leftover:
            print(f"error: bundled konbu-ui wrote under HOME: {leftover}", file=sys.stderr)
            return 1

    print("[bundle:check] all bundle checks passed", flush=True)
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_build = sub.add_parser("build", help="Build and ad-hoc sign bin/Konbu.app")
    p_build.add_argument("--dict", type=Path, default=raven_output() / "konbu.dict")
    p_build.add_argument("--out", type=Path, default=Path("bin/Konbu.app"))

    p_check = sub.add_parser("check", help="Verify bin/Konbu.app and run --self-test")
    p_check.add_argument("--app", type=Path, default=Path("bin/Konbu.app"))
    p_check.add_argument("--typing", type=Path, default=Path("eval/typing.tsv"))

    ns = parser.parse_args(argv)
    if ns.cmd == "build":
        return build_bundle(ROOT / ns.dict if not ns.dict.is_absolute() else ns.dict,
                            ROOT / ns.out if not ns.out.is_absolute() else ns.out)
    return check_bundle(ROOT / ns.app if not ns.app.is_absolute() else ns.app,
                        ROOT / ns.typing if not ns.typing.is_absolute() else ns.typing)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
