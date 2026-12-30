"""Command nodes. Shared state is in .raven/workflow of the main checkout, so a stopped run can resume.

Slices run in parallel lanes. A lane is a copy of the main checkout in ../konbu-lanes/<lane>. Work reaches
the main checkout only through publish, after checks and review passed on the current state of main.
"""
import contextlib, fcntl, filecmp, json, os, shutil, subprocess, sys, time
from pathlib import Path

MAIN = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(MAIN / "scripts"))
from raven_output import output
STATE = output() / "workflow"; STATE.mkdir(parents=True, exist_ok=True)
SLICES = MAIN / "impl-plans/slices.json"
DONE = STATE / "done.json"; LANES = STATE / "lanes.json"
ROOT = MAIN.parent / f"{MAIN.name}-lanes"
MAX_ATTEMPTS = 8
WAIT_LIMIT = 7200
sys.dont_write_bytecode = True
import verification

FINAL_TASKS = {"test", "test:product", "test:coverage-tool", "coverage", "coverage:full"}
FIRST = {"I7-check-reuse"}
SLOW = STATE / "slow.jsonl"     # one line for each stopped try; the watcher reports it
SKIP_NAMES = {".git", "__pycache__", ".DS_Store", ".raven", "_apalache-out", ".mise"}
SKIP_PATHS = {"bin", "vendor/raven", ".riela"}
RESULTS = ("workflow/verify.log", "eval/report.json")
CACHES = ("downloads", "models", "tools")

def load(path, default):
    return json.loads(path.read_text()) if path.exists() else default

def save(path, value):
    temporary = path.with_name(f"{path.name}.{os.getpid()}")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=1))
    temporary.replace(path)

@contextlib.contextmanager
def lock(name):
    with (STATE / f"{name}.lock").open("w") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        yield

def slices():
    return load(SLICES, {"slices": []})["slices"]

def state():
    return load(LANES, {"claims": {}})

# File trees

def files(root):
    found = set()
    for directory, names, leaves in os.walk(root):
        here = Path(directory).relative_to(root)
        links = [n for n in names if (Path(directory) / n).is_symlink()]
        names[:] = [n for n in names if n not in links and n not in SKIP_NAMES and str(here / n) not in SKIP_PATHS]
        found.update(str(here / n) for n in leaves + links
                     if n not in SKIP_NAMES and str(here / n) not in SKIP_PATHS)
    return found

def same(one, two):
    if one.is_symlink() or two.is_symlink():
        return one.is_symlink() and two.is_symlink() and os.readlink(one) == os.readlink(two)
    if not one.exists() or not two.exists():
        return one.exists() == two.exists()
    return (one.stat().st_mode & 0o111) == (two.stat().st_mode & 0o111) and filecmp.cmp(one, two, shallow=False)

def put(source, target):
    if source.exists() or source.is_symlink():
        target.parent.mkdir(parents=True, exist_ok=True)
        temporary = target.with_name(target.name + ".lane-new")
        shutil.copy2(source, temporary, follow_symlinks=False)
        os.replace(temporary, target)
    elif target.exists() or target.is_symlink():
        target.unlink()

def changed(old, new):
    return sorted(p for p in files(old) | files(new) if not same(old / p, new / p))

def copy_results(source, target, names):
    for name in names:
        if (output(source) / name).exists():
            (output(target) / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(output(source) / name, output(target) / name)

def share_caches(source, target):
    # Clones on APFS. Existing files stay; every fetch task checks hashes itself.
    for name in CACHES:
        if (output(source) / name).is_dir():
            subprocess.run(["cp", "-Rcn", f"{output(source)}/{name}", f"{output(target)}/"], capture_output=True)

def lane_paths(lane):
    return ROOT / lane / MAIN.name, ROOT / lane / "base"

def open_lane(lane):
    """Create the lane once. Main is copied without its build output."""
    tree, base = lane_paths(lane)
    if not (tree / "bin/raven").is_file():
        if tree.exists():
            raise SystemExit(f"{tree} is incomplete; inspect and remove it")
        tree.mkdir(parents=True)
        for entry in MAIN.iterdir():
            if entry.name not in (".raven", "_apalache-out", "bin"):
                subprocess.run(["cp", "-Rc", str(entry), str(tree)], check=True)
        subprocess.run(["mise", "run", "builds:prepare"], cwd=tree, check=True, stdout=sys.stderr,
                       env={k: v for k, v in os.environ.items() if k != "RAVEN_OUTPUT_DIR"})
        for path in files(tree):
            put(tree / path, base / path)
    (output(tree) / "workflow").mkdir(exist_ok=True)
    (output(tree) / "workflow/evidence-root").write_text(str(STATE / "evidence"))
    share_caches(MAIN, tree)
    return tree, base

def sync(lane):
    """Merge what main gained since the last sync into the lane. Returns the paths left in conflict."""
    tree, base = lane_paths(lane)
    conflicts = []
    for path in changed(base, MAIN):
        ours, old, theirs = tree / path, base / path, MAIN / path
        if same(ours, old):
            put(theirs, ours)
        elif not same(ours, theirs):
            clean = False
            if all(p.is_file() and not p.is_symlink() for p in (ours, old, theirs)):
                clean = subprocess.run(["git", "merge-file", "-L", "lane", "-L", "base", "-L", "main",
                                        str(ours), str(old), str(theirs)], capture_output=True).returncode
                clean = "marked" if 0 < clean < 128 else clean == 0
            elif ours.is_file() and theirs.is_file():     # both added the file
                empty = STATE / "empty"; empty.write_text("")
                code = subprocess.run(["git", "merge-file", "-L", "lane", "-L", "base", "-L", "main",
                                       str(ours), str(empty), str(theirs)], capture_output=True).returncode
                clean = "marked" if 0 < code < 128 else code == 0
            if clean is not True:
                conflicts.append(path)
            if clean is False:
                note = ours.with_name(ours.name + ".main-version")
                note.parent.mkdir(parents=True, exist_ok=True)
                if theirs.exists():
                    put(theirs, note)
                else:
                    note.write_text("main deleted this file\n")
        put(theirs, old)
    return conflicts

def unresolved(tree, paths):
    left = []
    for path in paths:
        file = tree / path
        if file.with_name(file.name + ".main-version").exists():
            left.append(path)
        elif file.is_file() and any(line.startswith((b"<<<<<<< lane", b">>>>>>> main"))
                                    for line in file.read_bytes().splitlines()):
            left.append(path)
    return left

def share_mutants(tree):
    """Results of mutants that any lane has checked. The keys hash the package, its proofs or model and the tool, so
    an entry is used only where all of them are the same."""
    name = "coverage/mutant_cache.json"; found = {}
    for source in [MAIN, *(lane_paths(l)[0] for l in "abc"), tree]:
        if not source.is_dir():
            continue
        with contextlib.suppress(OSError, ValueError):
            one = json.loads((output(source) / name).read_text())
            if isinstance(one.get("entries"), dict):      # since L8; the format before it is ignored by coverage
                same = one["schema_version"] == found.get("schema_version")
                if same or one["schema_version"] > found.get("schema_version", 0):
                    found = {"schema_version": one["schema_version"], "entries": {**(found["entries"] if same else {}), **one["entries"]}}
    if found:
        (output(tree) / name).parent.mkdir(parents=True, exist_ok=True)
        save(output(tree) / name, found)
    # The same for finished proofs and model checks (I7). Every entry holds all that it depends on, and coverage
    # compares that and the hash of each blob again before it uses one.
    store = output(tree) / "coverage/check_cache"; merged = None
    for source in [MAIN, *(lane_paths(l)[0] for l in "abc"), tree]:
        if not source.is_dir():
            continue
        with contextlib.suppress(OSError, ValueError, KeyError):
            one = json.loads((output(source) / "coverage/check_cache/store.json").read_text())
            if merged is None or merged["schema_version"] == one["schema_version"]:
                merged = {**one, "entries": {**(merged or {}).get("entries", {}), **one["entries"]}}
                if source != tree:
                    (store / "blobs").mkdir(parents=True, exist_ok=True)
                    subprocess.run(["cp", "-Rcn", f"{output(source)}/coverage/check_cache/blobs/.", f"{store}/blobs/"],
                                   capture_output=True)
    if merged:
        save(store / "store.json", merged)

# Steps

def route(**values):
    print(json.dumps(values))

def dispatch():
    # Runs before the lanes start, so a resumed run gives its slices a fresh budget and retries blocked ones.
    now = state()
    for claim in now["claims"].values():
        claim.update(attempts=0, blocked=False)
    save(LANES, now)
    route(ready=True, lanes=["a", "b", "c"], done=load(DONE, []), claims=now["claims"])

# Agents read this with the slice name. Prompts are fixed when a run starts, this is not.
NOTE = ("Follow AGENTS.md, When to verify. Run changed package checks and only the affected formal "
        "checks and replay through scripts/verification.py. Cite log paths and hashes in progress. "
        "The gate runs listed slice checks. Integration alone runs complete test and coverage. "
        "Do not retry timeouts at unchanged limits.")

def tell(lane, name):
    folder = output(lane_paths(lane)[0]) / "workflow"
    (folder / "evidence-root").write_text(str(STATE / "evidence"))
    save(folder / "current.json", {"id": name, "lane": lane, "note": NOTE})

def claim(lane):
    waited = 0
    while True:
        with lock("state"):
            now, done, plan = state(), load(DONE, []), slices()
            mine = now["claims"].get(lane)
            if mine is None:
                taken = set(done) | {c["id"] for c in now["claims"].values()}
                ready = [s["id"] for s in plan if s["id"] not in taken and set(s["needs"]) <= set(done)]
                if ready:
                    tree, base = open_lane(lane)
                    for path in changed(MAIN, tree):       # the lane holds nothing of its own here
                        put(MAIN / path, tree / path)
                    for path in changed(MAIN, base):
                        put(MAIN / path, base / path)
                    mine = {"id": ready[0], "attempts": 0, "approved": False, "conflicts": []}
                    now["claims"][lane] = mine
                    save(LANES, now)
                elif all(c.get("blocked") for c in now["claims"].values()):
                    return route(finished=True)
            if mine:
                tell(lane, mine["id"])
                return route(**{f"lane_{lane}": True}, slice=mine["id"])
        if waited >= WAIT_LIMIT:
            return route(wait=True)
        time.sleep(20); waited += 20

def task(command):
    return command[2] if command[:2] == ["mise", "run"] and len(command) >= 3 else None


def slice_commands(item):
    return [cmd for cmd in item.get("checks", []) if task(cmd) not in FINAL_TASKS]


def integration_commands(plan):
    cold = any(task(cmd) == "coverage:full" for item in plan for cmd in item.get("checks", []))
    return [["mise", "run", "test"], ["mise", "run", "coverage:full" if cold else "coverage"]]


def run_check(command, cwd, log, out, lane):
    # Build and evaluation steps produce lane-local artifacts. Never replace them
    # with evidence for an artifact in another checkout.
    name = task(command)
    (STATE / "evidence").mkdir(exist_ok=True)
    if name in FINAL_TASKS:
        if name == "coverage":
            share_mutants(cwd)
        outputs = ["coverage/report.json"] if name.startswith("coverage") else []
        row = verification.run(cwd, STATE / "evidence", command, ["."],
                               limit=10800, reason="Aggregate suite, separate budgets per search",
                               alone=True, outputs=[str(output(cwd) / x) for x in outputs])
    elif command[:3] in (["python3", "-B", "scripts/verification.py"],
                        ["python", "-B", "scripts/verification.py"]):
        # The focused runner acquires its own slot.
        return subprocess.run(command, cwd=cwd, stdout=out, stderr=subprocess.STDOUT,
                              env=dict(os.environ, RAVEN_OUTPUT_DIR=str(output(cwd)))).returncode
    else:
        # Non-search steps retain their original wall clock ceiling.
        with verification.slot(STATE / "evidence", True):
            code = verification.execute(command, cwd, out, 900, RAVEN_OUTPUT_DIR=str(output(cwd)), KONBU_PARENT_EXCLUSIVE=str((STATE / "evidence").resolve()))
            if code in (-9, 137):
                print("System kill, one isolated retry", file=out, flush=True)
                code = verification.execute(command, cwd, out, 900, RAVEN_OUTPUT_DIR=str(output(cwd)), KONBU_PARENT_EXCLUSIVE=str((STATE / "evidence").resolve()))
        if code is None:
            print("no verdict: command timed out", file=out, flush=True)
            return 124
        return code
    print(row["result"], row["hash"], row["log"], file=out, flush=True)
    if row["result"] == "no verdict":
        return 124
    return 0 if row["result"] == "passed" else 1


def integrate():
    log = STATE / "integration.log"
    with lock("verify"), log.open("w") as out:
        # A readiness check must never install or clean a shared tool.
        raven = MAIN / "bin/raven"
        if not raven.is_file():
            print("Build the pinned Raven CLI before integration.", file=out)
            return False
        ready = subprocess.run([str(raven), "veil", "install", "--check"], cwd=MAIN,
                               capture_output=True, text=True, timeout=180)
        print(ready.stdout, ready.stderr, file=out)
        if ready.returncode or not any(line.split()[:1] == ["ready"] for line in ready.stdout.splitlines()):
            print("Blocked: pinned Raven did not report Veil ready.", file=out)
            return False
        if verification.coverage_module().QUINT_BACKEND != "veil":
            print("Blocked: coverage still requires suite-wide Java. See AGENTS.md.", file=out)
            return False
        for command in integration_commands(slices()):
            print("$", *command, file=out, flush=True)
            if run_check(command, MAIN, log, out, "integration"):
                return False
        return True


def let_first(lane):
    """A slice that makes every later check cheaper is verified and published before the others start theirs."""
    waited = 0
    while waited < 9000:
        claims = state()["claims"]
        ahead = [c["id"] for l, c in claims.items() if l != lane and c["id"] in FIRST and not c.get("blocked")]
        if not ahead or claims[lane]["id"] in FIRST:
            return
        time.sleep(20); waited += 20

def verify(lane):
    let_first(lane)
    tree, _ = lane_paths(lane)
    with lock("state"):
        now = state(); mine = now["claims"][lane]
        found = sync(lane)
        if found:
            mine["approved"] = False
        mine["conflicts"] = unresolved(tree, sorted(set(mine["conflicts"]) | set(found)))
        mine["attempts"] += 1
        save(LANES, now)
    tell(lane, mine["id"])
    item = next(s for s in slices() if s["id"] == mine["id"])
    commands = slice_commands(item)
    code = 0
    failed, log = None, output(tree) / "workflow/verify.log"
    # One verification at a time, so that lanes do not disturb each other's timing gates.
    # A merge conflict runs nothing, so it does not wait for the turn.
    with contextlib.nullcontext() if mine["conflicts"] else lock("verify"), log.open("w") as out:
        print("Full test and coverage deferred to integration.", file=out)
        if mine["conflicts"]:
            failed = "merge with main"
            print("Resolve these files so that both sides keep their meaning, and delete each .main-version file:",
                  *mine["conflicts"], sep="\n", file=out)
        for command in [] if failed else commands:
            print("$", *command, file=out, flush=True)
            try:
                code = run_check(command, tree, log, out, lane)
            except OSError as error:
                print(error, file=out); code = -1
            print("exit", code, "load", *os.getloadavg(), file=out, flush=True)
            if code:
                if code == 124:
                    with SLOW.open("a") as slow:
                        slow.write(json.dumps(dict(lane=lane, command=" ".join(command), result="no verdict")) + "\n")
                failed = " ".join(command); break
    with lock("state"):
        now = state(); mine = now["claims"][lane]
        if failed:
            mine["approved"] = False
        exhausted = failed is not None and (code in (124, -9, 137) or mine["attempts"] >= MAX_ATTEMPTS)
        if exhausted:
            # The lane keeps its claim and files and stops. A resumed run continues there.
            mine["blocked"] = True
        save(LANES, now)
    route(review=failed is None and not mine["approved"], publish=failed is None and mine["approved"],
          retry=failed is not None and not exhausted, exhausted=exhausted, failed=failed, slice=mine["id"],
          attempts=mine["attempts"], log=str(log))

def publish(lane):
    """Only after an approving review. Main must still be what the checks ran on; otherwise verify again."""
    tree, base = lane_paths(lane)
    # An approved slice that has to be verified again goes first. Otherwise each publish by another lane
    # would make it stale once more.
    waited = 0
    while any(l != lane and c["approved"] and not c.get("blocked") for l, c in state()["claims"].items()):
        # The others wait for a slice in FIRST (let_first), so it must not wait for them.
        if waited >= WAIT_LIMIT or state()["claims"][lane]["id"] in FIRST:
            break
        time.sleep(20); waited += 20
    with lock("state"):
        now = state(); mine = now["claims"][lane]
        mine["approved"] = True
        news = changed(base, MAIN)
        # The plan and the design documents are read by no check, so a change there needs no new verification.
        if news and all(p.startswith("impl-plans/") or p.startswith("design-docs/") and p.endswith(".md") for p in news):
            left = sync(lane)
            if left:
                mine["conflicts"] = sorted(set(mine["conflicts"]) | set(left))
            news = left
        if news:
            mine["approved"] = False  # Review the refreshed evidence after sync.
            mine["attempts"] = min(mine["attempts"], MAX_ATTEMPTS - 2)   # a rerun caused by main is not a failure
            save(LANES, now)
            return route(stale=True, slice=mine["id"])
        for path in changed(base, tree):
            put(tree / path, MAIN / path)
            put(tree / path, base / path)
        copy_results(tree, MAIN, RESULTS)
        share_caches(tree, MAIN)
        save(DONE, load(DONE, []) + [mine["id"]])
        del now["claims"][lane]
        save(LANES, now)
    route(published=True, slice=mine["id"])

def joined():
    now, done = state(), load(DONE, [])
    left = [s["id"] for s in slices() if s["id"] not in done]
    passed = not left and not now["claims"] and integrate()
    route(all_done=passed, blocked=not passed, left=left, claims=now["claims"],
          log=str(STATE / "integration.log"))

def reopen():
    data = load(SLICES, None)
    number = sum(s["id"].startswith("final-fixes") for s in data["slices"]) + 1
    data["slices"].append({"id": f"final-fixes-{number}", "title": "Resolve the final review",
        "goal": "Resolve every finding in design-docs/reviews/final.md", "requirements": [], "files": [],
        "needs": [s["id"] for s in data["slices"]],
        "acceptance": ["Every high and medium finding is resolved at its cause"], "checks": []})
    SLICES.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    dispatch()

if __name__ == "__main__":
    {"dispatch": dispatch, "claim": claim, "verify": verify, "publish": publish, "joined": joined,
     "reopen": reopen}[sys.argv[1]](*sys.argv[2:])
