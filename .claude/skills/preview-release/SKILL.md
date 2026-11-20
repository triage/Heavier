---
name: preview-release
description: Create a preview release (GitHub pre-release with a preview- tag) of the current working branch by running the Preview Release GitHub Actions workflow. Use when the user asks for a preview release, preview build, or preview tag of the branch they're working on.
allowed-tools: Bash(git *) Bash(gh workflow *) Bash(gh run *) Bash(gh release view *) mcp__github__actions_run_trigger mcp__github__actions_list mcp__github__actions_get
argument-hint: "[optional release notes]"
---

# Preview Release

Creates a GitHub **pre-release** of the current working branch, tagged
`preview-<MARKETING_VERSION>-<branch slug>-<short sha>`, by running the
`Preview Release` workflow (`.github/workflows/preview-release.yml`).

The workflow is the only place a preview tag or release is created, so the tag
format and pre-release flag are always the same whether this runs locally or
in a Claude Code cloud session. Never create the tag or release directly with
`git tag` / `gh release create`.

## Usage

```
/preview-release [optional release notes]
```

or just ask: "create a preview release".

---

## Steps

### 1. Pick the branch

```bash
git rev-parse --abbrev-ref HEAD
git status --porcelain
```

- Call the current branch `BRANCH`. In a cloud session this is the session's
  development branch.
- If `BRANCH` is `main`, stop: the workflow refuses to run on the default
  branch. Ask the user which working branch they mean.
- If there are uncommitted changes, tell the user they won't be in the release
  and ask whether to commit them first or continue without them.

### 2. Make sure the branch has the workflow, then push

A manually triggered workflow runs from the copy of the workflow file **on the
chosen branch**. Branches cut before the workflow was added don't have it.

```bash
git fetch origin main
test -f .github/workflows/preview-release.yml || echo MISSING
```

If it's missing, merge `main` into the branch (`git merge --no-edit origin/main`)
and tell the user you did. If the merge conflicts, abort it and ask the user.

Then push so the remote has the commit to release:

```bash
git push -u origin {BRANCH}
```

Retry network failures up to 4 times with backoff (2s, 4s, 8s, 16s).

### 3. Work out the expected tag

```bash
VERSION=$(grep -m 1 'MARKETING_VERSION = ' Heavier.xcodeproj/project.pbxproj | sed 's/.*MARKETING_VERSION = \([0-9.]*\);/\1/')
SLUG=$(echo "{BRANCH}" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9.]/-/g; s/--*/-/g; s/^-//; s/-$//')
SHA=$(git rev-parse --short=7 HEAD)
echo "preview-${VERSION}-${SLUG}-${SHA}"
git ls-remote --tags origin "refs/tags/preview-${VERSION}-${SLUG}-${SHA}"
```

Call it `TAG`. If it already exists, this commit already has a preview release:
tell the user and give them the release instead of running the workflow again
(the workflow would fail).

### 4. Write the notes

Use `$ARGUMENTS` if given. Otherwise write a short summary (1–3 sentences) of
what's on the branch that isn't on `main`:

```bash
git log --oneline origin/main..HEAD
```

The workflow adds GitHub's generated notes below them.

### 5. Run the workflow

Use whichever is available:

- **GitHub MCP tools** (cloud sessions): `mcp__github__actions_run_trigger` with
  `method: run_workflow`, `owner: triage`, `repo: heavier`,
  `workflow_id: preview-release.yml`, `ref: {BRANCH}`,
  `inputs: {"notes": "{NOTES}"}`.
- **gh CLI** (local):
  ```bash
  gh workflow run preview-release.yml --ref {BRANCH} -f notes="{NOTES}"
  ```

If it fails with `403 Resource not accessible by integration` (or a similar
permissions error), Claude can't trigger workflows here. Don't try another way
to create the tag or release. Tell the user to run it themselves: Actions →
**Preview Release** → **Run workflow** → pick `{BRANCH}` under "Use workflow
from", and paste the notes. For Claude to run it in future, the Claude GitHub
App needs read-and-write access to Actions on the repository.

### 6. Check the run

Find the run that just started:

- MCP: `mcp__github__actions_list` with `method: list_workflow_runs`,
  `resource_id: preview-release.yml`,
  `workflow_runs_filter: {branch: {BRANCH}, event: workflow_dispatch}`.
- gh: `gh run list --workflow preview-release.yml --branch {BRANCH} --limit 1`

The run takes under a minute. Don't sleep-poll in the foreground: check it
again with `mcp__github__actions_get` (`get_workflow_run`) or
`gh run view <id>` once it's had time to finish (e.g. via `gh run watch <id>`
locally). If it failed, read the failed job's log and report why. The
workflow's own errors are explicit (default branch, tag already exists,
version not found).

### 7. Report

Tell the user:
- the tag `{TAG}` and the branch and commit it points at
- that it's a pre-release
- the run URL, and the release URL
  (`https://github.com/triage/Heavier/releases/tag/{TAG}`) once the run succeeded
- if you merged `main` into the branch in step 2
