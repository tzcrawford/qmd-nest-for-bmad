#!/usr/bin/env bash
# End-to-end tests: create real projects in a temp folder and check them.
# Uses its own git identity and QMD index. Needs network access for BMad.
#   tests/run.sh                    all cases, in parallel
#   TEST_BASH=/path/to/bash ...     run new-project.sh with another bash
#   BMAD_REF=main ...               test another BMad Method release or branch
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_BASH="${TEST_BASH:-bash}"
BMAD_REF="${BMAD_REF:-v7.3.0}"
MODELS="${XDG_CACHE_HOME:-$HOME/.cache}/qmd/models"

fail() { echo "FAIL: $*" >&2; exit 1; }
expect() { # expect DESCRIPTION TEXT PATTERN
  printf '%s\n' "$2" | grep -- "$3" >/dev/null || fail "$1: expected '$3' in: $2"
}
create() { "$TEST_BASH" "$REPO/new-project.sh" "$@" --bmad-ref "$BMAD_REF"; }

setup_case() { # an empty folder, git identity and QMD index for one case
  WORK="$TMP/$1"
  mkdir -p "$WORK/home/cache/qmd" "$WORK/home/config" "$MODELS"
  ln -s "$MODELS" "$WORK/home/cache/qmd/models" # don't download models again
  printf '[user]\n\tname = Test\n\temail = test@example.invalid\n' > "$WORK/home/gitconfig"
  export GIT_CONFIG_GLOBAL="$WORK/home/gitconfig"
  export XDG_CACHE_HOME="$WORK/home/cache" XDG_CONFIG_HOME="$WORK/home/config"
  cd "$WORK"
}

check_project() { # check_project ROOT NAME MAIN
  local root=$1 name=$2 main=$3 skill out
  [ -z "$(git -C "$root" status --porcelain)" ] || fail "$name: planning repo is not clean"
  if git -C "$root" grep -n '@@[A-Z_]*@@' -- . ':!.claude' ':!.agents'; then fail "$name: unfilled placeholder"; fi
  [ "$(git -C "$root/repos/$name.git/$main" symbolic-ref --short HEAD)" = "$main" ] || fail "$name: no $main worktree"
  [ "$(git -C "$root" config core.hooksPath)" = .githooks ] || fail "$name: hook not enabled"

  # BMad accepts the settings, and they reach every skill that touches code.
  out="$(uv run --no-cache "$root/_bmad/scripts/resolve_config.py" --project-root "$root" --check 2>&1 || true)"
  expect "$name: config check" "$out" '"errors": \[\]'
  for skill in agent-dev agent-architect build build-auto code-review project-context retrospective walkthrough; do
    skill="$root/.claude/skills/bmad-$skill"
    out="$(uv run --no-cache "$root/_bmad/scripts/resolve_customization.py" --project-root "$root" --skill "$skill" --check 2>&1 || true)"
    expect "$name: $skill check" "$out" '"errors": \[\]'
    expect "$name: $skill check" "$out" '"warnings": \[\]'
    out="$(uv run --no-cache "$root/_bmad/scripts/resolve_customization.py" --project-root "$root" --skill "$skill" 2>&1 || true)"
    expect "$name: $skill settings" "$out" 'custom/workspace.md'
  done
  for skill in agent-dev code-review; do
    out="$(uv run --no-cache "$root/_bmad/scripts/render_skill.py" --project-root "$root" --skill "$root/.claude/skills/bmad-$skill" --require-version 2 2>&1 || true)"
    expect "$name: $skill workflow" "$out" 'custom/workspace.md'
  done
}

case_new() { # no remotes: everything starts locally
  setup_case new
  create demo
  local root="$WORK/demo-planning" tree out staging
  check_project "$root" demo main

  # A feature worktree finds the planning repo's BMad, and reviews see only code.
  git -C "$root/repos/demo.git" worktree add --quiet --no-track -b feature feature main
  tree="$root/repos/demo.git/feature"
  out="$(cd "$tree" && uv run --no-cache "$root/_bmad/scripts/resolve_config.py" --key core.project_name --key core.output_folder)"
  expect "config from a worktree" "$out" '"demo"'
  echo 'print("hi")' > "$tree/app.py"
  out="$(cd "$root" && uv run --no-cache .claude/skills/bmad-code-review/scripts/stage_review.py stage --project-root "$tree" --mode change --untracked)"
  expect "review staging" "$out" 'app.py'
  staging="$(printf '%s\n' "$out" | sed -n 's/.*"staging_dir": "\([^"]*\)".*/\1/p')"
  uv run --no-cache "$root/.claude/skills/bmad-code-review/scripts/stage_review.py" cleanup --staging-dir "$staging" --project-root "$tree" >/dev/null
  [ -z "$(git -C "$root" status --porcelain)" ] || fail "code change shows up in the planning repo"

  # The hook indexes a new note on commit.
  printf '# Note\n\nquokka marmalade\n' > "$root/memory/2000-01-01-note.md"
  git -C "$root" add memory
  git -C "$root" commit --quiet -m "Add note"
  expect "search after commit" "$(qmd search quokka -c demo-planning)" '2000-01-01-note.md'

  # Refusals leave nothing behind.
  expect "existing folder" "$(create demo 2>&1 || true)" 'already exists'
  mkdir elsewhere
  expect "existing collection" "$(create demo --dir elsewhere 2>&1 || true)" 'already has a collection'
  expect "inside a repo" "$(create other --dir "$root" 2>&1 || true)" 'inside another git repo'
  expect "bad name" "$(create Bad.Name 2>&1 || true)" 'must be lowercase'
  expect "missing value" "$("$TEST_BASH" "$REPO/new-project.sh" x --dir 2>&1 || true)" 'needs a value'
  expect "old BMad" "$("$TEST_BASH" "$REPO/new-project.sh" x --bmad-ref v6.12.4 2>&1 || true)" 'too old'
  [ -z "$(ls elsewhere)" ] || fail "a refused run left files behind"
}

case_existing() { # an existing code repo whose default branch isn't main
  setup_case existing
  git init --quiet -b trunk src
  echo hi > src/a.txt
  git -C src add a.txt
  git -C src commit --quiet -m one
  git -C src branch other
  git clone --quiet --bare src code.git
  git init --quiet --bare -b main planning.git
  create full --code-remote "$WORK/code.git" --planning-remote "$WORK/planning.git"
  local root="$WORK/full-planning"
  check_project "$root" full trunk
  expect "upstream" "$(git -C "$root/repos/full.git/trunk" status -sb)" 'origin/trunk'
  git -C "$root" push --quiet -u origin main

  # The generated README works on another machine (here, another folder and index).
  mkdir machine2
  cd machine2
  export XDG_CACHE_HOME="$WORK/home/cache2"
  mkdir -p "$XDG_CACHE_HOME/qmd"
  ln -s "$MODELS" "$XDG_CACHE_HOME/qmd/models"
  export QMD_CONFIG_DIR="$WORK/home/config2"
  sed -n '/^```bash/,/^```/p' "$root/README.md" | sed '/^```/d' > setup.sh
  bash -e setup.sh
  [ -f full-planning/repos/full.git/trunk/a.txt ] || fail "README setup did not check out the code"
  expect "search on another machine" "$(qmd search worktree -c full-planning)" 'full-planning/'
}

case_empty() { # a code remote with no commits yet, and two agents
  setup_case empty
  git init --quiet --bare -b main code.git
  create blank --code-remote "$WORK/code.git" --agents claude-code,codex
  check_project "$WORK/blank-planning" blank main
  git -C "$WORK/blank-planning/repos/blank.git/main" push --quiet -u origin main
}

if [ $# -eq 2 ] && [ "$1" = --case ]; then
  TMP=$TMP_ROOT "case_$2"
  exit 0
fi

TMP_ROOT="$(mktemp -d)"
export TMP_ROOT TEST_BASH BMAD_REF
trap 'rm -rf "$TMP_ROOT"' EXIT
pids='' failed=0
for name in new existing empty; do
  bash "${BASH_SOURCE[0]}" --case "$name" > "$TMP_ROOT/$name.log" 2>&1 &
  pids="$pids $name:$!"
done
for entry in $pids; do
  if wait "${entry#*:}"; then
    echo "ok    ${entry%%:*}"
  else
    failed=1
    echo "FAILED ${entry%%:*}"
    tail -n 25 "$TMP_ROOT/${entry%%:*}.log"
  fi
done
exit "$failed"
