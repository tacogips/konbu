"""Build and verify imk/client_call.m (debug & release) and static imk safety invariants."""
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from raven_output import linker_object, output as raven_output
import odin_flags  # noqa: E402


LOG_PATTERNS = (
    (re.compile(r'\bimport\s+(?:\w+\s+)?"core:fmt"'), "imports core:fmt"),
    (re.compile(r'\bimport\s+(?:\w+\s+)?"core:log"'), "imports core:log"),
    (re.compile(r"\bNSLog\s*\("), "calls NSLog"),
    (re.compile(r"\bf?printf\s*\("), "calls printf/fprintf"),
    (re.compile(r"\bputs\s*\("), "calls puts"),
    (re.compile(r"\bos\.write(?:_string)?\s*\("), "writes directly via os.write"),
)


def strip_comments(text: str) -> str:
    return re.sub(r"//[^\n]*|/\*.*?\*/", "", text, flags=re.S)


def check_no_logging() -> None:
    imk_dir = ROOT / "imk"
    prod_files = sorted(
        p for p in imk_dir.iterdir()
        if p.is_file()
        and p.suffix in (".odin", ".m", ".h", ".c")
        and not p.name.endswith("_test.odin")
    )
    assert prod_files, "no production files found in imk/"
    for path in prod_files:
        raw = path.read_text(encoding="utf-8")
        if raw.startswith("#+test"):
            continue
        code = strip_comments(raw)
        for rx, desc in LOG_PATTERNS:
            if rx.search(code):
                raise AssertionError(f"{path.relative_to(ROOT)} {desc} (design 13: nothing logs text)")


def check_single_selected_range_caller() -> None:
    """Verify design 10.4: only document_selection calls Client.selected_range."""
    imk_dir = ROOT / "imk"
    callers: list[str] = []
    for path in sorted(imk_dir.glob("*.odin")):
        if path.name.endswith("_test.odin"):
            continue
        code = strip_comments(path.read_text(encoding="utf-8"))
        for m in re.finditer(r"\b\w+\.selected_range\s*\(", code):
            callers.append(f"{path.name}:{code.count(chr(10), 0, m.start()) + 1}")
    if len(callers) != 1 or not callers[0].startswith("access.odin:"):
        raise AssertionError(
            f"expected exactly one Client.selected_range call site in imk/access.odin, found: {callers}"
        )


CHOICE_ISOLATION_PATTERNS = (
    (re.compile(r'konbu:core/choice'), "imports konbu:core/choice"),
    (re.compile(r"\bchoice_(?:store|record|host|arm|tick|due_ns|key_path|file_path|io_ops|save_err_logged)\b", re.I), "references choice store/host"),
    (re.compile(r"\bown_choice\w*\b", re.I), "references own_choice"),
    (re.compile(r"\bchoices_(?:file|key)\b"), "references choices paths"),
    (re.compile(r"\blearn_choices\b"), "references learn_choices"),
)


def check_range_check_choice_isolation() -> None:
    """Verify design-docs/own-choices.md §2 / REVIEW L4: neither correct/ nor imk/fix_host.odin refers to the choice record."""
    targets = [ROOT / "imk" / "fix_host.odin"] + sorted(
        p for p in (ROOT / "correct").glob("*.odin") if not p.name.endswith("_test.odin")
    )
    for path in targets:
        assert path.is_file(), f"expected file not found: {path}"
        code = strip_comments(path.read_text(encoding="utf-8"))
        for rx, desc in CHOICE_ISOLATION_PATTERNS:
            m = rx.search(code)
            if m:
                line = code.count("\n", 0, m.start()) + 1
                raise AssertionError(
                    f"{path.relative_to(ROOT)}:{line} {desc} (design-docs/own-choices.md §2: range check must not refer to own-choice record)"
                )


def run_build_mode(
    mode: str,
    clang_opt: list[str],
    odin_flag_list: list[str],
    extra_env: dict[str, str] | None = None,
) -> None:
    out_dir = raven_output(ROOT) / "imk"
    out_dir.mkdir(parents=True, exist_ok=True)
    obj_rel = raven_output() / "imk" / f"client_call_{mode}.o"

    clang_cmd = [
        "clang",
        "-c",
        *clang_opt,
        "-fobjc-arc",
        "-fobjc-arc-exceptions",
        "-Wall",
        "-Wextra",
        "-Werror",
        "imk/client_call.m",
        "-o",
        str(obj_rel),
    ]
    print(f"[imk {mode}] compiling imk/client_call.m", flush=True)
    r = subprocess.run(clang_cmd, cwd=ROOT)
    if r.returncode != 0:
        raise SystemExit(r.returncode)

    env = dict(os.environ)
    if extra_env:
        env.update(extra_env)

    with linker_object(obj_rel) as link:
        test_cmd = [
            sys.executable,
            "-B",
            "scripts/odin-build.py",
            "test",
            "imk",
            *odin_flag_list,
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            "-define:ODIN_TEST_INLINE=true",
            f'-extra-linker-flags:{link}',
        ]
        print(f"[imk {mode}] running odin test imk", flush=True)
        r = subprocess.run(test_cmd, cwd=ROOT, env=env)
    if r.returncode != 0:
        raise SystemExit(r.returncode)


def main() -> int:
    check_no_logging()
    check_single_selected_range_caller()
    check_range_check_choice_isolation()
    # Debug build: clang -O0 -g + Odin -o:none
    run_build_mode("debug", ["-O0", "-g"], odin_flags.base_flags(release=False))
    # Address-sanitizer build: verifies LL2 close-during-client-call and LL3 off-main-thread dealloc safety
    run_build_mode(
        "asan",
        ["-O0", "-g", "-fsanitize=address"],
        [*odin_flags.base_flags(release=False), "-debug", "-sanitize:address"],
        extra_env={"ASAN_OPTIONS": "detect_stack_use_after_return=1"},
    )
    # Release build: clang -O2 + Odin -o:speed (proves NSException catch in release builds too)
    run_build_mode("release", ["-O2"], odin_flags.base_flags(release=True))
    print("imk client layer checks passed (debug + asan + release + static guards)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
