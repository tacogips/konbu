#!/usr/bin/env python3
"""Negative test suite for scripts/coverage.py (all 16 cases of design 15.2).

Each case mutates a tiny passing Lean or Quint fixture under a temporary directory
inside .raven/ and verifies BOTH non-zero exit status AND the specific failure
reason in stderr / report.json.
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from raven_output import output as raven_output
FIXTURES = REPO_ROOT / "tests" / "coverage"
COVERAGE_SCRIPT = REPO_ROOT / "scripts" / "coverage.py"
# Tests run side by side, each in a process and with stored results of its own.
CACHES = raven_output(REPO_ROOT) / "neg_tests" / os.environ.get("KONBU_NEG_CACHE", "shared")
WORKERS = 2


def make_fixture(kind: str, tmp: Path) -> Path:
    src = FIXTURES / f"{kind}_base"
    dst = tmp / "proj"
    shutil.copytree(src, dst)
    if kind == "quint":
        # Provide quint-odin link so replay/qmini/main.odin resolves `../../quint-odin`.
        os.symlink(REPO_ROOT / "quint-odin", dst / "quint-odin")
    return dst


def run_cov(
    proj: Path,
    work: Path,
    extra_args: list[str] | None = None,
    *,
    no_cache: bool = False,
    isolate_cache: bool = False,
    cache_file: Path | None = None,
    check_cache_dir: Path | None = None,
    env_overrides: dict[str, str | None] | None = None,
) -> tuple[int, str, dict]:
    report_path = work / "report.json"
    if cache_file is not None:
        mut_cache = cache_file
    elif no_cache or isolate_cache:
        mut_cache = work / "mutant_cache.json"
    else:
        mut_cache = CACHES / "mutant_cache.json"
    if check_cache_dir is not None:
        cc_dir = check_cache_dir
    elif no_cache or isolate_cache:
        cc_dir = work / "check_cache"
    else:
        cc_dir = CACHES / "check_cache"
    cmd = [
        sys.executable,
        "-B",
        str(COVERAGE_SCRIPT),
        "--root",
        str(proj),
        "--work-dir",
        str(work),
        "--out",
        str(report_path),
        "--cache-file",
        str(mut_cache),
        "--check-cache-dir",
        str(cc_dir),
        *(["--no-cache"] if no_cache else []),
        *(extra_args or []),
    ]
    env = dict(os.environ)
    if env_overrides:
        for k, v in env_overrides.items():
            if v is None:
                env.pop(k, None)
            else:
                env[k] = v
    res = subprocess.run(cmd, cwd=str(REPO_ROOT), env=env, capture_output=True, text=True)
    combined = (res.stdout or "") + "\n" + (res.stderr or "")
    report = json.loads(report_path.read_text(encoding="utf-8")) if report_path.is_file() else {}
    return res.returncode, combined, report


def reextract_lean(proj: Path) -> None:
    env = dict(os.environ, RAVEN_SPEC_ROOT=str(REPO_ROOT / "vendor/raven/tests/parity_native"))
    subprocess.run(
        [
            str(REPO_ROOT / "bin" / "raven-ir"),
            "extract-lean",
            "--fragment=advanced",
            str(proj / "core" / "tiny"),
            "-o",
            str(proj / "proofs" / "extracted" / "Tiny.lean"),
        ],
        cwd=str(REPO_ROOT),
        env=env,
        check=True,
        capture_output=True,
        text=True,
    )


def reextract_quint(proj: Path) -> None:
    env = dict(os.environ, RAVEN_SPEC_ROOT=str(REPO_ROOT / "vendor/raven/tests/parity_native"))
    subprocess.run(
        [
            str(REPO_ROOT / "bin" / "raven-ir"),
            "extract-quint",
            "--fragment=advanced",
            str(proj / "core" / "qmini"),
            "-o",
            str(proj / "specs" / "extracted" / "qmini.qnt"),
        ],
        cwd=str(REPO_ROOT),
        env=env,
        check=True,
        capture_output=True,
        text=True,
    )


def regen_quint_codegen(proj: Path) -> None:
    proj_res = proj.resolve()
    subprocess.run(
        [
            str(REPO_ROOT / "bin/raven-quint"),
            "codegen",
            str(proj_res / "replay" / "qmini" / "raven.model.json"),
        ],
        cwd=str(proj_res),
        check=True,
        capture_output=True,
        text=True,
    )


class CoverageNegativeTests(unittest.TestCase):
    def setUp(self):
        base = raven_output(REPO_ROOT) / "neg_tests"
        base.mkdir(parents=True, exist_ok=True)
        self._tmp = tempfile.TemporaryDirectory(prefix="case.", dir=str(base))
        self.tmp = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def assert_fails_with(self, proj: Path, expected_substring: str, *, no_cache: bool = False):
        rc, out, report = run_cov(proj, self.tmp / "work", no_cache=no_cache)
        self.assertNotEqual(rc, 0, f"expected failure containing {expected_substring!r}, but succeeded:\n{out}")
        failures = "\n".join(report.get("failures", []))
        haystack = out + "\n" + failures
        self.assertIn(
            expected_substring,
            haystack,
            f"expected failure reason {expected_substring!r} not found.\nfailures:\n{failures}\noutput:\n{out}",
        )

    # Sanity: untouched tiny Lean and Quint fixtures pass
    def test_00_baselines_pass(self):
        for kind in ("lean", "quint"):
            with self.subTest(kind=kind):
                sub = self.tmp / kind
                sub.mkdir()
                proj = make_fixture(kind, sub)
                rc, out, report = run_cov(proj, sub / "work")
                self.assertEqual(rc, 0, f"{kind}_base failed:\n{out}")
                self.assertTrue(report.get("passed"), f"{kind}_base report not passed: {report.get('failures')}")

    # 1. Unmapped procedure (also private!)
    def test_01_unmapped_private_procedure(self):
        proj = make_fixture("lean", self.tmp)
        p = proj / "core" / "tiny" / "tiny.odin"
        p.write_text(
            p.read_text(encoding="utf-8")
            + "\n@(private)\n@(raven_checked)\nhidden_add :: proc(x: u32) -> u32 {\n\treturn x + 1\n}\n",
            encoding="utf-8",
        )
        reextract_lean(proj)
        self.assert_fails_with(proj, "unmapped procedure: tiny.hidden_add")

    # 2. Stale entry
    def test_02_stale_entry(self):
        proj = make_fixture("lean", self.tmp)
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.ghost"] = {
            "lean": ["Tiny.inc_spec"],
            "proof": "proofs/TinyProofs.lean",
        }
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "stale entry: tiny.ghost")

    # 3. Missing theorem
    def test_03_missing_theorem(self):
        proj = make_fixture("lean", self.tmp)
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.inc"]["lean"] = ["Tiny.does_not_exist"]
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "missing theorem Tiny.does_not_exist")

    # 4. Theorem about another procedure
    def test_04_theorem_about_another_procedure(self):
        proj = make_fixture("lean", self.tmp)
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.inc"]["lean"] = ["Tiny.double_val_spec"]
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "statement does not mention Tiny.inc")

    # 5. Vacuous theorem `f x = f x`
    def test_05_vacuous_fx_eq_fx(self):
        proj = make_fixture("lean", self.tmp)
        pf = proj / "proofs" / "TinyProofs.lean"
        txt = pf.read_text(encoding="utf-8")
        # Replace inc_spec with vacuous `inc x = inc x` and remove inc_ok (which uses inc_spec).
        txt = txt.replace("end Tiny", "theorem inc_refl (x : UInt32) : inc x = inc x := rfl\n\nend Tiny")
        pf.write_text(txt, encoding="utf-8")
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        # Write a proof file with ONLY inc_refl and double_val proofs so no mutant of inc breaks TinyProofs.lean.
        pf.write_text(
            "import proofs.extracted.Tiny\n\nnamespace Tiny\n\n"
            "theorem inc_refl (x : UInt32) : inc x = inc x := rfl\n\n"
            "private theorem add_ok {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :\n"
            "    raven_add_u32 a b = .ok (a + b) := by unfold raven_add_u32; simp [h]\n\n"
            "private theorem len_ok {n : Nat} (h : n ≤ 4294967295) :\n"
            "    raven_len_u32 n = .ok (UInt32.ofNat n) := by unfold raven_len_u32; simp [h]\n\n"
            "theorem double_val_spec (xs : Array UInt8) (x : UInt32) (hs : xs.size < 1000) (hx : x.toNat < 1000) :\n"
            "    double_val xs x = .ok (if xs.size > 0 then x + x else x + 1) := by\n"
            "  unfold double_val\n"
            "  have hl : raven_len_u32 xs.size = .ok (UInt32.ofNat xs.size) := len_ok (by omega)\n"
            "  have hnt : (UInt32.ofNat xs.size).toNat = xs.size := by simp [UInt32.toNat_ofNat']; omega\n"
            "  simp only [hl, bind, Except.bind]\n"
            "  by_cases h : xs.size > 0\n"
            "  · have hgt : UInt32.ofNat xs.size > (0 : UInt32) := by\n"
            "      simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hnt]; exact h\n"
            "    have ha : raven_add_u32 x x = .ok (x + x) := add_ok (by omega)\n"
            "    simp [h, hgt, ha]\n"
            "  · have hngt : ¬ (UInt32.ofNat xs.size > (0 : UInt32)) := by\n"
            "      simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hnt]; exact h\n"
            "    have h1 : (1 : UInt32).toNat = 1 := by decide\n"
            "    have ha : raven_add_u32 x 1 = .ok (x + 1) := add_ok (by omega)\n"
            "    simp [h, hngt, ha]\n\n"
            "theorem double_val_ok (xs : Array UInt8) (x : UInt32) (hs : xs.size < 1000) (hx : x.toNat < 1000) :\n"
            "    double_val_no_fault xs x := by\n"
            "  unfold double_val_no_fault; rw [double_val_spec xs x hs hx]; rfl\n\n"
            "theorem double_val_ok_witness : ∃ (xs : Array UInt8) (x : UInt32) (_ : xs.size < 1000) (_ : x.toNat < 1000), True :=\n"
            "  ⟨#[], 0, by decide, by decide, trivial⟩\n\n"
            "end Tiny\n",
            encoding="utf-8",
        )
        data["procedures"]["tiny.inc"] = {"lean": ["Tiny.inc_refl"], "proof": "proofs/TinyProofs.lean"}
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        tp = proj / "coverage" / "thresholds.json"
        th = json.loads(tp.read_text(encoding="utf-8"))
        th["obligations_covered_pct"] = 0.0
        tp.write_text(json.dumps(th, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "procedure has no killed mutant: tiny.inc", no_cache=True)

    # 6. Proof with sorry
    def test_06_sorry_proof(self):
        proj = make_fixture("lean", self.tmp)
        pf = proj / "proofs" / "TinyProofs.lean"
        txt = pf.read_text(encoding="utf-8").replace(
            "  unfold inc_no_fault\n  rw [inc_spec x hx]\n  rfl",
            "  sorry",
        )
        pf.write_text(txt, encoding="utf-8")
        self.assert_fails_with(proj, "sorry")

    # 7. Hand-edited extraction
    def test_07_edited_extraction(self):
        proj = make_fixture("lean", self.tmp)
        ext = proj / "proofs" / "extracted" / "Tiny.lean"
        ext.write_text(ext.read_text(encoding="utf-8") + "\n-- hand edited\n", encoding="utf-8")
        self.assert_fails_with(proj, "edited or stale extraction")

    # 8. Unreached Quint action
    def test_08_unreached_action(self):
        proj = make_fixture("quint", self.tmp)
        sp = proj / "specs" / "qmini_spec.qnt"
        txt = sp.read_text(encoding="utf-8").replace(
            "  action step = any {\n    do_bump,\n    do_bump,\n    do_reset,\n  }",
            "  action step = do_bump",
        )
        sp.write_text(txt, encoding="utf-8")
        regen_quint_codegen(proj)
        self.assert_fails_with(proj, "unreached model action: do_reset")

    # 9. Exemption without a passing test
    def test_09_exemption_without_test(self):
        proj = make_fixture("lean", self.tmp)
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.double_val"] = {
            "exempt": "This exemption reason is longer than forty characters to test missing test rejection.",
            "test": "tiny.test_does_not_exist",
        }
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        tp = proj / "coverage" / "thresholds.json"
        th = json.loads(tp.read_text(encoding="utf-8"))
        th["core_mapped_pct"] = 50.0
        tp.write_text(json.dumps(th, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "exemption without test")

    # 10. Violated Quint invariant
    def test_10_violated_invariant(self):
        proj = make_fixture("quint", self.tmp)
        sp = proj / "specs" / "qmini_spec.qnt"
        txt = sp.read_text(encoding="utf-8").replace(
            "val bounded = st.count >= 0 and st.count <= 10",
            "val bounded = st.count >= 0 and st.count <= 2",
        )
        sp.write_text(txt, encoding="utf-8")
        regen_quint_codegen(proj)
        self.assert_fails_with(proj, "Quint invariant violated")

    # 11. Missing no_fault entry
    def test_11_missing_no_fault_entry(self):
        proj = make_fixture("lean", self.tmp)
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        del data["procedures"]["tiny.inc"]["no_fault"]
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "missing no_fault entry for Tiny.inc")

    # 12. no_fault theorem assuming `f x = .ok y`
    def test_12_no_fault_assumes_ok(self):
        proj = make_fixture("lean", self.tmp)
        pf = proj / "proofs" / "TinyProofs.lean"
        pf.write_text(
            pf.read_text(encoding="utf-8").replace(
                "end Tiny",
                "theorem inc_bad_partial (x y : UInt32) (h : inc x = .ok y) : inc_no_fault x := by\n"
                "  unfold inc_no_fault; rw [h]; rfl\n\n"
                "theorem inc_bad_partial_witness : ∃ (x y : UInt32) (_ : inc x = .ok y), True :=\n"
                "  ⟨0, 1, by simpa using inc_spec 0 (by decide), trivial⟩\n\nend Tiny",
            ),
            encoding="utf-8",
        )
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.inc"]["no_fault"] = {
            "theorem": "Tiny.inc_bad_partial",
            "witness": "Tiny.inc_bad_partial_witness",
        }
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "hypothesis assumes the result of Tiny.inc")

    # 13. Same assumption hidden inside a definition
    def test_13_no_fault_hidden_in_def(self):
        proj = make_fixture("lean", self.tmp)
        pf = proj / "proofs" / "TinyProofs.lean"
        pf.write_text(
            pf.read_text(encoding="utf-8").replace(
                "end Tiny",
                "def HiddenOk (x : UInt32) : Prop := ∃ y, inc x = .ok y\n"
                "theorem inc_bad_hidden (x : UInt32) (h : HiddenOk x) : inc_no_fault x := by\n"
                "  obtain ⟨y, hy⟩ := h; unfold inc_no_fault; rw [hy]; rfl\n\n"
                "theorem inc_bad_hidden_witness : ∃ (x : UInt32) (_ : HiddenOk x), True :=\n"
                "  ⟨0, ⟨1, by simpa using inc_spec 0 (by decide)⟩, trivial⟩\n\nend Tiny",
            ),
            encoding="utf-8",
        )
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.inc"]["no_fault"] = {
            "theorem": "Tiny.inc_bad_hidden",
            "witness": "Tiny.inc_bad_hidden_witness",
        }
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "hypothesis assumes the result of Tiny.inc")

    # 14. Contradictory hypotheses (mismatched / impossible witness)
    def test_14_no_fault_contradictory_hypotheses(self):
        proj = make_fixture("lean", self.tmp)
        pf = proj / "proofs" / "TinyProofs.lean"
        pf.write_text(
            pf.read_text(encoding="utf-8").replace(
                "end Tiny",
                "theorem inc_bad_absurd (x : UInt32) (h : x < x) : inc_no_fault x :=\n"
                "  absurd h (UInt32.lt_irrefl x)\n\nend Tiny",
            ),
            encoding="utf-8",
        )
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.inc"]["no_fault"] = {
            "theorem": "Tiny.inc_bad_absurd",
            "witness": "Tiny.inc_ok_witness",
        }
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "does not match hypotheses")

    # 15. Constant arguments in no_fault conclusion
    def test_15_no_fault_constant_arguments(self):
        proj = make_fixture("lean", self.tmp)
        pf = proj / "proofs" / "TinyProofs.lean"
        pf.write_text(
            pf.read_text(encoding="utf-8").replace(
                "end Tiny",
                "theorem inc_bad_const : inc_no_fault 0 := by\n"
                "  exact inc_ok 0 (by decide)\n\nend Tiny",
            ),
            encoding="utf-8",
        )
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.inc"]["no_fault"] = {
            "theorem": "Tiny.inc_bad_const",
        }
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "arguments are not distinct bound variables")

    # 16. Quint safe invariant without no_fault
    def test_16_safe_without_no_fault(self):
        proj = make_fixture("quint", self.tmp)
        sp = proj / "specs" / "qmini_spec.qnt"
        txt = sp.read_text(encoding="utf-8").replace(
            "  val safe = and {\n    no_fault,\n    bounded,\n    step_contract,\n  }",
            "  val safe = bounded",
        )
        sp.write_text(txt, encoding="utf-8")
        regen_quint_codegen(proj)
        self.assert_fails_with(proj, "fault probe not caught")

    # 17. no_fault theorem with uninhabited non-Prop extra binder (Empty)
    def test_17_no_fault_non_prop_empty_binder(self):
        proj = make_fixture("lean", self.tmp)
        pf = proj / "proofs" / "TinyProofs.lean"
        pf.write_text(
            pf.read_text(encoding="utf-8").replace(
                "end Tiny",
                "theorem inc_sneak_empty (x : UInt32) (e : Empty) : inc_no_fault x :=\n"
                "  Empty.elim e\n\nend Tiny",
            ),
            encoding="utf-8",
        )
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.inc"]["no_fault"] = {
            "theorem": "Tiny.inc_sneak_empty",
        }
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "non-Prop extra binder")

    # 18. no_fault theorem with Subtype non-Prop extra binder hiding success assumption
    def test_18_no_fault_non_prop_subtype_binder(self):
        proj = make_fixture("lean", self.tmp)
        pf = proj / "proofs" / "TinyProofs.lean"
        pf.write_text(
            pf.read_text(encoding="utf-8").replace(
                "end Tiny",
                "theorem inc_sneak_sub (x : UInt32) (y : { v : UInt32 // inc x = .ok v }) : inc_no_fault x := by\n"
                "  unfold inc_no_fault; rw [y.property]; rfl\n\nend Tiny",
            ),
            encoding="utf-8",
        )
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.inc"]["no_fault"] = {
            "theorem": "Tiny.inc_sneak_sub",
        }
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        self.assert_fails_with(proj, "hypothesis assumes the result of Tiny.inc")

    # 19. Regression: multi-byte UTF-8 comments before Lean procedures keep mutant byte offsets intact
    def test_19_utf8_comments_lean_mutants(self):
        proj = make_fixture("lean", self.tmp)
        src_path = proj / "core" / "tiny" / "tiny.odin"
        src = src_path.read_text(encoding="utf-8")
        src = src.replace(
            "@(raven_checked)\ninc ::",
            "// 日本語のコメント：。！？｡\n@(raven_checked)\ninc ::",
        )
        src_path.write_text(src, encoding="utf-8")
        reextract_lean(proj)
        rc, out, report = run_cov(proj, self.tmp / "work", no_cache=True)
        self.assertEqual(rc, 0, f"Lean UTF-8 comment regression failed:\n{out}")
        self.assertTrue(report.get("passed"), f"expected passed=true: {report.get('failures')}")
        for proc_key in ("tiny.inc", "tiny.double_val"):
            muts = report.get("mutants", {}).get(proc_key, [])
            invalid = [m for m in muts if m.get("status") == "invalid"]
            killed = [m for m in muts if m.get("status") == "killed"]
            self.assertEqual(invalid, [], f"unexpected invalid mutants for {proc_key}: {invalid}")
            self.assertGreaterEqual(len(killed), 1, f"expected killed mutants for {proc_key}: {muts}")

    # 20. Regression: multi-byte UTF-8 comments before Quint procedures keep fault probe and mutant byte offsets intact
    def test_20_utf8_comments_quint_probe_and_mutants(self):
        proj = make_fixture("quint", self.tmp)
        src_path = proj / "core" / "qmini" / "qmini.odin"
        src = src_path.read_text(encoding="utf-8")
        src = src.replace(
            "@(raven_checked)\nbump ::",
            "// 日本語のコメント：。！？｡\n@(raven_checked)\nbump ::",
        ).replace(
            "@(raven_checked)\nreset ::",
            "// 別の日本語コメント：。！？｡\n@(raven_checked)\nreset ::",
        )
        src_path.write_text(src, encoding="utf-8")
        reextract_quint(proj)
        rc, out, report = run_cov(proj, self.tmp / "work", no_cache=True)
        self.assertEqual(rc, 0, f"Quint UTF-8 comment regression failed:\n{out}")
        self.assertTrue(report.get("passed"), f"expected passed=true: {report.get('failures')}")
        self.assertEqual(report.get("counts", {}).get("obligations_covered"), 2)
        for proc_key in ("qmini.bump", "qmini.reset"):
            muts = report.get("mutants", {}).get(proc_key, [])
            invalid = [m for m in muts if m.get("status") == "invalid"]
            killed = [m for m in muts if m.get("status") == "killed"]
            self.assertEqual(invalid, [], f"unexpected invalid mutants for {proc_key}: {invalid}")
            self.assertGreaterEqual(len(killed), 1, f"expected killed mutants for {proc_key}: {muts}")

    # 21. Regression (P2): non-violation Quint error (missing witness name) must fail, not count as reached
    def test_21_quint_witness_requires_positive_violation_evidence(self):
        proj = make_fixture("quint", self.tmp)
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["packages"]["qmini"]["witnesses"] = ["does_not_exist_witness"]
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        rc, out, report = run_cov(proj, self.tmp / "work")
        self.assertNotEqual(rc, 0, f"expected failure on missing witness invariant, got rc=0:\n{out}")
        self.assertEqual(report.get("packages", {}).get("quint", {}).get("qmini", {}).get("witnesses_reached"), 0)
        failures = "\n".join(report.get("failures", []))
        self.assertIn("without positive violation evidence", failures)

    # 22. Regression (P2): crashed, timed-out, or missing quint tool fails witness & fault probes
    def test_22_quint_tool_crash_timeout_and_cannot_start(self):
        # 22a. Tool exits non-zero without violation banner
        with self.subTest(mode="no_evidence"):
            sub = self.tmp / "crash"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_quint = sub / "fake_quint_crash.sh"
            fake_quint.write_text("#!/bin/sh\necho 'simulated crash' >&2\nexit 2\n", encoding="utf-8")
            fake_quint.chmod(0o755)
            rc, out, report = run_cov(
                proj,
                sub / "work",
                extra_args=["--quint-bin", str(fake_quint)],
                isolate_cache=True,
            )
            self.assertNotEqual(rc, 0, f"expected non-zero failure, got rc=0:\n{out}")
            qinfo = report.get("packages", {}).get("quint", {}).get("qmini", {})
            self.assertEqual(qinfo.get("witnesses_reached"), 0)
            self.assertEqual(qinfo.get("obligations_covered"), 0)
            failures = "\n".join(report.get("failures", []))
            self.assertIn("without positive violation evidence", failures)

        # 22b. Tool crashes via signal (SIGKILL -> rc < 0)
        with self.subTest(mode="signal_crash"):
            sub = self.tmp / "signal_crash"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_quint = sub / "fake_quint_sigkill.sh"
            fake_quint.write_text("#!/bin/sh\nkill -9 $$\n", encoding="utf-8")
            fake_quint.chmod(0o755)
            rc, out, report = run_cov(
                proj,
                sub / "work",
                extra_args=["--quint-bin", str(fake_quint)],
                isolate_cache=True,
            )
            self.assertNotEqual(rc, 0, f"expected signal crash failure, got rc=0:\n{out}")
            qinfo = report.get("packages", {}).get("quint", {}).get("qmini", {})
            self.assertEqual(qinfo.get("witnesses_reached"), 0)
            self.assertEqual(qinfo.get("obligations_covered"), 0)
            failures = "\n".join(report.get("failures", []))
            self.assertIn("quint tool crashed", failures)

        # 22c. Tool times out
        with self.subTest(mode="timeout"):
            sub = self.tmp / "timeout"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_quint = sub / "fake_quint_slow.sh"
            fake_quint.write_text("#!/bin/sh\nexec python3 -c 'import time; time.sleep(10)'\n", encoding="utf-8")
            fake_quint.chmod(0o755)
            rc, out, report = run_cov(
                proj,
                sub / "work",
                extra_args=["--quint-bin", str(fake_quint), "--quint-timeout", "1"],
                isolate_cache=True,
            )
            self.assertNotEqual(rc, 0, f"expected timeout failure, got rc=0:\n{out}")
            qinfo = report.get("packages", {}).get("quint", {}).get("qmini", {})
            self.assertEqual(qinfo.get("witnesses_reached"), 0)
            self.assertEqual(qinfo.get("obligations_covered"), 0)
            failures = "\n".join(report.get("failures", []))
            self.assertIn("timed out", failures)

        # 22d. Tool cannot start (missing executable)
        with self.subTest(mode="cannot_start"):
            sub = self.tmp / "missing"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            rc, out, report = run_cov(
                proj,
                sub / "work",
                extra_args=["--quint-bin", str(sub / "no_such_quint_binary")],
                isolate_cache=True,
            )
            self.assertNotEqual(rc, 0, f"expected start failure, got rc=0:\n{out}")
            qinfo = report.get("packages", {}).get("quint", {}).get("qmini", {})
            self.assertEqual(qinfo.get("witnesses_reached"), 0)
            self.assertEqual(qinfo.get("obligations_covered"), 0)
            failures = "\n".join(report.get("failures", []))
            self.assertIn("failed to start", failures)

    # 23. Check reuse (I7): Quint Apalache reuse, invalidation on spec/import/depth/invariant/init/tool-version,
    #     --no-cache, and broken invariant detection with a filled store.
    def test_23_check_reuse_quint_invalidation_and_broken_invariant(self):
        sub = self.tmp / "qreuse"
        sub.mkdir()
        proj = make_fixture("quint", sub)
        helper_path = proj / "specs" / "qmini_helper.qnt"
        helper_path.write_text(
            "module qmini_helper {\n  pure val MAX_COUNT: int = 10\n}\n",
            encoding="utf-8",
        )
        sp = proj / "specs" / "qmini_spec.qnt"
        sp_txt = sp.read_text(encoding="utf-8")
        sp_txt = sp_txt.replace(
            '  import qmini as m from "./extracted/qmini"',
            '  import qmini as m from "./extracted/qmini"\n  import qmini_helper.* from "./qmini_helper"',
        ).replace(
            "  val bounded = st.count >= 0 and st.count <= 10",
            "  val bounded = st.count >= 0 and st.count <= MAX_COUNT",
        ).replace(
            "  val reached_max_witness = not(st.count == 10)",
            "  val safe2 = safe\n  action init2 = init\n  val reached_max_witness = not(st.count == 10)",
        )
        sp.write_text(sp_txt, encoding="utf-8")
        regen_quint_codegen(proj)

        cc_dir = sub / "check_cache"
        shared_mut_cache = sub / "mutant_cache.json"

        def run_case(tag: str, *, no_cache: bool = False, extra_args: list[str] | None = None, env_overrides: dict[str, str | None] | None = None):
            work = sub / f"work_{tag}"
            return run_cov(
                proj,
                work,
                extra_args=extra_args,
                no_cache=no_cache,
                cache_file=None if no_cache else shared_mut_cache,
                check_cache_dir=cc_dir,
                env_overrides=env_overrides,
            )

        # 23a. First run populates check cache and records phase timings + ran_at
        rc, out, rep1 = run_case("run1")
        self.assertEqual(rc, 0, f"initial run failed:\n{out}")
        self.assertTrue(rep1.get("passed"))
        qchecks1 = rep1.get("checks", {}).get("quint_models", [])
        self.assertEqual(len(qchecks1), 1)
        self.assertFalse(qchecks1[0]["reused"])
        self.assertEqual(qchecks1[0]["status"], "ran")
        first_ran_at = qchecks1[0]["ran_at"]
        self.assertTrue(first_ran_at.endswith("Z"))
        phases = rep1.get("timings", {}).get("phases", {})
        for key in (
            "step1_enumerate_seconds",
            "step2_freshness_seconds",
            "step3_lean_compile_seconds",
            "step4_lean_check_and_obligations_seconds",
            "step5a_quint_typecheck_seconds",
            "step5b_quint_veil_seconds",
            "step5cd_quint_witnesses_and_probes_seconds",
            "step6_quint_replay_seconds",
            "step7_mutants_seconds",
            "stats_seconds",
        ):
            self.assertIn(key, phases)

        # 23b. Unchanged second run reuses Apalache result and preserves ran_at
        rc, out, rep2 = run_case("run2")
        self.assertEqual(rc, 0, f"second run failed:\n{out}")
        qchecks2 = rep2.get("checks", {}).get("quint_models", [])
        self.assertTrue(qchecks2[0]["reused"])
        self.assertEqual(qchecks2[0]["status"], "reused")
        self.assertEqual(qchecks2[0]["ran_at"], first_ran_at)

        # 23c. --no-cache runs everything fresh even with a filled store
        rc, out, rep_nc = run_case("nocache", no_cache=True)
        self.assertEqual(rc, 0, f"--no-cache run failed:\n{out}")
        self.assertFalse(rep_nc["checks"]["quint_models"][0]["reused"])
        self.assertEqual(rep_nc["checks"]["quint_models"][0]["status"], "ran")

        # 23d. Spec file edit invalidates check cache
        with self.subTest(change="spec"):
            sp.write_text(sp.read_text(encoding="utf-8") + "\n// spec change\n", encoding="utf-8")
            regen_quint_codegen(proj)
            rc, out, rep = run_case("spec_edit")
            self.assertEqual(rc, 0, f"spec edit run failed:\n{out}")
            self.assertFalse(rep["checks"]["quint_models"][0]["reused"])

        # 23e. Imported file edit invalidates check cache without touching spec
        with self.subTest(change="imported_file"):
            helper_path.write_text(
                helper_path.read_text(encoding="utf-8") + "// imported helper edit\n",
                encoding="utf-8",
            )
            rc, out, rep = run_case("import_edit")
            self.assertEqual(rc, 0, f"import edit run failed:\n{out}")
            self.assertFalse(rep["checks"]["quint_models"][0]["reused"])

        # 23f. Depth change invalidates check cache
        mp = proj / "coverage" / "map.json"
        orig_map_text = mp.read_text(encoding="utf-8")
        with self.subTest(change="depth"):
            data = json.loads(orig_map_text)
            data["packages"]["qmini"]["depth"] = 3
            mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
            rc, out, rep = run_case("depth_edit")
            self.assertEqual(rc, 0, f"depth edit run failed:\n{out}")
            self.assertFalse(rep["checks"]["quint_models"][0]["reused"])
            self.assertEqual(rep["checks"]["quint_models"][0]["depth"], 3)
            mp.write_text(orig_map_text, encoding="utf-8")

        # 23g. Invariant change invalidates check cache without touching spec
        with self.subTest(change="invariant"):
            data = json.loads(orig_map_text)
            data["packages"]["qmini"]["invariant"] = "safe2"
            mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
            rc, out, rep = run_case("inv_edit")
            self.assertEqual(rc, 0, f"invariant edit run failed:\n{out}")
            self.assertFalse(rep["checks"]["quint_models"][0]["reused"])
            self.assertEqual(rep["checks"]["quint_models"][0]["invariant"], "safe2")
            mp.write_text(orig_map_text, encoding="utf-8")

        # 23h. Init predicate change invalidates check cache
        with self.subTest(change="init"):
            data = json.loads(orig_map_text)
            data["packages"]["qmini"]["verify_modules"] = [{"module": "qmini_spec", "init": "init2"}]
            mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
            rc, out, rep = run_case("init_edit")
            self.assertEqual(rc, 0, f"init edit run failed:\n{out}")
            self.assertFalse(rep["checks"]["quint_models"][0]["reused"])
            self.assertEqual(rep["checks"]["quint_models"][0]["init"], "init2")
            mp.write_text(orig_map_text, encoding="utf-8")

        # 23h2. Of several checks that run side by side, one that fails fails the run
        with self.subTest(change="one_of_two_checks_fails"):
            data = json.loads(orig_map_text)
            data["packages"]["qmini"]["verify_modules"] = [
                {"module": "qmini_spec"},
                {"module": "qmini_spec", "invariant": "no_such_invariant"},
            ]
            mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
            rc, out, rep = run_case("two_checks")
            self.assertNotEqual(rc, 0, f"a failing check beside a good one must fail:\n{out}")
            self.assertIn("no_such_invariant", out)
            mp.write_text(orig_map_text, encoding="utf-8")

        # 23i. Tool version changes invalidate check cache (quint, java, apalache, raven-quint)
        real_quint = shutil.which("quint")
        self.assertIsNotNone(real_quint)

        with self.subTest(change="tool_quint_version"):
            w_quint = sub / "wrap_quint.sh"
            w_quint.write_text(
                f'#!/bin/sh\nif [ "$1" = "--version" ]; then echo "0.35.0-testver"; exit 0; fi\nexec "{real_quint}" "$@"\n',
                encoding="utf-8",
            )
            w_quint.chmod(0o755)
            rc, out, rep = run_case("tool_quint", env_overrides={"RAVEN_TOOL_QUINT": str(w_quint)})
            self.assertNotEqual(rc, 0, "Veil must reject an unsupported Quint version")
            self.assertIn("Veil requires Quint", out)
            check = rep["checks"]["quint_models"][0]
            self.assertFalse(check["reused"])
            self.assertEqual(check["status"], "no verdict")
            self.assertNotIn(check["cache_key"], json.loads((cc_dir / "store.json").read_text())["entries"])

        with self.subTest(change="supported_quint_binary"):
            # Same path and supported version, different executable bytes.
            w_quint.write_text(f'#!/bin/sh\nexec "{real_quint}" "$@"\n', encoding="utf-8")
            rc, out, rep = run_case("supported_quint", env_overrides={"RAVEN_TOOL_QUINT": str(w_quint)})
            self.assertEqual(rc, 0, f"supported Quint replacement failed:\n{out}")
            check = rep["checks"]["quint_models"][0]
            self.assertFalse(check["reused"])
            self.assertTrue(check["ok"])
            self.assertNotEqual(check["cache_key"], qchecks1[0]["cache_key"])

        with self.subTest(change="tool_java_version"):
            jdir = sub / "fake_java_bin"
            jdir.mkdir()
            w_java = jdir / "java"
            w_java.write_text(
                f'#!/bin/sh\nif [ "$1" = "-version" ]; then echo \'openjdk version "21.0.99-testver"\' >&2; exit 0; fi\nexit 99\n',
                encoding="utf-8",
            )
            w_java.chmod(0o755)
            rc, out, rep = run_case(
                "tool_java",
                env_overrides={"JAVA_HOME": None, "PATH": f"{jdir}{os.pathsep}{os.environ.get('PATH', '')}"},
            )
            self.assertEqual(rc, 0, f"java version change run failed:\n{out}")
            self.assertFalse(rep["checks"]["quint_models"][0]["reused"])

        with self.subTest(change="tool_apalache_version"):
            ap_home = sub / "fake_apalache_home"
            (ap_home / "bin").mkdir(parents=True)
            w_ap = ap_home / "bin" / "apalache-mc"
            w_ap.write_text('#!/bin/sh\necho "0.62.4-testver"\n', encoding="utf-8")
            w_ap.chmod(0o755)
            rc, out, rep = run_case("tool_apalache", env_overrides={"APALACHE_HOME": str(ap_home)})
            self.assertEqual(rc, 0, f"apalache version change run failed:\n{out}")
            self.assertFalse(rep["checks"]["quint_models"][0]["reused"])

        with self.subTest(change="tool_raven_quint"):
            w_rq = sub / "wrap_raven_quint.sh"
            w_rq.write_text(
                f'#!/bin/sh\n# test wrapper\nexec "{REPO_ROOT / "bin" / "raven-quint"}" "$@"\n',
                encoding="utf-8",
            )
            w_rq.chmod(0o755)
            rc, out, rep = run_case("tool_rq", env_overrides={"RAVEN_TOOL_RAVEN_QUINT": str(w_rq)})
            self.assertEqual(rc, 0, f"raven-quint wrapper run failed:\n{out}")
            self.assertFalse(rep["checks"]["quint_models"][0]["reused"])

        # 23j. Broken invariant is caught even with a filled store, and the failure is never stored
        with self.subTest(change="broken_invariant_with_filled_store"):
            store_before = json.loads((cc_dir / "store.json").read_text(encoding="utf-8"))
            sp.write_text(
                sp.read_text(encoding="utf-8").replace(
                    "val bounded = st.count >= 0 and st.count <= MAX_COUNT",
                    "val bounded = st.count >= 0 and st.count <= 2",
                ),
                encoding="utf-8",
            )
            regen_quint_codegen(proj)
            rc, out, rep = run_case("broken_inv")
            self.assertNotEqual(rc, 0, f"expected failure on broken invariant:\n{out}")
            self.assertIn("Quint invariant violated", "\n".join(rep.get("failures", [])))
            qchk = rep["checks"]["quint_models"][0]
            self.assertFalse(qchk["reused"])
            self.assertEqual(qchk["status"], "failed")
            store_after = json.loads((cc_dir / "store.json").read_text(encoding="utf-8"))
            self.assertNotIn(qchk["cache_key"], store_after.get("entries", {}))
            self.assertEqual(store_before, store_after)

    # 24. Check reuse (I7): Lean proof reuse, invalidation on proof/import/tool-version,
    #     --no-cache, and always-on axiom/sorry check even on a cached .olean.
    def test_24_check_reuse_lean_invalidation_and_always_audit(self):
        sub = self.tmp / "lreuse"
        sub.mkdir()
        proj = make_fixture("lean", sub)
        helper_path = proj / "proofs" / "TinyHelper.lean"
        helper_path.write_text("namespace Tiny\ndef helperBound : Nat := 1000\nend Tiny\n", encoding="utf-8")
        pf = proj / "proofs" / "TinyProofs.lean"
        pf.write_text(
            "import proofs.TinyHelper\n" + pf.read_text(encoding="utf-8"),
            encoding="utf-8",
        )

        cc_dir = sub / "check_cache"
        shared_mut_cache = sub / "mutant_cache.json"

        def run_case(tag: str, *, no_cache: bool = False, env_overrides: dict[str, str | None] | None = None):
            work = sub / f"work_{tag}"
            return run_cov(
                proj,
                work,
                no_cache=no_cache,
                cache_file=None if no_cache else shared_mut_cache,
                check_cache_dir=cc_dir,
                env_overrides=env_overrides,
            )

        # 24a. Initial run compiles Lean proof and runs always-on audit
        rc, out, rep1 = run_case("run1")
        self.assertEqual(rc, 0, f"initial lean run failed:\n{out}")
        lchecks1 = rep1.get("checks", {}).get("lean_proofs", [])
        self.assertEqual(len(lchecks1), 1)
        self.assertFalse(lchecks1[0]["reused"])
        self.assertEqual(lchecks1[0]["status"], "ran")
        first_ran_at = lchecks1[0]["ran_at"]
        self.assertTrue(rep1.get("lean_audit", {}).get("ran"))
        self.assertTrue(rep1.get("lean_audit", {}).get("ok"))
        self.assertGreaterEqual(rep1["lean_audit"]["checked_modules"], 3)

        # 24b. Unchanged second run reuses compiled proof AND still runs axiom/sorry/theorem checks
        rc, out, rep2 = run_case("run2")
        self.assertEqual(rc, 0, f"second lean run failed:\n{out}")
        lchecks2 = rep2["checks"]["lean_proofs"]
        self.assertTrue(lchecks2[0]["reused"])
        self.assertEqual(lchecks2[0]["status"], "reused")
        self.assertEqual(lchecks2[0]["ran_at"], first_ran_at)
        self.assertTrue(rep2["lean_audit"]["ran"])
        self.assertTrue(rep2["lean_audit"]["ok"])

        # 24c. --no-cache recompiles
        rc, out, rep_nc = run_case("nocache", no_cache=True)
        self.assertEqual(rc, 0, f"--no-cache lean run failed:\n{out}")
        self.assertFalse(rep_nc["checks"]["lean_proofs"][0]["reused"])

        # 24d. Editing proof file invalidates cache
        with self.subTest(change="proof_file"):
            pf.write_text(pf.read_text(encoding="utf-8") + "\n-- proof comment\n", encoding="utf-8")
            rc, out, rep = run_case("proof_edit")
            self.assertEqual(rc, 0, f"proof edit failed:\n{out}")
            self.assertFalse(rep["checks"]["lean_proofs"][0]["reused"])

        # 24e. Editing imported helper file invalidates cache without touching proof file
        with self.subTest(change="imported_lean"):
            helper_path.write_text(helper_path.read_text(encoding="utf-8") + "-- helper comment\n", encoding="utf-8")
            rc, out, rep = run_case("helper_edit")
            self.assertEqual(rc, 0, f"helper edit failed:\n{out}")
            self.assertFalse(rep["checks"]["lean_proofs"][0]["reused"])

        # 24f. Changing Lean tool version invalidates cache
        real_lean = os.environ.get("RAVEN_TOOL_LEAN") or shutil.which("lean")
        self.assertIsNotNone(real_lean)
        with self.subTest(change="tool_lean_version"):
            # Keep the executable name for subprocesses that discover Lean by name.
            lean_dir = sub / "lean_bin"
            lean_dir.mkdir()
            w_lean = lean_dir / "lean"
            w_lean.write_text(
                f'#!/bin/sh\nif [ "$1" = "--version" ]; then echo "Lean (version 4.36.0-testver)"; exit 0; fi\nexec "{real_lean}" "$@"\n',
                encoding="utf-8",
            )
            w_lean.chmod(0o755)
            rc, out, rep = run_case(
                "tool_lean",
                env_overrides={
                    "RAVEN_TOOL_LEAN": str(w_lean),
                    "PATH": f"{lean_dir}{os.pathsep}{os.environ.get('PATH', '')}",
                },
            )
            self.assertEqual(rc, 0, f"lean version change failed:\n{out}")
            self.assertFalse(rep["checks"]["lean_proofs"][0]["reused"])

        # 24g. Changing raven-lean binary invalidates cache
        with self.subTest(change="tool_raven_lean"):
            w_rl = sub / "wrap_raven_lean.sh"
            w_rl.write_text(
                f'#!/bin/sh\n# test wrapper\nexec "{REPO_ROOT / "bin" / "raven-lean"}" "$@"\n',
                encoding="utf-8",
            )
            w_rl.chmod(0o755)
            rc, out, rep = run_case("tool_rl", env_overrides={"RAVEN_TOOL_RAVEN_LEAN": str(w_rl)})
            self.assertEqual(rc, 0, f"raven-lean wrapper failed:\n{out}")
            self.assertFalse(rep["checks"]["lean_proofs"][0]["reused"])

        # 24h. Always-on axiom/sorry check catches sorryAx even when loaded from a cached .olean
        with self.subTest(change="always_on_sorry_audit_on_cache_hit"):
            # Refresh current key in store
            rc, out, rep_ref = run_case("refresh")
            self.assertEqual(rc, 0, f"refresh failed:\n{out}")
            cur_key = rep_ref["checks"]["lean_proofs"][0]["cache_key"]
            # Compile a sorry-bearing copy of TinyProofs.lean (without -DwarningAsError=true)
            sorry_proj = sub / "sorry_proj"
            shutil.copytree(proj, sorry_proj)
            spf = sorry_proj / "proofs" / "TinyProofs.lean"
            spf.write_text(
                spf.read_text(encoding="utf-8").replace(
                    "  unfold inc_no_fault\n  rw [inc_spec x hx]\n  rfl",
                    "  sorry",
                ),
                encoding="utf-8",
            )
            tainted_olean_dir = sub / "tainted_olean"
            (tainted_olean_dir / "proofs" / "extracted").mkdir(parents=True)
            lean_env = dict(os.environ, LEAN_PATH=str(tainted_olean_dir))
            for rel in ("proofs/extracted/Tiny.lean", "proofs/TinyHelper.lean", "proofs/TinyProofs.lean"):
                out_ol = tainted_olean_dir / Path(rel).with_suffix(".olean")
                subprocess.run(
                    [str(real_lean), f"--root={sorry_proj}", "-o", str(out_ol), str(sorry_proj / rel)],
                    env=lean_env,
                    check=True,
                    capture_output=True,
                    text=True,
                )
            # Replace the TinyProofs.olean blob in the cache store with valid SHA-256 of the sorry-bearing .olean
            import hashlib
            tainted_bytes = (tainted_olean_dir / "proofs" / "TinyProofs.olean").read_bytes()
            tainted_sha = hashlib.sha256(tainted_bytes).hexdigest()
            (cc_dir / "blobs" / tainted_sha).write_bytes(tainted_bytes)
            store_path = cc_dir / "store.json"
            store_data = json.loads(store_path.read_text(encoding="utf-8"))
            for art in store_data["entries"][cur_key]["artifacts"]:
                if art["rel_path"] == "proofs/TinyProofs.olean":
                    art["sha256"] = tainted_sha
            store_path.write_text(json.dumps(store_data, indent=2), encoding="utf-8")

            rc, out, rep_hit = run_case("sorry_cached")
            self.assertNotEqual(rc, 0, f"expected sorry audit failure on cached olean:\n{out}")
            self.assertTrue(rep_hit["checks"]["lean_proofs"][0]["reused"])
            failures = "\n".join(rep_hit.get("failures", []))
            self.assertIn("Lean axiom/sorry audit failed", failures)
            self.assertIn("sorryAx", failures)

    # 25. Check reuse (I7): damaged store/entries/blobs are ignored; failures, timeouts, and incomplete runs are never stored.
    def test_25_check_reuse_damaged_store_and_failures_not_stored(self):
        # 25a. Truncated / invalid JSON store.json is ignored and repaired
        with self.subTest(mode="corrupt_store_json"):
            sub = self.tmp / "corrupt_json"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            cc_dir = sub / "check_cache"
            mut_cache = sub / "mutant_cache.json"
            cc_dir.mkdir()
            (cc_dir / "store.json").write_text("{truncated invalid json", encoding="utf-8")
            rc, out, rep = run_cov(proj, sub / "work", cache_file=mut_cache, check_cache_dir=cc_dir)
            self.assertEqual(rc, 0, f"corrupt store.json should be ignored:\n{out}")
            self.assertFalse(rep["checks"]["quint_models"][0]["reused"])
            self.assertTrue(rep["checks"]["store_warnings"])
            # Subsequent run should now reuse the repaired store
            rc2, out2, rep2 = run_cov(proj, sub / "work2", cache_file=mut_cache, check_cache_dir=cc_dir)
            self.assertEqual(rc2, 0, f"repaired store run failed:\n{out2}")
            self.assertTrue(rep2["checks"]["quint_models"][0]["reused"])

        # 25b. Damaged individual Quint entry (status != ok / complete != True) is ignored and repaired
        with self.subTest(mode="damaged_quint_entry"):
            sub = self.tmp / "bad_qentry"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            cc_dir = sub / "check_cache"
            mut_cache = sub / "mutant_cache.json"
            rc1, out1, rep1 = run_cov(proj, sub / "w1", cache_file=mut_cache, check_cache_dir=cc_dir)
            self.assertEqual(rc1, 0, f"fill failed:\n{out1}")
            key = rep1["checks"]["quint_models"][0]["cache_key"]
            store_path = cc_dir / "store.json"
            data = json.loads(store_path.read_text(encoding="utf-8"))
            data["entries"][key]["complete"] = False
            store_path.write_text(json.dumps(data, indent=2), encoding="utf-8")
            rc2, out2, rep2 = run_cov(proj, sub / "w2", cache_file=mut_cache, check_cache_dir=cc_dir)
            self.assertEqual(rc2, 0, f"damaged entry should be ignored:\n{out2}")
            self.assertFalse(rep2["checks"]["quint_models"][0]["reused"])

        # 25c. Corrupted Lean .olean blob in store is detected via SHA-256, ignored, and repaired
        with self.subTest(mode="corrupted_lean_blob"):
            sub = self.tmp / "bad_blob"
            sub.mkdir()
            proj = make_fixture("lean", sub)
            cc_dir = sub / "check_cache"
            mut_cache = sub / "mutant_cache.json"
            rc1, out1, rep1 = run_cov(proj, sub / "w1", cache_file=mut_cache, check_cache_dir=cc_dir)
            self.assertEqual(rc1, 0, f"lean fill failed:\n{out1}")
            key = rep1["checks"]["lean_proofs"][0]["cache_key"]
            data = json.loads((cc_dir / "store.json").read_text(encoding="utf-8"))
            blob_sha = data["entries"][key]["artifacts"][0]["sha256"]
            blob_path = cc_dir / "blobs" / blob_sha
            blob_path.write_bytes(b"corrupted olean bytes")
            rc2, out2, rep2 = run_cov(proj, sub / "w2", cache_file=mut_cache, check_cache_dir=cc_dir)
            self.assertEqual(rc2, 0, f"corrupted blob should be ignored:\n{out2}")
            self.assertFalse(rep2["checks"]["lean_proofs"][0]["reused"])
            # Next run should reuse the repaired blob
            rc3, out3, rep3 = run_cov(proj, sub / "w3", cache_file=mut_cache, check_cache_dir=cc_dir)
            self.assertEqual(rc3, 0, f"repaired blob reuse failed:\n{out3}")
            self.assertTrue(rep3["checks"]["lean_proofs"][0]["reused"])

        # 25d. Incomplete Apalache run (exits 0 without NoError confirmation) fails and is never stored
        with self.subTest(mode="incomplete_apalache_not_stored"):
            sub = self.tmp / "incomplete_ap"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            cc_dir = sub / "check_cache"
            fake_rq = sub / "fake_rq_incomplete.sh"
            fake_rq.write_text(
                f'#!/bin/sh\nif [ "$1" = "verify" ]; then echo "partial output"; exit 0; fi\nexec "{REPO_ROOT / "bin" / "raven-quint"}" "$@"\n',
                encoding="utf-8",
            )
            fake_rq.chmod(0o755)
            rc, out, rep = run_cov(
                proj,
                sub / "w1",
                check_cache_dir=cc_dir,
                isolate_cache=True,
                env_overrides={"RAVEN_TOOL_RAVEN_QUINT": str(fake_rq)},
            )
            self.assertNotEqual(rc, 0, f"incomplete apalache must fail:\n{out}")
            self.assertIn("without complete verification confirmation", "\n".join(rep.get("failures", [])))
            self.assertFalse((cc_dir / "store.json").exists())

        # 25e. Timed-out Apalache run fails and is never stored
        with self.subTest(mode="timeout_apalache_not_stored"):
            sub = self.tmp / "timeout_ap"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            cc_dir = sub / "check_cache"
            fake_rq = sub / "fake_rq_slow.sh"
            fake_rq.write_text(
                f'#!/bin/sh\nif [ "$1" = "verify" ]; then exec python3 -c "import time; time.sleep(10)"; fi\nexec "{REPO_ROOT / "bin" / "raven-quint"}" "$@"\n',
                encoding="utf-8",
            )
            fake_rq.chmod(0o755)
            rc, out, rep = run_cov(
                proj,
                sub / "w1",
                extra_args=["--apalache-timeout", "1"],
                check_cache_dir=cc_dir,
                isolate_cache=True,
                env_overrides={"RAVEN_TOOL_RAVEN_QUINT": str(fake_rq)},
            )
            self.assertNotEqual(rc, 0, f"timed out apalache must fail:\n{out}")
            self.assertIn("timed out", "\n".join(rep.get("failures", [])))
            self.assertFalse((cc_dir / "store.json").exists())

    # 26. LE2: crashed, timed-out, diagnostic-free, or missing mutation checkers fail and earn zero kills.
    def test_26_le2_crashed_and_failed_mutant_checkers(self):
        # 26a. Lean mutant checker crashes with SIGKILL (-9) -> must fail run, 0 kills, never cached.
        with self.subTest(mode="lean_sigkill"):
            sub = self.tmp / "le2_lean_sigkill"
            sub.mkdir()
            proj = make_fixture("lean", sub)
            fake_rl = sub / "fake_rl_sigkill.sh"
            # Succeed on baseline (when RAVEN_LEAN_SRC == proj), SIGKILL on mutant dirs (under work/mut/).
            fake_rl.write_text(
                f'#!/bin/sh\ncase "$RAVEN_LEAN_SRC" in\n  */mut/*) kill -9 $$ ;;\n  *) exec "{REPO_ROOT / "bin" / "raven-lean"}" "$@" ;;\nesac\n',
                encoding="utf-8",
            )
            fake_rl.chmod(0o755)
            mut_cache = sub / "mut_cache.json"
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                cache_file=mut_cache,
                env_overrides={"RAVEN_TOOL_RAVEN_LEAN": str(fake_rl)},
            )
            self.assertNotEqual(rc, 0, f"Lean mutant SIGKILL must fail coverage:\n{out}")
            self.assertEqual(rep.get("counts", {}).get("mutants_killed"), 0, f"SIGKILL must earn 0 kills: {rep.get('mutants')}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("mutant evaluation tool error", failures)
            # Tool errors must never be cached.
            if mut_cache.is_file():
                cached_entries = json.loads(mut_cache.read_text(encoding="utf-8")).get("entries", {})
                self.assertEqual(cached_entries, {}, f"SIGKILL mutant errors must not be cached: {cached_entries}")

        # 26b. Direct unit verification of positive-evidence classifiers for every LE2 failure mode
        #      (exit 1 without diagnostic, SIGKILL, timeout, start_failed, missing import, incomplete exit 0).
        with self.subTest(mode="classifier_all_failure_modes"):
            sys.path.insert(0, str(REPO_ROOT / "scripts"))
            import coverage as cov_mod  # noqa: E402

            for label, rc, out_s, err_s, ek, em in (
                ("lean_exit1_no_diag", 1, "", "simulated tool failure\n", None, ""),
                ("lean_sigkill", -9, "", "", None, ""),
                ("lean_timeout", None, "", "", "timeout", "timed out after 300s"),
                ("lean_start_failed", None, "", "", "start_failed", "No such file or directory"),
                ("lean_missing_import", 1, "/tmp/m/proofs/T.lean:1:0: error: unknown module prefix 'Foo'\n", "", None, ""),
            ):
                st, det, fk = cov_mod.verify_lean_mutant_result(
                    rc, out_s, err_s, ek, em,
                    Path("/tmp/m"), {"proofs/T.lean"}, "proofs/extracted/T.lean", {}, set(),
                )
                self.assertEqual(st, "error", f"{label} must classify as error, got {st}: {det}")
                self.assertFalse(fk)

            for label, rc, out_s, err_s, ek, em in (
                ("ap_exit1_no_diag", 1, "", "apalache startup error\n", None, ""),
                ("ap_sigkill", -9, "", "", None, ""),
                ("ap_timeout", None, "", "", "timeout", "timed out after 900s"),
                ("ap_start_failed", None, "", "", "start_failed", "No such file or directory"),
                ("ap_rc0_incomplete", 0, "partial output\n", "", None, ""),
            ):
                st, det = cov_mod.verify_apalache_mutant_result("safe", rc, out_s, err_s, ek, em)
                self.assertEqual(st, "error", f"{label} must classify as error, got {st}: {det}")

            # Positive controls: genuine Lean proof error and genuine Apalache counterexample still kill.
            st_ok, _, fk_ok = cov_mod.verify_lean_mutant_result(
                1,
                "/tmp/m/proofs/T.lean:10:2: error: tactic 'rfl' failed\n",
                "", None, "",
                Path("/tmp/m"), {"proofs/T.lean"}, "proofs/extracted/T.lean",
                {"proofs/T.lean": [{"name": "T.spec", "start_line": 8, "end_line": 12}]},
                {"T.spec"},
            )
            self.assertEqual(st_ok, "killed")
            self.assertTrue(fk_ok)
            st_ap, _ = cov_mod.verify_apalache_mutant_result(
                "safe", 1, "[violation] Found an issue (100ms).\n  ❌ safe\n", "error: found a counterexample\n", None, "",
            )
            self.assertEqual(st_ap, "killed")

        # 26c. Quint simulation mutant checker crashes with SIGKILL (-9) -> must fail run, 0 kills.
        with self.subTest(mode="quint_sim_sigkill"):
            sub = self.tmp / "le2_qsim_sigkill"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            real_quint = shutil.which("quint")
            fake_q = sub / "fake_q_sigkill_mut.sh"
            fake_q.write_text(
                f'#!/bin/sh\nfor a in "$@"; do case "$a" in */mut/*) kill -9 $$ ;; esac; done\nexec "{real_quint}" "$@"\n',
                encoding="utf-8",
            )
            fake_q.chmod(0o755)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                extra_args=["--quint-bin", str(fake_q)],
                cache_file=sub / "mut_cache.json",
            )
            self.assertNotEqual(rc, 0, f"Quint simulation SIGKILL on mutant must fail coverage:\n{out}")
            self.assertEqual(rep.get("counts", {}).get("mutants_killed"), 0, f"Quint SIGKILL must earn 0 kills: {rep.get('mutants')}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("mutant evaluation tool error", failures)

        # 26d. Quint Apalache mutant checker exits 1 without counterexample evidence -> must fail run, 0 kills.
        with self.subTest(mode="apalache_exit1_no_diag"):
            sub = self.tmp / "le2_ap_exit1"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = sub / "fake_rq_exit1.sh"
            fake_rq.write_text(
                f'#!/bin/sh\ncase "$2" in\n  */mut/*) echo "apalache startup error" >&2; exit 1 ;;\n  *) exec "{REPO_ROOT / "bin" / "raven-quint"}" "$@" ;;\nesac\n',
                encoding="utf-8",
            )
            fake_rq.chmod(0o755)
            real_quint = shutil.which("quint")
            fake_q = sub / "fake_q_hold_mut.sh"
            fake_q.write_text(
                f'#!/bin/sh\nfor a in "$@"; do case "$a" in */mut/*) exit 0 ;; esac; done\nexec "{real_quint}" "$@"\n',
                encoding="utf-8",
            )
            fake_q.chmod(0o755)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                extra_args=["--quint-bin", str(fake_q)],
                cache_file=sub / "mut_cache.json",
                env_overrides={"RAVEN_TOOL_RAVEN_QUINT": str(fake_rq)},
            )
            self.assertNotEqual(rc, 0, f"Apalache exit 1 without counterexample must fail coverage:\n{out}")
            self.assertEqual(rep.get("counts", {}).get("mutants_killed"), 0, f"Apalache exit 1 without counterexample must earn 0 kills: {rep.get('mutants')}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("mutant evaluation tool error", failures)

        # 26e. Legacy unversioned mutant cache file is ignored so all mutants run fresh.
        with self.subTest(mode="legacy_mutant_cache_ignored"):
            sub = self.tmp / "le2_legacy_cache"
            sub.mkdir()
            proj = make_fixture("lean", sub)
            mut_cache = sub / "legacy_mut_cache.json"
            mut_cache.write_text(json.dumps({"fake_old_key": {"status": "killed", "detail": "old"}}), encoding="utf-8")
            rc, out, rep = run_cov(proj, sub / "work", cache_file=mut_cache)
            self.assertEqual(rc, 0, f"legacy mutant cache should be ignored cleanly:\n{out}")
            for mlist in rep.get("mutants", {}).values():
                for m in mlist:
                    self.assertFalse(m.get("cached"), f"expected fresh mutant run, got cached: {m}")
            upgraded = json.loads(mut_cache.read_text(encoding="utf-8"))
            self.assertEqual(upgraded.get("schema_version"), 2)
            self.assertNotIn("fake_old_key", upgraded.get("entries", {}))

    # 27. LE4: reflexive theorem `f x = f x` is rejected even when a valid `no_fault` proof kills mutants.
    def test_27_le4_reflexive_theorem_with_valid_no_fault(self):
        proj = make_fixture("lean", self.tmp)
        pf = proj / "proofs" / "TinyProofs.lean"
        # Keep a valid direct inc_ok + inc_ok_witness (so mutants of inc break TinyProofs.lean!),
        # but map tiny.inc's functional theorem to reflexive `inc_refl`.
        pf.write_text(
            "import proofs.extracted.Tiny\n\nnamespace Tiny\n\n"
            "theorem inc_refl (x : UInt32) : inc x = inc x := rfl\n\n"
            "private theorem add_ok {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :\n"
            "    raven_add_u32 a b = .ok (a + b) := by unfold raven_add_u32; simp [h]\n\n"
            "private theorem len_ok {n : Nat} (h : n ≤ 4294967295) :\n"
            "    raven_len_u32 n = .ok (UInt32.ofNat n) := by unfold raven_len_u32; simp [h]\n\n"
            "theorem inc_ok (x : UInt32) (hx : x.toNat < 1000) : inc_no_fault x := by\n"
            "  unfold inc_no_fault inc\n"
            "  by_cases h : x < 100\n"
            "  · have h1 : (1 : UInt32).toNat = 1 := by decide\n"
            "    have ha : raven_add_u32 x 1 = .ok (x + 1) := add_ok (by omega)\n"
            "    simp [h, ha]; rfl\n"
            "  · simp [h, pure, Except.pure]; rfl\n\n"
            "theorem inc_ok_witness : ∃ (x : UInt32) (_ : x.toNat < 1000), True :=\n"
            "  ⟨0, by decide, trivial⟩\n\n"
            "theorem double_val_spec (xs : Array UInt8) (x : UInt32) (hs : xs.size < 1000) (hx : x.toNat < 1000) :\n"
            "    double_val xs x = .ok (if xs.size > 0 then x + x else x + 1) := by\n"
            "  unfold double_val\n"
            "  have hl : raven_len_u32 xs.size = .ok (UInt32.ofNat xs.size) := len_ok (by omega)\n"
            "  have hnt : (UInt32.ofNat xs.size).toNat = xs.size := by simp [UInt32.toNat_ofNat']; omega\n"
            "  simp only [hl, bind, Except.bind]\n"
            "  by_cases h : xs.size > 0\n"
            "  · have hgt : UInt32.ofNat xs.size > (0 : UInt32) := by\n"
            "      simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hnt]; exact h\n"
            "    have ha : raven_add_u32 x x = .ok (x + x) := add_ok (by omega)\n"
            "    simp [h, hgt, ha]\n"
            "  · have hngt : ¬ (UInt32.ofNat xs.size > (0 : UInt32)) := by\n"
            "      simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hnt]; exact h\n"
            "    have h1 : (1 : UInt32).toNat = 1 := by decide\n"
            "    have ha : raven_add_u32 x 1 = .ok (x + 1) := add_ok (by omega)\n"
            "    simp [h, hngt, ha]\n\n"
            "theorem double_val_ok (xs : Array UInt8) (x : UInt32) (hs : xs.size < 1000) (hx : x.toNat < 1000) :\n"
            "    double_val_no_fault xs x := by\n"
            "  unfold double_val_no_fault; rw [double_val_spec xs x hs hx]; rfl\n\n"
            "theorem double_val_ok_witness : ∃ (xs : Array UInt8) (x : UInt32) (_ : xs.size < 1000) (_ : x.toNat < 1000), True :=\n"
            "  ⟨#[], 0, by decide, by decide, trivial⟩\n\n"
            "end Tiny\n",
            encoding="utf-8",
        )
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["procedures"]["tiny.inc"]["lean"] = ["Tiny.inc_refl"]
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
        # Run both reflexive (`inc_refl`) and non-rfl tautology (`inc_taut`) cases with valid `inc_ok`.
        sub2 = self.tmp / "taut"
        sub2.mkdir()
        proj2 = make_fixture("lean", sub2)
        pf2 = proj2 / "proofs" / "TinyProofs.lean"
        pf2.write_text(
            pf.read_text(encoding="utf-8").replace(
                "theorem inc_refl (x : UInt32) : inc x = inc x := rfl",
                "theorem inc_taut (x : UInt32) : (inc x = .ok 0) ∨ (inc x ≠ .ok 0) := Classical.em _",
            ),
            encoding="utf-8",
        )
        mp2 = proj2 / "coverage" / "map.json"
        data2 = json.loads(mp2.read_text(encoding="utf-8"))
        data2["procedures"]["tiny.inc"]["lean"] = ["Tiny.inc_taut"]
        mp2.write_text(json.dumps(data2, indent=2), encoding="utf-8")

        from concurrent.futures import ThreadPoolExecutor

        with ThreadPoolExecutor(max_workers=1) as pool:
            f1 = pool.submit(run_cov, proj, self.tmp / "work", no_cache=True)
            f2 = pool.submit(run_cov, proj2, sub2 / "work", no_cache=True)
            rc, out, rep = f1.result()
            rc2, out2, rep2 = f2.result()

        self.assertNotEqual(rc, 0, f"reflexive theorem with valid inc_ok must fail coverage:\n{out}")
        failures = "\n".join(rep.get("failures", []))
        self.assertIn("reflexive", failures.lower())

        with self.subTest(mode="non_rfl_tautology_with_valid_no_fault"):
            self.assertNotEqual(rc2, 0, f"non-rfl tautology with valid inc_ok must fail coverage:\n{out2}")
            failures2 = "\n".join(rep2.get("failures", []))
            self.assertIn("tiny.inc", failures2)

    # 28. LE7: nested core package, loose root-level core file, and empty core inventory must all fail.
    def test_28_le7_nested_loose_and_empty_core_layouts(self):
        # 28a. Nested package core/tiny/sub/child.odin alongside mapped core/tiny/tiny.odin
        with self.subTest(layout="nested"):
            sub = self.tmp / "nested"
            sub.mkdir()
            proj = make_fixture("lean", sub)
            nested_dir = proj / "core" / "tiny" / "sub"
            nested_dir.mkdir(parents=True)
            (nested_dir / "child.odin").write_text(
                "package sub\n\n@(raven_checked)\nplus_one :: proc(x: u32) -> u32 {\n\treturn x + 1\n}\n",
                encoding="utf-8",
            )
            rc, out, rep = run_cov(proj, sub / "work")
            self.assertNotEqual(rc, 0, f"nested core package must fail coverage:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("nested", failures.lower())

        # 28b. Loose production file directly under core/loose.odin
        with self.subTest(layout="loose"):
            sub = self.tmp / "loose"
            sub.mkdir()
            proj = make_fixture("lean", sub)
            (proj / "core" / "loose.odin").write_text(
                "package core_loose\n\n@(raven_checked)\nloose_fn :: proc(x: u32) -> u32 {\n\treturn x + 1\n}\n",
                encoding="utf-8",
            )
            rc, out, rep = run_cov(proj, sub / "work")
            self.assertNotEqual(rc, 0, f"loose root-level core file must fail coverage:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("loose", failures.lower())

        # 28c. Empty core procedure inventory
        with self.subTest(layout="empty"):
            sub = self.tmp / "empty"
            sub.mkdir()
            proj = make_fixture("lean", sub)
            shutil.rmtree(proj / "core" / "tiny")
            mp = proj / "coverage" / "map.json"
            mp.write_text(json.dumps({"packages": {}, "procedures": {}}, indent=2), encoding="utf-8")
            rc, out, rep = run_cov(proj, sub / "work")
            self.assertNotEqual(rc, 0, f"empty core inventory must fail coverage:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("empty", failures.lower())

    # 29. LE10: compose_spec witnesses require real provenance from a normal initial state.
    def test_29_le10_compose_witness_provenance(self):
        from concurrent.futures import ThreadPoolExecutor

        spec = REPO_ROOT / "specs" / "compose_spec.qnt"

        def _run_q(cmd: list[str]) -> subprocess.CompletedProcess[str]:
            try:
                return subprocess.run(cmd, cwd=str(REPO_ROOT), capture_output=True, text=True, timeout=180)
            except subprocess.TimeoutExpired as error:
                self.fail(f"no verdict after 180s: {error.cmd}")

        invs = ("classic_after_space_witness", "round2_fail_applies_round1_witness")
        with ThreadPoolExecutor(max_workers=1) as pool:
            f_scores = {
                inv: pool.submit(
                    _run_q,
                    [
                        "quint", "run", str(spec), "--main", "compose_spec", "--backend", "rust",
                        "--step", "do_scores", "--invariant", inv,
                        "--max-steps", "1", "--max-samples", "200", "--seed", "42", "--verbosity", "1",
                    ],
                )
                for inv in invs
            }
            f_full = {
                inv: pool.submit(
                    _run_q,
                    [
                        "quint", "run", str(spec), "--main", "compose_spec", "--backend", "rust",
                        "--invariant", inv,
                        "--max-steps", "40", "--max-samples", "5000", "--seed", "42", "--verbosity", "1",
                    ],
                )
                for inv in invs
            }
            f_det = pool.submit(
                _run_q,
                ["quint", "test", str(spec), "--main", "compose_spec", "--backend", "rust", "--seed", "42"],
            )

        for inv in invs:
            with self.subTest(step_only_scores=inv):
                res = f_scores[inv].result()
                self.assertEqual(
                    res.returncode,
                    0,
                    f"{inv} must NOT be violated by do_scores alone without normal start + request/Space/round-1:\n{res.stdout}\n{res.stderr}",
                )
        for inv in invs:
            with self.subTest(full_simulation_reaches=inv):
                res = f_full[inv].result()
                self.assertNotEqual(res.returncode, 0, f"{inv} must still be reachable in full simulation")
                self.assertIn("[violation] Found an issue", res.stdout)
        with self.subTest(deterministic_traces=True):
            res = f_det.result()
            self.assertEqual(res.returncode, 0, f"deterministic provenance traces failed:\n{res.stdout}\n{res.stderr}")
            self.assertIn("classic_after_space_traceTest", res.stdout)
            self.assertIn("round2_fail_traceTest", res.stdout)

    def test_30_invariant_parts_must_be_the_whole_invariant(self):
        sys.path.insert(0, str(REPO_ROOT / "scripts"))
        try:
            import coverage as cov_mod  # noqa: E402
        finally:
            sys.path.pop(0)
        problem = cov_mod.invariant_parts_problem
        spec = "val a = x > 0\nval b = y > 0\nval safe = and { a, b, }\n"
        entry = lambda inv, **kw: {"module": "m", "invariant": inv, **kw}
        self.assertIsNone(problem(spec, "safe", ["m"]))
        self.assertIsNone(problem(spec, "safe", [{"module": "m", "init": "i"}]))
        self.assertIsNone(problem(spec, "safe", [entry("a"), entry("b")]))
        self.assertIsNotNone(problem(spec, "safe", [entry("a")]))
        self.assertIsNotNone(problem(spec, "safe", [entry("a"), entry("a")]))
        # each initial state needs all parts, and each module too
        self.assertIsNotNone(problem(spec, "safe", [entry("a", init="i"), entry("b", init="j")]))
        self.assertIsNotNone(problem(spec, "safe", [entry("a"), {"module": "n", "invariant": "b"}]))
        # a part that is not a plain name, a second definition or a comment does not count
        self.assertIsNotNone(problem(spec.replace("b, }", "b, z > 0 }"), "safe", [entry("a"), entry("b")]))
        self.assertIsNotNone(problem(spec.replace("a, b", "a, // b\n"), "safe", [entry("a"), entry("b")]))
        self.assertIsNotNone(problem(spec + spec, "safe", [entry("a"), entry("b")]))

        cfg = json.loads((REPO_ROOT / "coverage/map.json").read_text(encoding="utf-8"))["packages"]["compose"]
        text = (REPO_ROOT / cfg["spec"]).read_text(encoding="utf-8")
        parts = cfg["verify_modules"]
        self.assertIsNone(problem(text, "safe", parts))
        for i in range(len(parts)):
            self.assertIsNotNone(problem(text, "safe", parts[:i] + parts[i + 1:]))

    # 31. V1: Recorded bounded Java (Apalache) fallback verdicts when Veil gives no verdict.
    def test_31_bounded_fallback_verdicts(self):
        import hashlib
        sys.path.insert(0, str(REPO_ROOT / "scripts"))
        try:
            import coverage as cov_mod  # noqa: E402
            import quint_search as qs_mod  # noqa: E402
        finally:
            sys.path.pop(0)

        def make_no_verdict_rq(sub: Path, name: str = "fake_rq_nv.sh") -> Path:
            p = sub / name
            p.write_text(
                f'#!/bin/sh\n'
                f'if [ "$1" = "verify" ]; then\n'
                f'  echo "no verdict: stubbed veil recursion limit" >&2\n'
                f'  exit 3\n'
                f'fi\n'
                f'exec "{REPO_ROOT / "bin" / "raven-quint"}" "$@"\n',
                encoding="utf-8",
            )
            p.chmod(0o755)
            return p

        def make_violated_rq(sub: Path, name: str = "fake_rq_viol.sh") -> Path:
            p = sub / name
            p.write_text(
                f'#!/bin/sh\n'
                f'if [ "$1" = "verify" ]; then\n'
                f'  echo "violated safe: veil, 3 states"\n'
                f'  exit 1\n'
                f'fi\n'
                f'exec "{REPO_ROOT / "bin" / "raven-quint"}" "$@"\n',
                encoding="utf-8",
            )
            p.chmod(0o755)
            return p

        def compute_native_key(
            proj: Path,
            fake_rq: Path,
            *,
            module: str = "qmini_spec",
            invariant: str = "safe",
            init: str | None = None,
            vopts: list[str] | None = None,
            limit: int = 180,
        ) -> str:
            spec = (proj / "specs" / "qmini_spec.qnt").resolve()
            files, missing = cov_mod.collect_quint_files(spec.parent, spec.name)
            self.assertEqual(missing, [])
            closure = [(spec.parent / rel, h) for rel, h in files]
            cmd = [str(fake_rq), str(spec), "verify", "--main", module, "--invariant", invariant]
            if init:
                cmd.extend(["--init", init])
            if vopts:
                cmd.extend(vopts)
            old_env = os.environ.get("RAVEN_TOOL_RAVEN_QUINT")
            os.environ["RAVEN_TOOL_RAVEN_QUINT"] = str(fake_rq)
            try:
                key, _ = qs_mod.identity(REPO_ROOT, closure, cmd, limit)
            finally:
                if old_env is None:
                    os.environ.pop("RAVEN_TOOL_RAVEN_QUINT", None)
                else:
                    os.environ["RAVEN_TOOL_RAVEN_QUINT"] = old_env
            return key

        def write_native_no_verdict(ev_dir: Path, key: str) -> Path:
            qdir = ev_dir / "quint"
            qdir.mkdir(parents=True, exist_ok=True)
            nlog = qdir / f"{key}-1.log"
            nlog.write_text(
                json.dumps([3, "", "no verdict: stubbed veil recursion limit\n", None, ""]),
                encoding="utf-8",
            )
            nrec = {
                "hash": key,
                "result": "no verdict",
                "log": str(nlog.resolve()),
                "log_hash": hashlib.sha256(nlog.read_bytes()).hexdigest(),
                "elapsed": 0.01,
            }
            (qdir / f"{key}.json").write_text(json.dumps(nrec), encoding="utf-8")
            return nlog

        def write_java_log(ev_dir: Path, name: str, content: str) -> tuple[Path, str]:
            ev_dir.mkdir(parents=True, exist_ok=True)
            p = ev_dir / name
            p.write_text(content, encoding="utf-8")
            return p.resolve(), hashlib.sha256(p.read_bytes()).hexdigest()

        def write_bounded(
            ev_dir: Path,
            key: str,
            java_log: Path,
            java_hash: str,
            **overrides,
        ) -> Path:
            rec = {
                "native_key": key,
                "package": "qmini",
                "module": "qmini_spec",
                "invariant": "safe",
                "initializer": None,
                "depth": 4,
                "options": [],
                "result": "passed",
                "engine": "apalache",
                "date": "2026-12-30T10:00:00Z",
                "log": str(java_log),
                "log_hash": java_hash,
            }
            rec.update(overrides)
            return qs_mod.write_bounded_record(ev_dir, key, rec)

        ok_java_text = (
            "# APALACHE version: 0.62.4\n"
            "The outcome is: NoError\n"
            "[ok] No violation found (42ms).\n"
        )
        expected_cmd = 'python3 -B scripts/bounded_fallback.py qmini qmini_spec safe --reason "Veil no verdict"'

        # 31a. Accepted record (both cached and --no-cache cold run)
        with self.subTest(case="accepted_record"):
            sub = self.tmp / "v1_accepted"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = make_no_verdict_rq(sub)
            ev_dir = sub / "evidence"
            key = compute_native_key(proj, fake_rq)
            write_native_no_verdict(ev_dir, key)
            jlog, jhash = write_java_log(ev_dir, "java_ok.log", ok_java_text)
            write_bounded(ev_dir, key, jlog, jhash)

            for label, cold_flag in (("cached", False), ("cold", True)):
                cc_dir = sub / f"cc_{label}"
                rc, out, rep = run_cov(
                    proj,
                    sub / f"work_{label}",
                    no_cache=cold_flag,
                    cache_file=sub / "mut_cache.json",
                    check_cache_dir=cc_dir,
                    env_overrides={
                        "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                        "KONBU_EVIDENCE_DIR": str(ev_dir),
                    },
                )
                self.assertEqual(rc, 0, f"accepted bounded record ({label}) failed:\n{out}")
                self.assertTrue(rep.get("passed"))
                self.assertTrue(rep.get("has_bounded_verdicts"))
                qchk = rep["checks"]["quint_models"][0]
                self.assertEqual(qchk["engine"], "apalache")
                self.assertEqual(qchk["scope"], "up to 4 steps")
                self.assertNotEqual(qchk["scope"], "all reachable states")
                self.assertEqual(qchk["native_status"], "no verdict")
                self.assertEqual(qchk["veil_verdict"], "Veil: no verdict")
                self.assertTrue(qchk["bounded_fallback"])
                self.assertFalse(qchk["cold"])
                self.assertEqual(qchk["ran_at"], "2026-12-30T10:00:00Z")
                qpkg = rep["packages"]["quint"]["qmini"]
                self.assertEqual(qpkg["engine"], "apalache")
                self.assertEqual(qpkg["scope"], "up to 4 steps")
                bchecks = rep["checks"]["bounded_checks"]
                self.assertEqual(len(bchecks), 1)
                self.assertEqual(bchecks[0]["veil"], "Veil: no verdict")
                self.assertEqual(bchecks[0]["scope"], "up to 4 steps")
                self.assertEqual(bchecks[0]["date"], "2026-12-30T10:00:00Z")
                self.assertFalse(bchecks[0]["cold"])
                self.assertIn("Veil: no verdict", out)
                self.assertIn("up to 4 steps", out)
                self.assertIn("engine=apalache", out)
                self.assertIn("Accepted bounded checks (Veil: no verdict):", out)
                self.assertNotIn("scope=all", out)
                self.assertNotIn("[veil reused=", out)
                # Bounded fallback must never be stored in CheckCacheStore as a Veil pass.
                if (cc_dir / "store.json").is_file():
                    entries = json.loads((cc_dir / "store.json").read_text(encoding="utf-8")).get("entries", {})
                    self.assertNotIn(qchk["cache_key"], entries)

        # 31b. No record
        with self.subTest(case="no_record"):
            sub = self.tmp / "v1_no_record"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = make_no_verdict_rq(sub)
            ev_dir = sub / "evidence"
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(ev_dir),
                },
            )
            self.assertNotEqual(rc, 0, f"expected failure with no bounded record:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("no bounded fallback record", failures)
            self.assertIn(expected_cmd, failures)

        # 31c. Other invariant
        with self.subTest(case="other_invariant"):
            sub = self.tmp / "v1_other_inv"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = make_no_verdict_rq(sub)
            ev_dir = sub / "evidence"
            key = compute_native_key(proj, fake_rq)
            write_native_no_verdict(ev_dir, key)
            jlog, jhash = write_java_log(ev_dir, "java_ok.log", ok_java_text)
            write_bounded(ev_dir, key, jlog, jhash, invariant="bounded")
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(ev_dir),
                },
            )
            self.assertNotEqual(rc, 0, f"expected failure on mismatched invariant:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("mismatched invariant", failures)
            self.assertIn(expected_cmd, failures)

        # 31d. Other initializer
        with self.subTest(case="other_initializer"):
            sub = self.tmp / "v1_other_init"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = make_no_verdict_rq(sub)
            ev_dir = sub / "evidence"
            key = compute_native_key(proj, fake_rq)
            write_native_no_verdict(ev_dir, key)
            jlog, jhash = write_java_log(ev_dir, "java_ok.log", ok_java_text)
            write_bounded(ev_dir, key, jlog, jhash, initializer="init_other")
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(ev_dir),
                },
            )
            self.assertNotEqual(rc, 0, f"expected failure on mismatched initializer:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("mismatched initializer", failures)
            self.assertIn(expected_cmd, failures)

        # 31e. Smaller depth
        with self.subTest(case="smaller_depth"):
            sub = self.tmp / "v1_smaller_depth"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = make_no_verdict_rq(sub)
            ev_dir = sub / "evidence"
            key = compute_native_key(proj, fake_rq)
            write_native_no_verdict(ev_dir, key)
            jlog, jhash = write_java_log(ev_dir, "java_ok.log", ok_java_text)
            write_bounded(ev_dir, key, jlog, jhash, depth=3)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(ev_dir),
                },
            )
            self.assertNotEqual(rc, 0, f"expected failure on smaller depth:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("shorter than required depth 4", failures)
            self.assertIn(expected_cmd, failures)

        # 31f. Changed model
        with self.subTest(case="changed_model"):
            sub = self.tmp / "v1_changed_model"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = make_no_verdict_rq(sub)
            ev_dir = sub / "evidence"
            old_key = compute_native_key(proj, fake_rq)
            write_native_no_verdict(ev_dir, old_key)
            jlog, jhash = write_java_log(ev_dir, "java_ok.log", ok_java_text)
            write_bounded(ev_dir, old_key, jlog, jhash)
            # Mutate the Quint model after recording bounded verdict
            sp = proj / "specs" / "qmini_spec.qnt"
            sp.write_text(sp.read_text(encoding="utf-8") + "\n// changed model\n", encoding="utf-8")
            regen_quint_codegen(proj)
            new_key = compute_native_key(proj, fake_rq)
            self.assertNotEqual(old_key, new_key)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(ev_dir),
                },
            )
            self.assertNotEqual(rc, 0, f"expected failure after model change:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("no bounded fallback record", failures)
            self.assertIn(expected_cmd, failures)

        # 31g. Damaged Java log (hash mismatch)
        with self.subTest(case="damaged_java_log"):
            sub = self.tmp / "v1_damaged_java"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = make_no_verdict_rq(sub)
            ev_dir = sub / "evidence"
            key = compute_native_key(proj, fake_rq)
            write_native_no_verdict(ev_dir, key)
            jlog, jhash = write_java_log(ev_dir, "java_ok.log", ok_java_text)
            write_bounded(ev_dir, key, jlog, jhash)
            jlog.write_text("tampered java log\n", encoding="utf-8")
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(ev_dir),
                },
            )
            self.assertNotEqual(rc, 0, f"expected failure on damaged Java log:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("Java bounded log is damaged", failures)
            self.assertIn(expected_cmd, failures)

        # 31h. Damaged native log (hash mismatch)
        with self.subTest(case="damaged_native_log"):
            sub = self.tmp / "v1_damaged_native"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = make_no_verdict_rq(sub)
            ev_dir = sub / "evidence"
            key = compute_native_key(proj, fake_rq)
            nlog = write_native_no_verdict(ev_dir, key)
            jlog, jhash = write_java_log(ev_dir, "java_ok.log", ok_java_text)
            write_bounded(ev_dir, key, jlog, jhash)
            nlog.write_text("tampered native log\n", encoding="utf-8")
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(ev_dir),
                },
            )
            self.assertNotEqual(rc, 0, f"expected failure on damaged native log:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("native log is damaged", failures)
            self.assertIn(expected_cmd, failures)

        # 31i. Java log with a violation
        with self.subTest(case="java_log_with_violation"):
            sub = self.tmp / "v1_java_violation"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = make_no_verdict_rq(sub)
            ev_dir = sub / "evidence"
            key = compute_native_key(proj, fake_rq)
            write_native_no_verdict(ev_dir, key)
            viol_text = (
                "# APALACHE version: 0.62.4\n"
                "[violation] Found an issue (120ms).\n"
                "  ❌ safe\n"
                "The outcome is: Error\n"
                "error: found a counterexample\n"
            )
            jlog, jhash = write_java_log(ev_dir, "java_viol.log", viol_text)
            write_bounded(ev_dir, key, jlog, jhash)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(ev_dir),
                },
            )
            self.assertNotEqual(rc, 0, f"expected failure on Java violation log:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("reports a violation", failures)

        # 31k. Mismatched options and --init in suggested command
        with self.subTest(case="mismatched_options_and_init_cmd"):
            sub = self.tmp / "v1_mismatched_opts"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            mp = proj / "coverage" / "map.json"
            data = json.loads(mp.read_text(encoding="utf-8"))
            data["packages"]["qmini"]["verify_modules"] = [
                {"module": "qmini_spec", "init": "init", "options": ["--cinit=init"]},
            ]
            mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
            fake_rq = make_no_verdict_rq(sub)
            ev_dir = sub / "evidence"
            key = compute_native_key(proj, fake_rq, init="init", vopts=["--cinit=init"])
            write_native_no_verdict(ev_dir, key)
            jlog, jhash = write_java_log(ev_dir, "java_ok.log", ok_java_text)
            write_bounded(ev_dir, key, jlog, jhash, initializer="init", options=[])
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(ev_dir),
                },
            )
            self.assertNotEqual(rc, 0, f"expected failure on mismatched options:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("mismatched options", failures)
            self.assertIn(
                'python3 -B scripts/bounded_fallback.py qmini qmini_spec safe --init init --reason "Veil no verdict"',
                failures,
            )

        # 31l. Native violation with a passing bounded record must still fail
        with self.subTest(case="native_violation_with_passing_record"):
            sub = self.tmp / "v1_native_violation"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_rq = make_violated_rq(sub)
            ev_dir = sub / "evidence"
            key = compute_native_key(proj, fake_rq)
            jlog, jhash = write_java_log(ev_dir, "java_ok.log", ok_java_text)
            write_bounded(ev_dir, key, jlog, jhash)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(ev_dir),
                },
            )
            self.assertNotEqual(rc, 0, f"native violation must fail even with passing bounded record:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("Quint invariant violated", failures)
            self.assertEqual(rep.get("checks", {}).get("bounded_checks", []), [])

    # 32. V1: Quint mutant not refuted by simulator with Veil no verdict -> not_decided (not killed);
    #     threshold decides, while a tool crash stays an error.
    def test_32_quint_mutant_no_verdict_not_decided(self):
        real_quint = shutil.which("quint")
        self.assertIsNotNone(real_quint)

        # 32a. One non-refuted bump mutant gets Veil no verdict -> reported as not_decided (never killed),
        #      no tool error; existing mutant threshold decides (4/5 = 80% passes 80% threshold, fails 90%).
        with self.subTest(case="not_decided_threshold_decides"):
            sub = self.tmp / "v1_mut_nd_pass"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            marker_file = sub / "chosen_mut.txt"
            fake_q = sub / "fake_q_one_hold.sh"
            fake_q.write_text(
                f'#!/bin/sh\n'
                f'for a in "$@"; do\n'
                f'  case "$a" in\n'
                f'    */mut/*)\n'
                f'      mut_dir=$(echo "$a" | sed "s|/specs/.*||")\n'
                f'      if [ ! -f "{marker_file}" ] && grep -q "s.count = 0" "$mut_dir/core/qmini/qmini.odin"; then\n'
                f'        echo "$mut_dir" > "{marker_file}"\n'
                f'      fi\n'
                f'      if [ -f "{marker_file}" ] && [ "$mut_dir" = "$(cat "{marker_file}")" ]; then exit 0; fi\n'
                f'      ;;\n'
                f'  esac\n'
                f'done\n'
                f'exec "{real_quint}" "$@"\n',
                encoding="utf-8",
            )
            fake_q.chmod(0o755)
            fake_rq = sub / "fake_rq_mut_nv.sh"
            fake_rq.write_text(
                f'#!/bin/sh\n'
                f'case "$2" in\n'
                f'  */mut/*) echo "no verdict: veil recursion limit" >&2; exit 3 ;;\n'
                f'  *) exec "{REPO_ROOT / "bin" / "raven-quint"}" "$@" ;;\n'
                f'esac\n',
                encoding="utf-8",
            )
            fake_rq.chmod(0o755)
            # With default 80% threshold, 4/5 killed (80%) + 1 not_decided passes with no tool error.
            rc_ok, out_ok, rep_ok = run_cov(
                proj,
                sub / "work_80",
                extra_args=["--quint-bin", str(fake_q)],
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(sub / "evidence"),
                },
            )
            self.assertEqual(rc_ok, 0, f"4/5 killed + 1 not_decided should pass 80% threshold:\n{out_ok}")
            self.assertTrue(rep_ok.get("passed"))
            self.assertEqual(rep_ok.get("counts", {}).get("mutants_not_decided"), 1)
            self.assertEqual(rep_ok.get("counts", {}).get("mutants_killed"), 4)
            self.assertEqual(rep_ok.get("counts", {}).get("mutants_counted"), 5)
            self.assertIn("not_decided=1", out_ok)
            all_muts = [m for mlist in rep_ok.get("mutants", {}).values() for m in mlist]
            nd_muts = [m for m in all_muts if m.get("status") == "not_decided"]
            self.assertEqual(len(nd_muts), 1)
            self.assertFalse(nd_muts[0].get("functional_killed"))

            # With 90% threshold in the fixture, the same 4/5 (80%) + 1 not_decided fails on mutants_killed_pct,
            # proving not_decided is never counted as killed and the threshold decides.
            tp = proj / "coverage" / "thresholds.json"
            th = json.loads(tp.read_text(encoding="utf-8"))
            th["mutants_killed_pct"] = 90.0
            tp.write_text(json.dumps(th, indent=2), encoding="utf-8")
            marker_file.unlink(missing_ok=True)
            rc_fail, out_fail, rep_fail = run_cov(
                proj,
                sub / "work_90",
                extra_args=["--quint-bin", str(fake_q)],
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(sub / "evidence"),
                },
            )
            self.assertNotEqual(rc_fail, 0, f"80% killed must fail 90% threshold:\n{out_fail}")
            failures = "\n".join(rep_fail.get("failures", []))
            self.assertNotIn("mutant evaluation tool error", failures)
            self.assertIn("mutants_killed_pct", failures)
            self.assertEqual(rep_fail.get("counts", {}).get("mutants_not_decided"), 1)
            self.assertEqual(rep_fail.get("counts", {}).get("mutants_killed"), 4)

        # 32b. All mutants get Veil no verdict -> 0 kills, fails on threshold (never tool error)
        with self.subTest(case="all_not_decided_fails_threshold"):
            sub = self.tmp / "v1_mut_nd_fail"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_q = sub / "fake_q_all_hold.sh"
            fake_q.write_text(
                f'#!/bin/sh\n'
                f'for a in "$@"; do case "$a" in */mut/*) exit 0 ;; esac; done\n'
                f'exec "{real_quint}" "$@"\n',
                encoding="utf-8",
            )
            fake_q.chmod(0o755)
            fake_rq = sub / "fake_rq_mut_nv.sh"
            fake_rq.write_text(
                f'#!/bin/sh\n'
                f'case "$2" in\n'
                f'  */mut/*) echo "no verdict: veil recursion limit" >&2; exit 3 ;;\n'
                f'  *) exec "{REPO_ROOT / "bin" / "raven-quint"}" "$@" ;;\n'
                f'esac\n',
                encoding="utf-8",
            )
            fake_rq.chmod(0o755)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                extra_args=["--quint-bin", str(fake_q)],
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(sub / "evidence"),
                },
            )
            self.assertNotEqual(rc, 0, f"all not_decided mutants must fail threshold:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertNotIn("mutant evaluation tool error", failures)
            self.assertEqual(rep.get("counts", {}).get("mutants_killed"), 0)
            self.assertGreater(rep.get("counts", {}).get("mutants_not_decided", 0), 0)
            self.assertIn("procedure has no killed mutant", failures)
            self.assertIn("mutants_killed_pct", failures)

        # 32c. Veil crash (SIGKILL) on a mutant stays an error, never not_decided
        with self.subTest(case="veil_crash_stays_error"):
            sub = self.tmp / "v1_mut_crash"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_q = sub / "fake_q_all_hold.sh"
            fake_q.write_text(
                f'#!/bin/sh\n'
                f'for a in "$@"; do case "$a" in */mut/*) exit 0 ;; esac; done\n'
                f'exec "{real_quint}" "$@"\n',
                encoding="utf-8",
            )
            fake_q.chmod(0o755)
            fake_rq = sub / "fake_rq_crash.sh"
            fake_rq.write_text(
                f'#!/bin/sh\n'
                f'case "$2" in\n'
                f'  */mut/*) kill -9 $$ ;;\n'
                f'  *) exec "{REPO_ROOT / "bin" / "raven-quint"}" "$@" ;;\n'
                f'esac\n',
                encoding="utf-8",
            )
            fake_rq.chmod(0o755)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                extra_args=["--quint-bin", str(fake_q)],
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_RAVEN_QUINT": str(fake_rq),
                    "KONBU_EVIDENCE_DIR": str(sub / "evidence"),
                },
            )
            self.assertNotEqual(rc, 0, f"Veil SIGKILL on mutant must fail coverage:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("mutant evaluation tool error", failures)
            self.assertEqual(rep.get("counts", {}).get("mutants_not_decided", 0), 0)
            self.assertEqual(rep.get("counts", {}).get("mutants_killed", 0), 0)

        # 32d. Default production path (quint_bin == 'quint', real bin/raven-quint refute):
        #      RAVEN_TOOL_QUINT SIGKILL during quint run stays an error (0 not_decided, not cached, fails coverage).
        with self.subTest(case="default_path_quint_run_sigkill_stays_error"):
            sub = self.tmp / "v1_mut_default_run_kill"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_quint = sub / "fake_quint_kill_run.sh"
            fake_quint.write_text(
                f'#!/bin/sh\n'
                f'if [ "$1" = "run" ]; then\n'
                f'  case "$2" in\n'
                f'    */mut/*) kill -9 $$ ;;\n'
                f'  esac\n'
                f'fi\n'
                f'exec "{real_quint}" "$@"\n',
                encoding="utf-8",
            )
            fake_quint.chmod(0o755)
            mut_cache = sub / "mut_cache.json"
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                cache_file=mut_cache,
                env_overrides={
                    "RAVEN_TOOL_QUINT": str(fake_quint),
                    "KONBU_EVIDENCE_DIR": str(sub / "evidence"),
                },
            )
            self.assertNotEqual(rc, 0, f"child quint run SIGKILL on default path must fail coverage:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("mutant evaluation tool error", failures)
            self.assertEqual(rep.get("counts", {}).get("mutants_not_decided", 0), 0)
            self.assertEqual(rep.get("counts", {}).get("mutants_killed", 0), 0)
            if mut_cache.is_file():
                cached_entries = json.loads(mut_cache.read_text(encoding="utf-8")).get("entries", {})
                self.assertEqual(cached_entries, {}, f"crashed mutant must not be cached: {cached_entries}")

        # 32e. Default production path (quint_bin == 'quint', real bin/raven-quint refute):
        #      RAVEN_TOOL_QUINT SIGKILL during quint compile after simulator non-refutation stays an error.
        with self.subTest(case="default_path_quint_compile_sigkill_stays_error"):
            sub = self.tmp / "v1_mut_default_compile_kill"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            fake_quint = sub / "fake_quint_kill_compile.sh"
            fake_quint.write_text(
                f'#!/bin/sh\n'
                f'if [ "$1" = "run" ]; then\n'
                f'  case "$2" in\n'
                f'    */mut/*)\n'
                f'      out_file=""\n'
                f'      prev=""\n'
                f'      for a in "$@"; do\n'
                f'        if [ "$prev" = "--out" ]; then out_file="$a"; break; fi\n'
                f'        prev="$a"\n'
                f'      done\n'
                f'      if [ -n "$out_file" ]; then printf \'{{"status":"ok","errors":[]}}\\n\' > "$out_file"; fi\n'
                f'      exit 0\n'
                f'      ;;\n'
                f'  esac\n'
                f'fi\n'
                f'if [ "$1" = "compile" ]; then\n'
                f'  case "$2" in\n'
                f'    */mut/*) kill -9 $$ ;;\n'
                f'  esac\n'
                f'fi\n'
                f'exec "{real_quint}" "$@"\n',
                encoding="utf-8",
            )
            fake_quint.chmod(0o755)
            mut_cache = sub / "mut_cache.json"
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                cache_file=mut_cache,
                env_overrides={
                    "RAVEN_TOOL_QUINT": str(fake_quint),
                    "KONBU_EVIDENCE_DIR": str(sub / "evidence"),
                },
            )
            self.assertNotEqual(rc, 0, f"child quint compile SIGKILL on default path must fail coverage:\n{out}")
            failures = "\n".join(rep.get("failures", []))
            self.assertIn("mutant evaluation tool error", failures)
            self.assertEqual(rep.get("counts", {}).get("mutants_not_decided", 0), 0)
            self.assertEqual(rep.get("counts", {}).get("mutants_killed", 0), 0)
            if mut_cache.is_file():
                cached_entries = json.loads(mut_cache.read_text(encoding="utf-8")).get("entries", {})
                self.assertEqual(cached_entries, {}, f"crashed mutant must not be cached: {cached_entries}")

        # 32f. Default production path (quint_bin == 'quint', real bin/raven-quint refute):
        #      genuine Veil no verdict after simulator non-refutation classifies as not_decided (4/5 killed passes 80%).
        with self.subTest(case="default_path_veil_no_verdict_after_sim_not_decided"):
            sub = self.tmp / "v1_mut_default_veil_nv"
            sub.mkdir()
            proj = make_fixture("quint", sub)
            marker_file = sub / "chosen_mut.txt"
            fake_quint = sub / "fake_quint_veil_nv.sh"
            fake_quint.write_text(
                f'#!/bin/sh\n'
                f'case "$2" in\n'
                f'  */mut/*)\n'
                f'    mut_id=$(echo "$2" | sed \'s|.*/mut/\\([^/]*\\)/.*|\\1|\')\n'
                f'    if [ "$1" = "run" ]; then\n'
                f'      if [ ! -f "{marker_file}" ] && grep -q "count: 0" "$(dirname "$2")/extracted/qmini.qnt"; then\n'
                f'        echo "$mut_id" > "{marker_file}"\n'
                f'      fi\n'
                f'      if [ -f "{marker_file}" ] && [ "$mut_id" = "$(cat "{marker_file}")" ]; then\n'
                f'        out_file=""\n'
                f'        prev=""\n'
                f'        for a in "$@"; do\n'
                f'          if [ "$prev" = "--out" ]; then out_file="$a"; break; fi\n'
                f'          prev="$a"\n'
                f'        done\n'
                f'        if [ -n "$out_file" ]; then printf \'{{"status":"ok","errors":[]}}\\n\' > "$out_file"; fi\n'
                f'        exit 0\n'
                f'      fi\n'
                f'    fi\n'
                f'    if [ "$1" = "verify" ] && [ -f "{marker_file}" ] && [ "$mut_id" = "$(cat "{marker_file}")" ]; then\n'
                f'      out_file=""\n'
                f'      prev=""\n'
                f'      for a in "$@"; do\n'
                f'        if [ "$prev" = "--out" ]; then out_file="$a"; break; fi\n'
                f'        prev="$a"\n'
                f'      done\n'
                f'      if [ -n "$out_file" ]; then\n'
                f'        printf \'{{"status":"error","errors":[{{"explanation":"Veil could not build a model checker for the spec: maximum recursion depth has been reached"}}]}}\\n\' > "$out_file"\n'
                f'      fi\n'
                f'      exit 1\n'
                f'    fi\n'
                f'    ;;\n'
                f'esac\n'
                f'exec "{real_quint}" "$@"\n',
                encoding="utf-8",
            )
            fake_quint.chmod(0o755)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_QUINT": str(fake_quint),
                    "KONBU_EVIDENCE_DIR": str(sub / "evidence"),
                },
            )
            self.assertEqual(rc, 0, f"default path 4/5 killed + 1 genuine Veil not_decided should pass 80%:\n{out}")
            self.assertTrue(rep.get("passed"))
            self.assertEqual(rep.get("counts", {}).get("mutants_not_decided"), 1)
            self.assertEqual(rep.get("counts", {}).get("mutants_killed"), 4)
            self.assertEqual(rep.get("counts", {}).get("mutants_counted"), 5)
            all_muts = [m for mlist in rep.get("mutants", {}).values() for m in mlist]
            nd_muts = [m for m in all_muts if m.get("status") == "not_decided"]
            self.assertEqual(len(nd_muts), 1)
            self.assertFalse(nd_muts[0].get("functional_killed"))

    # 33. Quint mutant with distinct verify_modules falls through from simulation-module
    #     refute Veil no-verdict to verify_modules Veil checks, returning not_decided only
    #     when verify_modules itself gives Veil no verdict.
    def test_33_quint_mutant_verify_modules_fallback(self):
        real_quint = shutil.which("quint")
        self.assertIsNotNone(real_quint)

        qmini_check_mod = """
module qmini_check_spec {
  import qmini as m from "./extracted/qmini"

  type CheckAction =
    | CInit
    | CBump
    | CReset

  pure val Z: m::State = { count: 0 }

  var st: m::State
  var prev: m::State
  var last: CheckAction
  var ret_val: int
  var faulted: bool

  action init = all {
    st' = Z,
    prev' = Z,
    last' = CInit,
    ret_val' = 0,
    faulted' = false,
  }

  action do_bump = {
    val r = m::bump(st)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = CBump,
      ret_val' = r.ret,
      faulted' = (faulted or r.fault),
    }
  }

  action do_reset = {
    val r = m::reset(st)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = CReset,
      ret_val' = r.ret,
      faulted' = (faulted or r.fault),
    }
  }

  action step = any { do_bump, do_reset }

  val safe = and {
    not(faulted),
    st.count >= 0 and st.count <= 10,
    match last {
      | CInit => st.count == 0
      | CBump =>
          if (prev.count < 10) (st.count == prev.count + 1 and ret_val == st.count)
          else (st.count == 10 and ret_val == 10)
      | CReset => st.count == 0 and ret_val == 0
    },
  }
}
"""

        def setup_proj(sub: Path) -> Path:
            proj = make_fixture("quint", sub)
            sp = proj / "specs" / "qmini_spec.qnt"
            sp.write_text(sp.read_text(encoding="utf-8") + "\n" + qmini_check_mod, encoding="utf-8")
            regen_quint_codegen(proj)
            mp = proj / "coverage" / "map.json"
            data = json.loads(mp.read_text(encoding="utf-8"))
            data["packages"]["qmini"]["verify_modules"] = [{"module": "qmini_check_spec"}]
            mp.write_text(json.dumps(data, indent=2), encoding="utf-8")
            return proj

        def make_fake_quint(sub: Path, marker_file: Path, *, fail_check_mod: bool) -> Path:
            fake_quint = sub / ("fake_quint_both_nv.sh" if fail_check_mod else "fake_quint_sim_nv.sh")
            check_branch = (
                'if grep -q "import qmini_spec " "$2" || grep -q "import qmini_check_spec " "$2"; then'
                if fail_check_mod
                else 'if grep -q "import qmini_spec " "$2"; then'
            )
            fake_quint.write_text(
                f'#!/bin/sh\n'
                f'case "$2" in\n'
                f'  */mut/*)\n'
                f'    mut_id=$(echo "$2" | sed \'s|.*/mut/\\([^/]*\\)/.*|\\1|\')\n'
                f'    out_file=""\n'
                f'    prev=""\n'
                f'    for a in "$@"; do\n'
                f'      if [ "$prev" = "--out" ]; then out_file="$a"; fi\n'
                f'      prev="$a"\n'
                f'    done\n'
                f'    if [ "$1" = "run" ]; then\n'
                f'      if [ ! -f "{marker_file}" ] && grep -q "count: 0" "$(dirname "$2")/extracted/qmini.qnt"; then\n'
                f'        echo "$mut_id" > "{marker_file}"\n'
                f'      fi\n'
                f'      if [ -f "{marker_file}" ] && [ "$mut_id" = "$(cat "{marker_file}")" ]; then\n'
                f'        if [ -n "$out_file" ]; then printf \'{{"status":"ok","errors":[]}}\\n\' > "$out_file"; fi\n'
                f'        exit 0\n'
                f'      fi\n'
                f'    fi\n'
                f'    if [ "$1" = "verify" ] && [ -f "{marker_file}" ] && [ "$mut_id" = "$(cat "{marker_file}")" ]; then\n'
                f'      {check_branch}\n'
                f'        if [ -n "$out_file" ]; then\n'
                f'          printf \'{{"status":"error","errors":[{{"explanation":"Veil could not build a model checker for the spec: maximum recursion depth has been reached"}}]}}\\n\' > "$out_file"\n'
                f'        fi\n'
                f'        exit 1\n'
                f'      fi\n'
                f'    fi\n'
                f'    ;;\n'
                f'esac\n'
                f'exec "{real_quint}" "$@"\n',
                encoding="utf-8",
            )
            fake_quint.chmod(0o755)
            return fake_quint

        # 33a. Simulator misses mutant and Veil hits maxRecDepth on qmini_spec,
        #      but verify_modules (qmini_check_spec) runs real Veil and kills it cleanly.
        with self.subTest(case="verify_modules_decides_mutant"):
            sub = self.tmp / "v1_mut_vm_kill"
            sub.mkdir()
            proj = setup_proj(sub)
            marker_file = sub / "chosen_mut.txt"
            fake_quint = make_fake_quint(sub, marker_file, fail_check_mod=False)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_QUINT": str(fake_quint),
                    "KONBU_EVIDENCE_DIR": str(sub / "evidence"),
                },
            )
            self.assertEqual(rc, 0, f"verify_modules should decide mutant cleanly:\n{out}")
            self.assertTrue(rep.get("passed"))
            self.assertEqual(rep.get("counts", {}).get("mutants_not_decided"), 0)
            self.assertEqual(rep.get("counts", {}).get("mutants_killed"), 5)
            self.assertEqual(rep.get("counts", {}).get("mutants_counted"), 5)
            all_muts = [m for mlist in rep.get("mutants", {}).values() for m in mlist]
            self.assertTrue(
                any("qmini_check_spec.safe" in m.get("detail", "") for m in all_muts),
                f"expected at least one mutant decided by qmini_check_spec.safe: {all_muts}",
            )

        # 33b. When verify_modules itself also hits Veil no verdict, mutant is still not_decided.
        with self.subTest(case="verify_modules_no_verdict_returns_not_decided"):
            sub = self.tmp / "v1_mut_vm_nv"
            sub.mkdir()
            proj = setup_proj(sub)
            marker_file = sub / "chosen_mut.txt"
            fake_quint = make_fake_quint(sub, marker_file, fail_check_mod=True)
            rc, out, rep = run_cov(
                proj,
                sub / "work",
                isolate_cache=True,
                env_overrides={
                    "RAVEN_TOOL_QUINT": str(fake_quint),
                    "KONBU_EVIDENCE_DIR": str(sub / "evidence"),
                },
            )
            self.assertEqual(rc, 0, f"4/5 killed + 1 verify_modules not_decided should pass 80%:\n{out}")
            self.assertEqual(rep.get("counts", {}).get("mutants_not_decided"), 1)
            self.assertEqual(rep.get("counts", {}).get("mutants_killed"), 4)
            all_muts = [m for mlist in rep.get("mutants", {}).values() for m in mlist]
            nd_muts = [m for m in all_muts if m.get("status") == "not_decided"]
            self.assertEqual(len(nd_muts), 1)
            self.assertIn("qmini_check_spec.safe", nd_muts[0].get("detail", ""))

    # 34. Changing packages.<pkg>.module invalidates probe_cache.json and mutant_cache.json.
    def test_34_probe_and_mutant_cache_module_invalidation(self):
        sub = self.tmp / "probe_mod_inv"
        sub.mkdir()
        proj = make_fixture("quint", sub)
        sp = proj / "specs" / "qmini_spec.qnt"
        sp.write_text(
            sp.read_text(encoding="utf-8")
            + "\nmodule qmini_noop {\n"
            + '  import qmini as m from "./extracted/qmini"\n'
            + "  var dummy: int\n"
            + "  action init = dummy' = 0\n"
            + "  action step = dummy' = 0\n"
            + "  val safe = true\n"
            + "}\n",
            encoding="utf-8",
        )
        regen_quint_codegen(proj)
        work = sub / "work"
        mut_cache = sub / "mut_cache.json"
        cc_dir = sub / "check_cache"
        # Baseline run populates probe_cache.json and mutant_cache.json for module=qmini_spec.
        rc1, out1, rep1 = run_cov(proj, work, cache_file=mut_cache, check_cache_dir=cc_dir)
        self.assertEqual(rc1, 0, f"baseline probe_cache run failed:\n{out1}")
        self.assertEqual(rep1.get("counts", {}).get("obligations_covered"), 2)
        self.assertTrue((work / "probe_cache.json").is_file())

        # Switch packages.qmini.module to qmini_noop with cache still enabled:
        # neither probe_cache.json nor mutant_cache.json may return stale hits.
        mp = proj / "coverage" / "map.json"
        data = json.loads(mp.read_text(encoding="utf-8"))
        data["packages"]["qmini"]["module"] = "qmini_noop"
        data["packages"]["qmini"]["witnesses"] = []
        mp.write_text(json.dumps(data, indent=2), encoding="utf-8")

        rc2, out2, rep2 = run_cov(proj, work, cache_file=mut_cache, check_cache_dir=cc_dir)
        self.assertNotEqual(rc2, 0, f"switching module to qmini_noop must fail fault probes:\n{out2}")
        self.assertEqual(rep2.get("counts", {}).get("obligations_covered"), 0)
        failures = "\n".join(rep2.get("failures", []))
        self.assertIn("fault probe not caught", failures)
        all_muts = [m for mlist in rep2.get("mutants", {}).values() for m in mlist]
        self.assertGreater(len(all_muts), 0)
        self.assertTrue(
            all(not m.get("cached") for m in all_muts),
            f"mutant_cache.json returned stale hit after module change: {all_muts}",
        )

    # 35. Direct Lean mutant compilation recompiles intermediate proof modules importing the mutated extraction.
    def test_35_lean_mutant_intermediate_module_recompiled(self):
        import coverage as cov_mod

        # 35a. Unit check of topological dependent discovery.
        graph_root = self.tmp / "lean_dep_graph"
        (graph_root / "proofs" / "extracted").mkdir(parents=True)
        (graph_root / "proofs" / "extracted" / "Ext.lean").write_text("def extFn : Nat := 1\n", encoding="utf-8")
        (graph_root / "proofs" / "Mid.lean").write_text(
            "import proofs.extracted.Ext\ndef midFn : Nat := extFn\n", encoding="utf-8"
        )
        (graph_root / "proofs" / "Other.lean").write_text("def otherFn : Nat := 2\n", encoding="utf-8")
        (graph_root / "proofs" / "Proof.lean").write_text(
            "import proofs.Mid\nimport proofs.Other\ndef proofFn : Nat := midFn + otherFn\n", encoding="utf-8"
        )
        order = cov_mod._lean_dependents_in_topo_order(
            graph_root, "proofs/Proof.lean", "proofs/extracted/Ext.lean"
        )
        self.assertEqual(
            order,
            ["proofs/extracted/Ext.lean", "proofs/Mid.lean", "proofs/Proof.lean"],
        )

        # 35b. End-to-end Lean fixture with intermediate helper importing proofs.extracted.Tiny.
        sub = self.tmp / "lean_mid_mut"
        sub.mkdir()
        proj = make_fixture("lean", sub)
        (proj / "proofs" / "TinyMid.lean").write_text(
            "import proofs.extracted.Tiny\n\n"
            "namespace Tiny\n\n"
            "private theorem add_ok_mid {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :\n"
            "    raven_add_u32 a b = .ok (a + b) := by\n"
            "  unfold raven_add_u32; simp [h]\n\n"
            "theorem inc_mid_lemma (x : UInt32) (hx : x.toNat < 1000) :\n"
            "    inc x = .ok (if x < 100 then x + 1 else 100) := by\n"
            "  unfold inc\n"
            "  by_cases h : x < 100\n"
            "  · have h1 : (1 : UInt32).toNat = 1 := by decide\n"
            "    have ha : raven_add_u32 x 1 = .ok (x + 1) := add_ok_mid (by omega)\n"
            "    simp [h, ha]\n"
            "  · simp [h, pure, Except.pure]\n\n"
            "end Tiny\n",
            encoding="utf-8",
        )
        (proj / "proofs" / "TinyUnrelated.lean").write_text(
            "namespace Tiny\ndef unrelatedConst : Nat := 7\nend Tiny\n",
            encoding="utf-8",
        )
        pf = proj / "proofs" / "TinyProofs.lean"
        pf_text = pf.read_text(encoding="utf-8")
        pf_text = "import proofs.TinyMid\nimport proofs.TinyUnrelated\n" + pf_text
        old_inc_spec = (
            "theorem inc_spec (x : UInt32) (hx : x.toNat < 1000) :\n"
            "    inc x = .ok (if x < 100 then x + 1 else 100) := by\n"
            "  unfold inc\n"
            "  by_cases h : x < 100\n"
            "  · have h1 : (1 : UInt32).toNat = 1 := by decide\n"
            "    have ha : raven_add_u32 x 1 = .ok (x + 1) := add_ok (by omega)\n"
            "    simp [h, ha]\n"
            "  · simp [h, pure, Except.pure]"
        )
        new_inc_spec = (
            "theorem inc_spec (x : UInt32) (hx : x.toNat < 1000) :\n"
            "    inc x = .ok (if x < 100 then x + 1 else 100) :=\n"
            "  inc_mid_lemma x hx"
        )
        self.assertIn(old_inc_spec, pf_text)
        pf.write_text(pf_text.replace(old_inc_spec, new_inc_spec), encoding="utf-8")

        rc, out, rep = run_cov(proj, sub / "work", isolate_cache=True)
        self.assertEqual(rc, 0, f"Lean mutant with intermediate proof module failed:\n{out}")
        self.assertTrue(rep.get("passed"))
        inc_muts = [m for m in rep.get("mutants", {}).get("tiny.inc", []) if m.get("status") != "invalid"]
        self.assertGreater(len(inc_muts), 0)
        self.assertTrue(
            all(m.get("status") == "killed" and m.get("functional_killed") for m in inc_muts),
            f"expected all tiny.inc mutants functionally killed via TinyMid.lean: {inc_muts}",
        )


def run_alone(name: str) -> bool:
    start = time.monotonic()
    res = subprocess.run(
        [sys.executable, "-B", __file__, f"CoverageNegativeTests.{name}"],
        env=dict(os.environ, KONBU_NEG_CACHE=name, KONBU_CHECK_WORKERS="1"),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    ok = res.returncode == 0 and "Ran 1 test in" in res.stdout and "skipped" not in res.stdout
    print(f"{name} ... {'ok' if ok else 'FAIL'} {time.monotonic() - start:.1f}s", flush=True)
    if not ok:
        print(res.stdout, flush=True)
    return ok


# Longest tests run first (LPT scheduling) so the 2-worker pool finishes without a long tail.
SLOW_TESTS_FIRST = (
    "test_23_check_reuse_quint_invalidation_and_broken_invariant",
    "test_31_bounded_fallback_verdicts",
    "test_16_safe_without_no_fault",
    "test_34_probe_and_mutant_cache_module_invalidation",
    "test_24_check_reuse_lean_invalidation_and_always_audit",
    "test_08_unreached_action",
    "test_25_check_reuse_damaged_store_and_failures_not_stored",
    "test_32_quint_mutant_no_verdict_not_decided",
    "test_29_le10_compose_witness_provenance",
    "test_33_quint_mutant_verify_modules_fallback",
    "test_10_violated_invariant",
    "test_22_quint_tool_crash_timeout_and_cannot_start",
    "test_26_le2_crashed_and_failed_mutant_checkers",
)


def run_all() -> int:
    names = list(unittest.TestLoader().getTestCaseNames(CoverageNegativeTests))
    rank = {name: i for i, name in enumerate(SLOW_TESTS_FIRST)}
    names.sort(key=lambda n: (rank.get(n, len(SLOW_TESTS_FIRST)), n))
    with ThreadPoolExecutor(WORKERS) as pool:
        results = list(pool.map(run_alone, names))
    print(f"Ran {len(results)} tests, {results.count(False)} failed")
    return 0 if results and all(results) else 1


if __name__ == "__main__":
    if len(sys.argv) > 1:
        unittest.main(verbosity=2)
    sys.exit(run_all())
