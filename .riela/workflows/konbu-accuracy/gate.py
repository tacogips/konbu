"""Command nodes of the accuracy loop. The tree under test is ../konbu-lanes/acc/konbu; ../best holds the last
accepted state and ../first the state before this phase. State and questions are in the main checkout's .raven/accuracy.

Phase 1 (rounds 1 to 10) was accuracy, phase 2 is speed and memory: ../first is the result of phase 1. A round is kept
if it is clearly faster or smaller, or more accurate, or its output is the same (groundwork), and if neither the
development rows, a category of them nor the hidden guard rows are worse than ../first (see kept_accuracy). Guard rows, sealed rows and public benchmarks are run without their answers in the tree; of the guard
only "ok" or "worse" is shown, of the others only totals, at most MAX_LOOKS times.
"""
import contextlib, difflib, hashlib, importlib.util, json, math, os, re, select, shutil, subprocess, sys, time
from pathlib import Path

sys.dont_write_bytecode = True
MAIN = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("lanes", MAIN / ".riela/workflows/konbu-ime/gate.py")
lanes = importlib.util.module_from_spec(spec); spec.loader.exec_module(lanes)
HOME = lanes.output(MAIN) / "accuracy"; STATE = HOME / "state.json"; HIDDEN = HOME / "sealed"; LOGS = lanes.output(MAIN) / "workflow"
ACC = lanes.ROOT / "acc"; TREE = ACC / MAIN.name; BEST = ACC / "best"; FIRST = ACC / "first"
NOTES = "research/accuracy"          # kept when a round is undone
MAX_ROUNDS = 26; MAX_MISSES = 6; MAX_LOOKS = 9; MAX_MORE = 3; MAX_REVIEWS = 2; MAX_REPAIRS = 2
# ms. "live" answers each typed key, "full" is a pause or Space. MB: see memory().
SPEED = dict(live_p50=20, live_p95=60, full_p50=50, full_p95=150); MAX_MB = 300; GOAL_MB = 150     # the default is genmai-90M alone, by the owner's order of 2026-12-29
MEASURE_SPEED = True     # phase 2; it was off in phase 1 by the owner's order of 2026-12-28: accuracy first
MAX_LOSS = dict(dev=1.0, dev_live=2.0)     # points below ../first, all rounds of this phase together
CALM = 24

def route(**v): print(json.dumps(v))
def state(): return lanes.load(STATE, dict(round=0, misses=0, looks=[], more=0, reviews=0, history=[]))
def rows(path): return [l.split("\t") for l in path.read_text().splitlines() if l.strip()]

class Converter:
    """One line in, one line out: id, mode, left, right, reading -> id, candidates best first. Timed from here."""
    def __init__(self, tree):
        self.p = subprocess.Popen([str(lanes.output(tree) / "acc/convert")], cwd=tree, stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True)
        self.rest = b""; self.ask("warm", "full", "", "", "これはてすとです", 120)
    def ask(self, i, mode, left, right, reading, limit=20):
        t = time.perf_counter()
        self.p.stdin.write("\t".join((i, mode, left, right, reading)).encode() + b"\n"); self.p.stdin.flush()
        while b"\n" not in self.rest:
            if not select.select([self.p.stdout], [], [], limit)[0]: raise RuntimeError(f"no answer for {i} within {limit} s")
            part = os.read(self.p.stdout.fileno(), 1 << 16)
            if not part: raise RuntimeError(f"the server ended at {i}")
            self.rest += part
        ms = (time.perf_counter() - t) * 1000
        line, self.rest = self.rest.split(b"\n", 1); f = line.decode(errors="replace").split("\t")
        if f[0] != i: raise RuntimeError(f"wrong answer line for {i}")
        return f[1:], ms
    def close(self):
        with contextlib.suppress(OSError): self.p.stdin.close()
        try: self.p.wait(10)
        except subprocess.TimeoutExpired: self.p.kill(); self.p.wait()

def run(tree, data, mode="full", times=None):
    c = Converter(tree); out = {}
    try:
        for n, r in enumerate(data):       # the ids sent say nothing
            out[r[0]], ms = c.ask(f"q{n}", mode, r[2], r[3], r[4])
            if times is not None: times.append(ms)
        return out
    finally: c.close()

def known(tree, data, mode="full"):
    """Answers of a kept state (best, first), which do not change: stored under what they depend on. Never for the
    tree under test, whose answers are always made anew."""
    h = hashlib.sha256(json.dumps([mode, data], ensure_ascii=False).encode())
    for path in sorted(p for p in (lanes.output(tree)).rglob("*") if p.is_file() and (p.name in ("convert", "konbu.dict") or "models" in p.parts)):
        with path.open("rb") as f: h.update(json.dumps([str(path.relative_to(tree)), path.stat().st_size]).encode() + hashlib.file_digest(f, "sha256").digest())
    path = HOME / "answers" / f"{h.hexdigest()[:32]}.json"
    if path.exists(): return json.loads(path.read_text())
    got = run(tree, data, mode); path.parent.mkdir(exist_ok=True); lanes.save(path, got)
    return got

def right(r, got): return bool(got[r[0]]) and got[r[0]][0] in r[5].split("|")
def total(data, got): return round(100 * sum(right(r, got) for r in data) / max(1, len(data)), 1)
def sign(better, worse):
    n = better + worse
    return sum(math.comb(n, k) for k in range(better, n + 1)) / 2 ** n if n else 1.0
def paired(data, new, old):
    f = sum(right(r, new) and not right(r, old) for r in data); b = sum(right(r, old) and not right(r, new) for r in data)
    return f, b

def calm():
    waited = 0
    while os.getloadavg()[0] > CALM and waited < 180: time.sleep(20); waited += 20

def speed(trees, data):
    """Alternating runs, best of two. Key by key typing and whole texts at readings near 10, 20, 40 and 80 kana."""
    sample = []
    for size in (10, 20, 40, 80): sample += sorted(data, key=lambda r: abs(len(r[4]) - size))[:4]
    sample = list({r[0]: r for r in sample}.values()); out = [{} for _ in trees]
    with lanes.lock("verify"):     # not while another lane runs its timing gates
        calm()
        for _ in range(2):       # the lanes wait meanwhile
            for n, tree in enumerate(trees):
                c = Converter(tree)
                try:
                    full = sorted(c.ask("f", "full", r[2], r[3], r[4])[1] for r in sample)
                    live = sorted(c.ask("k", "live", r[2], r[3], r[4][:k])[1] for r in sample for k in range(1, len(r[4]) + 1))
                finally: c.close()
                for name, v in (("full", full), ("live", live)):
                    for q in (50, 95):
                        key = f"{name}_p{q}"; out[n][key] = round(min(out[n].get(key, 1e9), v[len(v) * q // 100]), 1)
    return out

def memory(tree, data):
    """(total, private) in MB: private is the peak footprint with GPU buffers, total adds the size of konbu's own mapped
    files (weights and dictionary). Files of macOS that Metal and ICU map are not counted; until round 16 they were, which
    made every figure with a model about 75 MB too high. The second of two runs counts, because the first one after a
    build also compiles the shaders."""
    long = max(data, key=lambda r: len(r[4])); size = lambda s: float(s[:-1]) * {"K": 1 / 1024, "M": 1, "G": 1024}[s[-1]]
    for _ in range(2):
        c = Converter(tree)
        try:
            c.ask("m", "full", long[2], long[3], long[4])
            text = subprocess.run(["vmmap", "-w", str(c.p.pid)], capture_output=True, text=True, timeout=120).stdout
        finally: c.close()
    peak = size(next(l for l in text.splitlines() if l.startswith("Physical footprint (peak)")).split()[-1])
    files = [size(re.search(r"\[\s*([\d.]+[KMG])", l)[1]) for l in text.splitlines() if l.startswith("mapped file") and l.rstrip().endswith(("konbu.weights", "konbu.dict"))]     # by name: .raven may be a link
    if not files: raise ValueError("no mapped file of konbu found")
    return round(peak + sum(files)), round(peak)

def build(tree, log):
    with log.open("w") as out:
        for command in (["mise", "run", "dict:build"], ["mise", "run", "acc:build"], ["mise", "run", "acc:check"]):
            print("$", *command, file=out, flush=True)
            code = lanes.run_check(command, tree, log, out, "acc")
            print("exit", code, file=out, flush=True)
            if code: return " ".join(command)

@contextlib.contextmanager
def hidden():
    os.chmod(HIDDEN, 0o700)
    try: yield
    finally: os.chmod(HIDDEN, 0)

def visible(): return rows(HOME / "dev.tsv")
def guard():
    with hidden(): return rows(HIDDEN / "guard.tsv")

def look(s, why):
    if len(s["looks"]) >= MAX_LOOKS: return
    with hidden(): sets = {n: rows(HIDDEN / f"{n}.tsv") for n in ("sealed", "ajimee", "afh")}; goal = json.loads((HIDDEN / "goal.json").read_text())
    r = dict(round=s["round"], why=why, goal=goal)
    for name, data in sets.items():
        got = run(BEST, data); r[name] = total(data, got)
        if name == "sealed":
            both = [x for x in data if x[3]]; r["sealed_right_context"] = total(both, got)
            r["sealed_live"] = total(data, run(BEST, data, "live"))
    s["looks"].append(r)

def copy_tree(source, target):
    target.mkdir(exist_ok=True)
    for path in lanes.changed(target, source): lanes.put(source / path, target / path)
    (lanes.output(target)).mkdir(exist_ok=True)
    # Everything the server opens, exactly as it is now. Clones cost no space.
    for name in ("acc", "models", "konbu.dict"):
        a, b = lanes.output(source) / name, lanes.output(target) / name
        if a.exists():
            subprocess.run(["rm", "-rf", str(b)], check=True); subprocess.run(["cp", "-Rc", str(a), str(b)], check=True)

def peeked(s):
    """The lane has the rights to read everything, so its own log is searched for attempts."""
    log = LOGS / "run-acc.jsonl"; found = []
    if log.exists():
        with log.open(errors="replace") as text:
            text.seek(min(s.get("log_at", 0), log.stat().st_size))
            for line in text:
                if '"backend_event"' in line and any(w in line for w in (".raven/accuracy/sealed", "accuracy/sealed", "evaluation_items.json", "answer_key.jsonl")): found.append(line[:300])
            s["log_at"] = log.stat().st_size
    return found

def prepare():
    if not FIRST.exists(): raise SystemExit("run setup first")
    s = state(); s.update(misses=0, more=0, reviews=0); lanes.save(STATE, s); route(ready=True)

def measure():
    s = state(); folder = lanes.output(TREE) / "acc"; folder.mkdir(parents=True, exist_ok=True)
    (folder / "review.json").unlink(missing_ok=True); s["reviews"] = 0
    flag = TREE / NOTES / "UNFINISHED"
    if flag.exists():
        flag.unlink()
        if s["more"] < MAX_MORE:
            s["more"] += 1; lanes.save(STATE, s); return route(more=True)
    log = folder / "build.log"; r = dict(round=s["round"] + 1, load=round(os.getloadavg()[0], 1))
    failed = build(TREE, log)
    if failed: r.update(failed=failed, log=str(log))
    else:
        try:
            dev, watch = visible(), guard()
            times = []; new = run(TREE, dev, times=times); best, first = known(BEST, dev), known(FIRST, dev); live = run(TREE, dev, "live")
            r["rough_ms_p50"] = round(sorted(times)[len(times) // 2], 1)      # for information, on a loaded machine
            r["fixed"], r["broken"] = paired(dev, new, best)
            old_live = known(BEST, dev, "live")
            # Live answers stop at a deadline, so on a loaded machine a few differ without any change of the code.
            r["live_changed"] = sum(live[x[0]][:1] != old_live[x[0]][:1] for x in dev)
            r["same_output"] = new == best and r["live_changed"] <= len(dev) // 100
            r["dev"], r["dev_live"] = total(dev, new), total(dev, live)
            r["dev_first"], r["dev_live_first"] = total(dev, first), total(dev, known(FIRST, dev, "live"))
            r["live_differs"] = sum(live[x[0]][:1] != new[x[0]][:1] for x in dev)      # text that changes at a pause
            f, b = paired(dev, new, first); r["fixed_first"], r["broken_first"] = f, b
            r["listed"] = round(100 * sum(any(c in x[5].split("|") for c in new[x[0]]) for x in dev) / len(dev), 1)
            r["sets"], r["worse"] = {}, []
            for name in sorted({x[1] for x in dev}):
                part = [x for x in dev if x[1] == name]; f, b = paired(part, new, first)
                r["sets"][name] = dict(n=len(part), new=total(part, new), best=total(part, best), first=total(part, first))
                if sign(b, f) < 0.05: r["worse"].append(name)
            f, b = paired(watch, run(TREE, watch), run(FIRST, watch))
            if sign(b, f) < 0.05: r["worse"].append("hidden guard rows")
            r["wrong"] = [dict(category=x[1], left=x[2], right=x[3], reading=x[4], want=x[5][:300], got=new[x[0]][:3]) for x in dev if not right(x, new)]
            if MEASURE_SPEED: r["speed_new"], r["speed_best"] = speed((TREE, BEST), dev)
            (r["mb"], r["mb_private"]), (r["mb_best"], _) = memory(TREE, dev), memory(BEST, dev)
        except (RuntimeError, OSError, IndexError, ValueError, StopIteration, subprocess.SubprocessError) as e: r["failed"] = f"measurement: {e}"
    lanes.save(folder / "result.json", r); s["more"] = 0; lanes.save(STATE, s)
    route(review=True, failed=r.get("failed"))

def kept_accuracy(r):
    """Many small losses must not add up, so everything is compared with ../first and not with the last round."""
    for k, limit in MAX_LOSS.items():
        if r[k] < round(r[k + "_first"] - limit, 1): return f"{k} {r[k]} is more than {limit} points below {r[k + '_first']}"
    if sign(r["broken_first"], r["fixed_first"]) < 0.05: return f"{r['broken_first']} rows lost and {r['fixed_first']} gained since ../first"

def verdict(r):
    if r.get("failed") or "mb" not in r: return False, f"failed: {r.get('failed', 'no measurement')}"
    new, old, f, b = r.get("speed_new", {}), r.get("speed_best", {}), r["fixed"], r["broken"]
    ratio = max((new[k] / max(old[k], 1) for k in new), default=1.0); inside = all(new.get(k, 0) <= v for k, v in SPEED.items()); p = sign(f, b)
    text = f"{f} fixed, {b} broken, p {p:.3f}, slowest ratio {ratio:.2f}"
    if not MEASURE_SPEED: ratio, inside, text = 1.0, True, f"{f} fixed, {b} broken, p {p:.3f}, speed not measured"
    if r["worse"]: return False, f"worse than before this phase: {r['worse']}; {text}"
    lost = kept_accuracy(r)
    if lost: return False, f"{lost}; {text}"
    if r["mb"] > MAX_MB: return False, f"{r['mb']} MB is above {MAX_MB}"
    if f > b and p <= 0.1 and (ratio <= 1.1 or inside): return True, "accuracy: " + text
    if MEASURE_SPEED and any(new[k] <= 0.9 * old[k] for k in new) and (ratio <= 1.1 or inside): return True, f"faster: {new} against {old}; " + text
    if r["mb"] <= 0.9 * r["mb_best"] and (ratio <= 1.1 or inside): return True, f"smaller: {r['mb']} against {r['mb_best']} MB; " + text
    if r["same_output"] and ratio <= 1.1: return True, "groundwork, same output: " + text
    return False, "no clear gain: " + text

def decide():
    s = state(); r = lanes.load(lanes.output(TREE) / "acc/result.json", {})
    try: review = json.loads((lanes.output(TREE) / "acc/review.json").read_text())
    except (OSError, ValueError): review = {}
    ok, why = verdict(r)
    if ok and (review.get("round") != r.get("round") or not isinstance(review.get("approved"), bool)):
        if s["reviews"] < MAX_REVIEWS:       # a review that was not written is asked for again, not a rejection
            s["reviews"] += 1; lanes.save(STATE, s); return route(rereview=True)
        ok, why = False, "no usable review"
    repair = ok and not review["approved"] and s.get("repairs", 0) < MAX_REPAIRS
    if ok and not review["approved"]:
        ok, why = False, ("the gain is real but the review found a defect; the code is still in place, repair it first: " if repair
                          else "the review rejected it: ") + str(review.get("reason", ""))[:600]
    seen = peeked(s)
    if seen: ok, why = False, "hidden rows may have been opened; see peeked.json"; lanes.save(HOME / "peeked.json", seen); repair = False
    s["round"] += 1
    entry = {k: r.get(k) for k in ("dev", "dev_live", "listed", "fixed", "broken", "worse", "sets", "speed_new", "speed_best", "rough_ms_p50", "dev_first", "dev_live_first", "live_differs", "mb", "mb_private", "load")}
    entry.update(round=s["round"], accepted=ok, why=why)
    s["repairs"] = s.get("repairs", 0) + 1 if repair else 0
    if ok: copy_tree(TREE, BEST); s["misses"] = 0
    elif not repair:
        # The code stays readable, because an idea can fail for a reason that a later round removes.
        patch = TREE / NOTES / f"undone/{s['round']}.patch"; patch.parent.mkdir(parents=True, exist_ok=True)
        with patch.open("w") as out:
            for path in lanes.changed(BEST, TREE):
                if path.startswith(NOTES): continue
                try: a, b = [(t / path).read_text().splitlines(True) if (t / path).exists() else [] for t in (BEST, TREE)]
                except (UnicodeDecodeError, OSError): out.write(f"binary file {path}\n"); continue
                out.writelines(difflib.unified_diff(a, b, "a/" + path, "b/" + path))
        for path in lanes.changed(BEST, TREE):
            if not path.startswith(NOTES): lanes.put(BEST / path, TREE / path)
        s["misses"] += 1
    s["history"].append(entry); good = sum(e["accepted"] for e in s["history"])
    fast = ok and all(r["speed_new"][k] <= v for k, v in SPEED.items())
    if ok and (fast or good % 3 == 0) and len(s["looks"]) < MAX_LOOKS - 1: look(s, "inside the speed targets" if fast else "every third accepted round")
    last = s["looks"][-1]; goal = last["goal"]
    reached = (ok and last["round"] == s["round"] and last["sealed"] >= goal["sealed"] and last["sealed_live"] >= last["sealed"] - 1.5 and last["ajimee"] >= goal["ajimee"]
               and last["sealed_right_context"] >= s["looks"][0]["sealed_right_context"] and (not MEASURE_SPEED or r["mb"] <= GOAL_MB and all(r["speed_new"][k] <= v for k, v in SPEED.items())))
    stop = reached or bool(seen) or s["round"] >= MAX_ROUNDS or s["misses"] >= MAX_MISSES
    if stop and last["round"] != s["round"] and good: look(s, "end")
    lanes.save(STATE, s); publish_results(s)
    route(again=not stop, finished=stop, reached=reached, why=why, round=s["round"])

def publish_results(s):
    path = TREE / NOTES / "results.json"; path.parent.mkdir(parents=True, exist_ok=True)
    lanes.save(path, dict(phase="speed and memory, from round 11 on; no accuracy may be lost", max_loss_points=MAX_LOSS, speed_target_ms=SPEED, max_mb=MAX_MB, goal_mb=GOAL_MB, attention="Round 20 closed the gap of the live answers. All four speed targets are met; what is left is memory (goal_mb). Do not give up accuracy or the speed targets for it.", mb_note="mb is the peak footprint plus the size of the weights and the dictionary. Up to round 16 it also counted about 75 MB of files of macOS by mistake: round 16 is 222 MB in the new count, of which 53 MB are private. The goal and the limit are in the new count.", default_model="genmai-90M", baseline=s["baseline"], rounds=s["history"], sealed_totals=s["looks"]))

def setup():
    """Once, by hand: baseline build, the first and best copies, baseline figures and the first totals."""
    lanes.open_lane("acc"); failed = build(TREE, HOME / "setup.log")
    if failed: raise SystemExit(f"{failed}, see {HOME / 'setup.log'}")
    copy_tree(TREE, BEST); copy_tree(TREE, FIRST); dev = visible(); got = run(BEST, dev); s = state()
    s["baseline"] = dict(dev=total(dev, got), dev_live=total(dev, run(BEST, dev, "live")), speed=speed((BEST,), dev)[0], mb=memory(BEST, dev)[0],
                         sets={n: total([x for x in dev if x[1] == n], got) for n in sorted({x[1] for x in dev})})
    look(s, "baseline"); lanes.save(STATE, s); publish_results(s); print(json.dumps(s, indent=1))

if __name__ == "__main__":
    {"prepare": prepare, "measure": measure, "decide": decide, "setup": setup}[sys.argv[1]]()
