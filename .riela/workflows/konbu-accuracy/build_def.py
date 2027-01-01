"""Writes workflow.json and nodes/. Run after changing the graph: python3 -B build_def.py"""
import json
from pathlib import Path
here = Path(__file__).parent
def save(p, v): (here / p).write_text(json.dumps(v, indent=2) + "\n")
def opus(i, about):
    save(f"nodes/node-{i}.json", {"id": i, "description": about, "executionBackend": "claude-code-agent", "model": "claude-opus-5-6",
        "modelFreeze": True, "effort": "high", "agentSandbox": "danger-full-access", "promptTemplateFile": f"prompts/{i}.md", "variables": {},
        "output": {"description": "Return the JSON object named at the end of the prompt.", "jsonSchema": {"type": "object"}},
        "workingDirectory": "../konbu-lanes/acc/konbu"})
def command(i, *args):
    save(f"nodes/node-{i}.json", {"id": i, "nodeType": "command", "variables": {}, "command": {"executable": args[0], "arguments": list(args[1:])}})
gate = ("/usr/bin/env", "python3", "-B", ".riela/workflows/konbu-accuracy/gate.py")
command("prepare", *gate, "prepare"); command("measure", *gate, "measure"); command("decide", *gate, "decide")
command("done", "/bin/echo", '{"accepted":true}')
opus("improve", "Opus 5.6 tests one idea and builds it"); opus("self-review", "Opus 5.6 reviews the round, above all for overfitting"); opus("handoff", "Opus 5.6 writes the result as a design change and slices")
graph = {"prepare": [("improve", None)], "improve": [("measure", None)], "measure": [("improve", "more"), ("self-review", "review")],
         "self-review": [("decide", None)], "decide": [("improve", "again"), ("self-review", "rereview"), ("handoff", "finished")], "handoff": [("done", None)], "done": []}
steps = []
for i, to in graph.items():
    s = {"id": i, "nodeId": i, "role": "worker"}
    if to: s["transitions"] = [{"toStepId": t, **({"label": l} if l else {})} for t, l in to]
    steps.append(s)
save("workflow.json", {"workflowId": "konbu-accuracy", "description": "Opus 5.6 improves conversion accuracy and speed in measured rounds with self review; sealed questions guard against overfitting",
    "defaults": {"maxLoopIterations": 200, "nodeTimeoutMs": 10800000}, "entryStepId": "prepare", "nodes": [{"id": i, "nodeFile": f"nodes/node-{i}.json"} for i in graph], "steps": steps})
