# devtools

Local developer tools for the whole-history analysis. **Not deployed** —
`devtools` is in the `ignore` list in `API/firebase.json`.

They exist because the analysis cannot be judged on synthetic data. Planted
fixtures prove the *tools* return correct numbers (see
`tests/test_history_analysis_tools.py`), but only a real training history shows
whether the *report* is any good.

## Invocation

Run both scripts **by path**, from any directory:

```bash
python API/functions/devtools/coredata_export.py ...
python API/functions/devtools/run_analysis.py ...
```

The `python -m devtools.<script>` form also works, but only when the working
directory is `API/functions`. Python resolves `-m` against `sys.path` before any
of our code runs, so from anywhere else it fails with a bare
`ModuleNotFoundError: No module named 'devtools'`, which points at the wrong
problem. Prefer the path form.

## The workflow

### 1. Get the store off your device

Xcode → **Window** → **Devices & Simulators** → your device → select **Heavier**
→ gear menu → **Download Container…**

That saves a `.xcappdata` bundle. `Overload.sqlite` lives inside it under
`AppData/Library/Application Support/`; the script finds it for you.

### 2. Convert it to a payload

```bash
python API/functions/devtools/coredata_export.py \
    ~/Downloads/Heavier.xcappdata -o history.json
```

| Flag | Default | Notes |
|---|---|---|
| `--units lb\|kg` | `lb` | The store is **always kilograms**; `lb` converts by 2.20462. Set this to whatever the app displays for you, or every weight in the report will be wrong by that factor. |
| `--timezone` | this machine's zone | IANA name, e.g. `America/New_York`. Decides which calendar day a late-evening lift belongs to, which in turn drives every sessions-per-week figure. |
| `-o` | `history.json` | Output path. |

It prints a summary — set-group count, training days, date span, and how much of
your history has a known movement type. **Read that summary.** If the movement
type coverage is low, push/pull/legs/core conclusions in the report will be
caveated or withheld, because unclassified exercises would otherwise look like a
lagging muscle group.

### 3. Dry run — free

```bash
python API/functions/devtools/run_analysis.py history.json --dry-run
```

Prints the seed digest and the assembled prompt, and calls nothing. Worth doing
first: if the digest looks wrong — plateaus you don't recognise, frequencies that
don't match how you actually train — the report built on it will be wrong too,
and you've found that for nothing.

### 4. The real run — roughly $0.23

```bash
ANTHROPIC_API_KEY=sk-... python API/functions/devtools/run_analysis.py history.json
```

| Flag | Notes |
|---|---|
| `--model claude-fable-5` | A/B against the default Opus 5, which costs half as much. |
| `--language es` | As the app would send `preferredLanguage`. |
| `--notes "..."` | User context, as the app would send it. |
| `--save report.md` | Write the report to a file. |

Output is the tool-call trace, then the report, then measured token usage and
cost.

## Reading the result

**The tool-call trace is the point.** This feature's whole claim is supporting
evidence, so the acceptance criterion is that every number in the report traces
back to a tool result printed above it.

A figure that appears in the report but in none of the tool calls is the exact
failure this architecture exists to prevent — the model estimating instead of
measuring. If you see one, that's a prompt bug worth reporting before any more of
the pipeline gets built on top of it.
