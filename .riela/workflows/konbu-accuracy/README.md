# konbu-accuracy

Rounds of: improve (Opus 5.6) - measure - self-review (Opus 5.6) - decide, then handoff. The working copy is `../konbu-lanes/acc/konbu`, the last accepted state `../konbu-lanes/acc/best`.

- `gate.py setup` once: builds the baseline and takes the first totals. `gate.py` explains the acceptance rule.
- Ends when the targets are reached on a look, after 16 rounds, after 6 rounds without a gain, or if hidden rows were opened.
- `.raven/accuracy/sealed` (mode 000 except while the gate runs) holds the guard, sealed and public rows. Opus 5.6 sees "ok or worse" for the guard and totals for the rest, at most 5 times. Its rights would allow reading them, so its log `run-acc.jsonl` is searched for that.
- Definition: edit `build_def.py` and run it; prompts are in `prompts/`.
