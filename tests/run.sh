#!/usr/bin/env bash
# End-to-end tests: create real projects in a temp folder and check them.
# Uses its own git identity and QMD settings. Needs network access for BMad.
#   tests/run.sh                    all cases, in parallel
#   TEST_BASH=/path/to/bash ...     run new-project.sh with another bash
#   BMAD_REF=main ...               test another BMad Method release or branch
#                                   (default: the one new-project.sh defaults to)
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_BASH="${TEST_BASH:-bash}"
BMAD_REF="${BMAD_REF:-}"
MODELS="${XDG_CACHE_HOME:-$HOME/.cache}/qmd/models"

fail() { echo "FAIL: $*" >&2; exit 1; }
expect() { # expect DESCRIPTION TEXT PATTERN
  printf '%s\n' "$2" | grep -- "$3" >/dev/null || fail "$1: expected '$3' in: $2"
}
create() { "$TEST_BASH" "$REPO/new-project.sh" "$@" ${BMAD_REF:+--bmad-ref "$BMAD_REF"}; }
refused() { # refused DESCRIPTION PATTERN ARGS...: exits non-zero with PATTERN
  local what=$1 pattern=$2
  shift 2
  if OUT="$(create "$@" 2>&1)"; then fail "$what: not refused"; fi
  expect "$what" "$OUT" "$pattern"
}

setup_case() { # an empty folder, git identity and QMD settings for one case
  WORK="$TMP/$1"
  mkdir -p "$WORK/home/cache/qmd" "$WORK/home/config" "$MODELS"
  ln -s "$MODELS" "$WORK/home/cache/qmd/models" # don't download models again
  printf '[user]\n\tname = Test\n\temail = test@example.invalid\n' > "$WORK/home/gitconfig"
  export GIT_CONFIG_GLOBAL="$WORK/home/gitconfig"
  export XDG_CACHE_HOME="$WORK/home/cache" XDG_CONFIG_HOME="$WORK/home/config"
  unset QMD_CONFIG_DIR INDEX_PATH # they would override the two above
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
  # Another QMD project, whose update command must never run.
  mkdir notes
  echo '# Notes' > notes/a.md
  qmd collection add "$WORK/notes" --name notes
  qmd collection update-cmd notes "touch '$WORK/other-project-updated'"
  create demo > create.log 2>&1 || { cat create.log; fail "create failed"; }
  cat create.log
  local root="$WORK/demo-planning" tree out staging url option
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
  expect "search after commit" "$(cd "$root" && qmd search quokka)" '2000-01-01-note.md'
  expect "search from a worktree" "$(cd "$tree" && qmd search quokka)" '2000-01-01-note.md'

  # QMD's MCP server, started in the planning repo, serves only this project.
  out="$(cd "$root" && printf '%s\n' \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"status","arguments":{}}}' | qmd mcp 2>/dev/null)"
  expect "MCP status" "$out" 'Collections: 1\\n *- demo-planning:'

  # Neither creating the project nor committing in it touched the other one.
  [ ! -e other-project-updated ] || fail "another QMD project's update command ran"
  expect "global index" "$(qmd collection list)" 'Collections (1)'
  qmd update # the check above means something only if the command works
  [ -e other-project-updated ] || fail "the other project's update command never runs"

  # The default run uses the installer of the default release.
  if [ -z "$BMAD_REF" ]; then
    expect "BMad release" "$(cat create.log)" 'installing BMad Method v7.3.0 with installer 7.3.0'
    expect "BMad skills" "$(cat "$root/skills-lock.json")" '"ref": "v7.3.0"'
  fi

  # Refusals leave nothing behind.
  refused "existing folder" 'already exists' demo
  mkdir elsewhere
  refused "inside a repo" 'inside another git repo' other --dir "$root"
  refused "bad name" 'must be lowercase' Bad.Name --dir elsewhere
  expect "missing value" "$("$TEST_BASH" "$REPO/new-project.sh" x --dir 2>&1 || true)" 'needs a value'
  expect "old BMad" "$("$TEST_BASH" "$REPO/new-project.sh" x --dir elsewhere --bmad-ref v6.12.4 2>&1 || true)" 'too old'
  for url in https://user:FAKE@example.invalid/p.git https://FAKE@example.invalid/p.git HTTP://user:FAKE@example.invalid https://user:p/FAKE@example.invalid/p.git; do
    for option in --code-remote --planning-remote; do
      refused "credentials in $option" "$option URL has a username, password or token" leaky --dir elsewhere "$option" "$url"
      case "$OUT" in *FAKE*) fail "the error for $option shows the credentials" ;; esac
    done
  done
  # An @ in the path and a port aren't credentials: these get as far as the name check.
  for url in https://example.invalid/@you/p.git https://example.invalid:8443/p.git 'https://[::1]:8443/p.git' ssh://git@example.invalid/p.git; do
    refused "allowed URL $url" 'must be lowercase' Bad.Name --dir elsewhere --planning-remote "$url"
  done
  [ -z "$(ls -A elsewhere)" ] || fail "a refused run left files behind"
}

case_existing() { # an existing code repo whose default branch isn't main
  setup_case existing
  git init --quiet -b trunk src
  echo hi > src/a.txt
  git -C src add a.txt
  git -C src commit --quiet -m one
  git -C src branch team/other
  git clone --quiet --bare src code.git
  git -C src remote add origin "$WORK/code.git"
  git init --quiet --bare -b main planning.git
  create full --code-remote "$WORK/code.git" --planning-remote "$WORK/planning.git"
  local root="$WORK/full-planning"
  check_project "$root" full trunk
  expect "upstream" "$(git -C "$root/repos/full.git/trunk" status -sb)" 'origin/trunk'
  git -C "$root" push --quiet -u origin main
  only_trunk "$root/repos/full.git"

  # A branch that moved on the remote opens at its latest commit.
  git -C src checkout --quiet team/other
  echo new > src/b.txt
  git -C src add b.txt
  git -C src commit --quiet -m two
  git -C src push --quiet origin team/other
  documented_branch_steps "$root" > branch.sh
  (cd "$root" && bash -e "$WORK/branch.sh")
  [ -f "$root/repos/full.git/team-other/b.txt" ] || fail "existing branch opened at an old commit"
  expect "existing branch upstream" "$(git -C "$root/repos/full.git/team-other" status -sb)" '^## team/other\.\.\.origin/team/other$'

  # The generated README works on another machine (here, another folder).
  mkdir machine2
  cd machine2
  sed -n '/^```bash/,/^```/p' "$root/README.md" | sed '/^```/d' > setup.sh
  bash -e setup.sh
  [ -f full-planning/repos/full.git/trunk/a.txt ] || fail "README setup did not check out the code"
  only_trunk full-planning/repos/full.git
  expect "search on another machine" "$(cd full-planning && qmd search worktree)" 'full-planning/'

  # A moved project works again after the README's steps.
  mv full-planning moved
  git -C moved/repos/full.git worktree repair "$PWD/moved/repos/full.git/trunk"
  rm -rf moved/.qmd
  moved/scripts/update_qmd.sh
  git -C moved/repos/full.git/trunk status >/dev/null || fail "moved worktree is broken"
  expect "index after a move" "$(cd moved && qmd collection show full-planning)" "$PWD/moved"

  # If the remote's default branch is missing, don't start an unrelated history.
  git -C "$WORK/code.git" symbolic-ref HEAD refs/heads/gone
  refused "missing default branch" 'failed while creating the code repo' broken --code-remote "$WORK/code.git"
  [ -z "$(git -C broken-planning/repos/broken.git for-each-ref refs/heads)" ] || fail "made a starter commit beside existing branches"
}
only_trunk() { # only_trunk BARE_REPO
  [ "$(git -C "$1" for-each-ref --format='%(refname)' refs/heads)" = refs/heads/trunk ] || fail "$1 has extra local branches"
}
documented_branch_steps() { # the steps in the generated AGENTS.md, for branch team/other
  sed -n '/already exists on the remote/,/^  ```$/p' "$1/AGENTS.md" | sed -e '1,2d' -e '/^  ```$/d' -e 's|<branch>|team/other|g' -e 's|<folder>|team-other|g'
}

case_empty() { # a code remote with no commits yet, and two agents
  setup_case empty
  git init --quiet --bare -b main code.git
  create blank --code-remote "$WORK/code.git" --planning-remote git@example.invalid:you/p.git --agents claude-code,codex
  check_project "$WORK/blank-planning" blank main
  expect "SSH remote" "$(git -C "$WORK/blank-planning" remote get-url origin)" '^git@example.invalid:you/p.git$'
  git -C "$WORK/blank-planning/repos/blank.git/main" push --quiet -u origin main
}

case_early() { # mistakes are caught before anything is created
  setup_case early
  mkdir out bin
  # A stand-in QMD, so that any version can be tried.
  printf '#!/bin/sh\necho "$FAKE_QMD"\n' > bin/qmd
  chmod +x bin/qmd
  local real_path=$PATH version root
  export FAKE_QMD PATH="$WORK/bin:$PATH"
  for version in 2.6.2 2.5.10 1.9.9 0.9.0; do
    FAKE_QMD="qmd $version (abc1234)"
    refused "QMD $version" "QMD $version is too old; 2.6.3 or newer" app --dir out
  done
  FAKE_QMD='something else'
  refused "unreadable QMD version" 'QMD 2.6.3 or newer' app --dir out
  # New enough: these get past the QMD check, to the unknown agent.
  for version in 2.6.3 2.10.0 3.0.0; do
    FAKE_QMD="qmd $version"
    refused "QMD $version" 'nosuchagent' app --dir out --agents nosuchagent
  done
  PATH=$real_path

  refused "unknown agents" 'unknown coding agent in --agents: nosuchagent, Other One\. For all IDs' app --dir out --agents 'claude-code, nosuchagent,Other One'
  case "$OUT" in *'==>'*) fail "the unknown agent was found too late" ;; esac
  refused "no agents" '--agents needs' app --dir out --agents ,
  [ -z "$(ls -A out)" ] || fail "a refused run left files behind"

  # Relative remotes are recorded as absolute paths. Agents can go by their
  # display names, as in BMad's installer.
  git init --quiet --bare -b main code.git
  git init --quiet --bare -b main planning.git
  create paths --dir out --code-remote ./code.git --planning-remote planning.git --agents 'Claude Code'
  root="$WORK/out/paths-planning"
  check_project "$root" paths main
  [ "$(git -C "$root/repos/paths.git" remote get-url origin)" = "$WORK/code.git" ] || fail "the code remote isn't absolute"
  [ "$(git -C "$root" remote get-url origin)" = "$WORK/planning.git" ] || fail "the planning remote isn't absolute"
  expect "code path in README" "$(cat "$root/README.md")" "git clone --bare --single-branch $WORK/code.git "
  expect "planning path in README" "$(cat "$root/README.md")" "git clone $WORK/planning.git "
  git -C "$root" push --quiet -u origin main
}

if [ $# -eq 2 ] && [ "$1" = --case ]; then
  TMP=$TMP_ROOT "case_$2"
  exit 0
fi

TMP_ROOT="$(mktemp -d)"
export TMP_ROOT TEST_BASH BMAD_REF
trap 'rm -rf "$TMP_ROOT"' EXIT
pids='' failed=0
for name in new existing empty early; do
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
