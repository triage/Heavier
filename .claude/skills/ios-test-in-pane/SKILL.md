---
name: ios-test-in-pane
description: Run the Heavier iOS test suite directly in a separate Herdr pane via a Sonnet Claude instance, freeing up the current session while it works
disable-model-invocation: true
allowed-tools: Bash(herdr *)
argument-hint: "[test scope, e.g. a class or method to focus on]"
---

# iOS Test in Pane

Delegates a run of the iOS test suite to a second Claude instance running in its own Herdr pane, so the current session stays free. That instance runs `xcodebuild test` itself, directly in its own session — it must not spawn a further sub-agent via the Task tool — then reports its findings back here.

Requires running inside a Herdr-managed session (`HERDR_ENV=1`). See the `herdr` skill for general CLI conventions (IDs, `--wait` semantics, safety rules) — this skill only covers the specific sequence below.

## Steps

### 1. Verify Herdr is available

```bash
test "${HERDR_ENV:-}" = 1
```

If this fails, tell the user this skill requires running inside a Herdr session and stop.

### 2. Split a new pane

Create a sibling pane in the background — don't steal focus from the user:

```bash
herdr pane split --current --direction right --cwd "$PWD" --no-focus
```

Read the new pane's ID from `.result.pane.pane_id`.

### 3. Start Claude in the pane on Sonnet

Pick a unique agent name (check `herdr agent list` first if unsure; e.g. `ios-tester`, or `ios-tester-2` if taken):

```bash
herdr agent start ios-tester --kind claude --pane <pane-id> -- --model sonnet
```

### 4. Prompt it to run the tests directly

Build the prompt from `$ARGUMENTS` if given (a class/method to scope to), otherwise ask for the full suite. Tell it to follow the `ios-test` agent's playbook (`.claude/agents/ios-test.md`) itself, in its own session — not by invoking the Task tool or launching a sub-agent:

```bash
herdr agent prompt ios-tester "Follow the instructions in .claude/agents/ios-test.md yourself, in this session, to run the Heavier iOS test suite{ scoped to $ARGUMENTS, if provided} directly via xcodebuild. Do not use the Task tool or spawn a sub-agent. Report back a concise pass/fail summary with failure details. Do not fix any failures." --wait --timeout 600000
```

iOS builds plus tests can take several minutes — 600000ms (10 min) is a reasonable floor; increase it if the user warns the suite is slower than that.

### 5. Read back the result

If `--wait` didn't already settle on `done`, wait explicitly, then read the transcript:

```bash
herdr agent wait ios-tester --until done --timeout 600000
herdr agent read ios-tester --source recent-unwrapped --lines 200
```

### 6. Relay to the user

Summarize what the delegated instance reported (pass/fail counts, failures, environment notes) directly in this conversation — don't just say "done, check the pane." Mention the pane/agent name (`ios-tester`) so the user can jump to it with `herdr agent focus ios-tester` if they want to inspect it directly.

### 7. Cleanup

Leave the pane and agent running unless the user asks to close it — they may want to re-prompt it or inspect the raw output themselves. If `agent prompt` or `agent wait` ever returns `blocked`, surface exactly what it's waiting on rather than answering it on the user's behalf.
