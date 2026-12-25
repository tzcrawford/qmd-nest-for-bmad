#!/usr/bin/env bash
# End-to-end tests: create real projects in a temp folder and check them.
# Uses its own git identity and QMD settings. Needs network access for BMad.
#   tests/run.sh                    all cases, in parallel
#   TEST_BASH=/path/to/bash ...     run the scripts with another bash
#   TEST_JOBS=2 ...                 run this many cases at once, on a small machine
#   BMAD_REF=main ...               test another BMad Method release or branch
#                                   (default: the one new-project.sh defaults to)
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_BASH="${TEST_BASH:-bash}"
BMAD_REF="${BMAD_REF:-}"
TEST_JOBS="${TEST_JOBS:-10}"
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

release() { # release VERSION: unpacks that release's own scripts to $WORK/VERSION
  git -C "$REPO" rev-parse --quiet --verify "refs/tags/$1" >/dev/null || fail "this clone has no tag $1. Run: git fetch --tags --unshallow"
  mkdir "$WORK/$1"
  git -C "$REPO" archive "$1" | tar -xf - -C "$WORK/$1"
}
update() { "$TEST_BASH" "$TOOL/update-project.sh" "$@"; }
TOOL=$REPO
not_updated() { # not_updated DESCRIPTION PATTERN ROOT ARGS...: exits non-zero with PATTERN, and changes nothing
  local what=$1 pattern=$2 root=$3 before
  shift 3
  before="$(state "$root")"
  if OUT="$(update "$root" "$@" 2>&1)"; then fail "$what: not refused"; fi
  expect "$what" "$OUT" "$pattern"
  [ "$(state "$root")" = "$before" ] || fail "$what: something changed"
}
state() { # state ROOT [PATH...]: every file outside .git and repos/, with its checksum
  local root=$1
  shift
  (cd "$root" && find "${@:-.}" \( -name .git -o -path ./repos \) -prune -o -type f -exec cksum {} + | sort)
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
  code_is_separate "$root" "$name"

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

code_is_separate() { # code_is_separate ROOT NAME: no code in the planning repo or in QMD
  local indexed
  [ -z "$(git -C "$1" ls-files repos)" ] || fail "$2: the planning repo tracks code"
  indexed="$(cd "$1" && qmd ls "$2-planning")"
  expect "$2: indexed docs" "$indexed" '/memory/.*project-setup.md'
  if printf '%s\n' "$indexed" | grep 'qmd://' | grep -v -e "^ *qmd://$2-planning/memory/" -e " qmd://$2-planning/memory/" -e " qmd://$2-planning/_bmad-output/"; then
    fail "$2: QMD indexed something else"
  fi
}

block() { # block FILE TEXT: the first bash block after the line with TEXT, unindented
  awk -v text="$2" '
    index($0, text) { found = 1 }
    found && inside && /^ *```$/ { exit }
    found && inside { sub(/^ +/, ""); print }
    found && /^ *```bash$/ { inside = 1 }' "$1"
}
inline() { # inline FILE TEXT: the git commands inside the line with TEXT
  grep -F -- "$2" "$1" | grep -o '`git [^`]*`' | tr -d '`'
}
follow() { # follow DIR SED_SCRIPT: runs the commands on stdin in DIR, after filling them in
  local commands
  commands="$(sed "$2")"
  [ -n "$commands" ] || fail "no commands found to follow in $1"
  printf '%s\n' "$commands" > "$WORK/follow.sh"
  (cd "$1" && bash -e "$WORK/follow.sh") || fail "these documented commands failed: $commands"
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
  git --git-dir="$root/repos/demo.git" worktree add --quiet --no-track -b feature "$root/repos/demo.git/feature" main
  tree="$root/repos/demo.git/feature"
  out="$(cd "$tree" && uv run --no-cache "$root/_bmad/scripts/resolve_config.py" --key core.project_name --key core.output_folder)"
  expect "config from a worktree" "$out" '"demo"'
  echo 'print("hi")' > "$tree/app.py"
  expect "text search in a worktree" "$(block "$root/AGENTS.md" 'Code is kept out of QMD' | sed -e 's|<branch>|feature|' -e 's|<text>|print|' | (cd "$root" && bash -e))" '^app.py:'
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
  [ -z "$(git -C planning.git for-each-ref)" ] || fail "the script pushed the planning repo"
  [ "$(git -C code.git rev-parse trunk)" = "$(git -C src rev-parse trunk)" ] || fail "the script pushed the code repo"
  expect "upstream" "$(git -C "$root/repos/full.git/trunk" status -sb)" 'origin/trunk'
  git -C "$root" push --quiet -u origin main
  only_trunk "$root/repos/full.git"
  asks_first "$root" '`trunk`'

  # A branch that moved on the remote opens at its latest commit.
  git -C src checkout --quiet team/other
  echo new > src/b.txt
  git -C src add b.txt
  git -C src commit --quiet -m two
  git -C src push --quiet origin team/other
  block "$root/AGENTS.md" 'already exists on the remote' | follow "$root" "$OTHER_BRANCH"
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
  inline moved/README.md 'If you move or rename' | follow moved "s|<absolute-path-to-each-worktree>|$PWD/moved/repos/full.git/trunk|"
  rm -rf moved/.qmd
  moved/scripts/update_qmd.sh
  git -C moved/repos/full.git/trunk status >/dev/null || fail "moved worktree is broken"
  expect "index after a move" "$(cd moved && qmd collection show full-planning)" "$(cd moved && pwd -P)"

  # If the remote's default branch is missing, don't start an unrelated history.
  git -C "$WORK/code.git" symbolic-ref HEAD refs/heads/gone
  refused "missing default branch" 'failed while creating the code repo' broken --code-remote "$WORK/code.git"
  [ -z "$(git --git-dir=broken-planning/repos/broken.git for-each-ref refs/heads)" ] || fail "made a starter commit beside existing branches"
}
asks_first() { # asks_first ROOT LIST: AGENTS.md has LIST on a line of its own, under Pushing
  local line
  line="$(awk '/^## / { inside = ($0 == "## Pushing") } inside && /^`/' "$1/AGENTS.md")"
  [ "$line" = "$2" ] || fail "the ask-first list is '$line' instead of '$2'"
}
only_trunk() { # only_trunk BARE_REPO
  [ "$(git --git-dir="$1" for-each-ref --format='%(refname)' refs/heads)" = refs/heads/trunk ] || fail "$1 has extra local branches"
}
OTHER_BRANCH='s|<branch>|team/other|g; s|<folder>|team-other|g'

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
  local real_path=$PATH version root branch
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
  # If the installer can't run, its own error is shown.
  printf '#!/bin/sh\necho "npm error: no network" >&2\nexit 1\n' > bin/npx
  chmod +x bin/npx
  refused "failing installer" "can't run the BMad installer" app --dir out
  expect "failing installer" "$OUT" '^npm error: no network$'
  rm bin/npx
  PATH=$real_path

  refused "unknown agents" 'unknown coding agent in --agents: nosuchagent, Other One\. For all IDs' app --dir out --agents 'claude-code, nosuchagent,Other One'
  case "$OUT" in *'==>'*) fail "the unknown agent was found too late" ;; esac
  refused "no agents" '--agents needs' app --dir out --agents ,
  refused "empty ask-first list" 'needs at least one branch' app --dir out --ask-before-push ''
  refused "ask-first list of commas" 'needs at least one branch' app --dir out --ask-before-push ' , '
  for branch in 'a b' x..y '*-*' 'main,a~b'; do
    refused "ask-first list $branch" 'invalid branch name or pattern' app --dir out --ask-before-push "$branch"
  done
  for branch in -x 'a`b'; do
    refused "ask-first list $branch" "can't use this branch name" app --dir out --ask-before-push "$branch"
  done
  [ -z "$(ls -A out)" ] || fail "a refused run left files behind"

  # Relative remotes are recorded as absolute paths. Agents can go by their
  # display names, as in BMad's installer.
  git init --quiet --bare -b main code.git
  git init --quiet --bare -b main planning.git
  create paths --dir out --code-remote ./code.git --planning-remote planning.git --agents 'Claude Code' --ask-before-push '*'
  root="$WORK/out/paths-planning"
  check_project "$root" paths main
  asks_first "$root" '`*`'
  [ "$(git --git-dir="$root/repos/paths.git" remote get-url origin)" = "$WORK/code.git" ] || fail "the code remote isn't absolute"
  [ "$(git -C "$root" remote get-url origin)" = "$WORK/planning.git" ] || fail "the planning remote isn't absolute"
  expect "code path in README" "$(cat "$root/README.md")" "git clone --bare --single-branch $WORK/code.git "
  expect "planning path in README" "$(cat "$root/README.md")" "git clone $WORK/planning.git "
  git -C "$root" push --quiet -u origin main
}

git3_defaults() { # what Git's BreakingChanges page plans for 3.0. Older versions ignore these
  git config --global safe.bareRepository explicit
  export GIT_DEFAULT_HASH=sha256 GIT_DEFAULT_REF_FORMAT=reftable
}

case_git3() { # Git 3.0's defaults, with an existing code repo: every documented command
  setup_case git3
  git init --quiet -b main src
  echo hi > src/a.txt
  git -C src add a.txt
  git -C src commit --quiet -m one
  git -C src branch team/other
  git -C src branch their-branch
  git clone --quiet --bare src code.git
  git init --quiet --bare -b main planning.git
  git3_defaults
  if git -C code.git rev-parse >/dev/null 2>&1; then echo "note: this git is too old for safe.bareRepository"; fi
  create app --code-remote "$WORK/code.git"
  local root="$WORK/app-planning" code name
  code="$root/repos/app.git"
  check_project "$root" app main

  # README.md, whose example is called my-app
  name='s|my-app|app|g'
  block "$REPO/README.md" '**Start a feature.**' | follow "$root" "$name"
  [ -f "$code/new-login/a.txt" ] || fail "no worktree for a new feature"
  block "$REPO/README.md" '**Open a branch that already exists' | follow "$root" "$name"
  expect "a teammate's branch" "$(git -C "$code/their-branch" status -sb)" 'origin/their-branch'
  block "$REPO/README.md" '**Search the code.**' | follow "$root" "$name; s|session|hi|"
  block "$REPO/README.md" '**Clean up after a merge:**' | follow "$root" "$name"
  [ ! -e "$code/new-login" ] || fail "the feature's worktree is still there"

  # The generated AGENTS.md
  block "$root/AGENTS.md" 'Each feature gets its own branch' | follow "$root" 's|<branch>|two|g'
  block "$root/AGENTS.md" 'already exists on the remote' | follow "$root" "$OTHER_BRANCH"
  inline "$root/AGENTS.md" 'first bring local' | follow "$root" ''
  inline "$root/AGENTS.md" 'After a branch is merged' | follow "$root" 's|<branch>|two|g'
  [ -d "$code/team-other" ] && [ ! -e "$code/two" ] || fail "AGENTS.md's worktree commands went wrong"

  # The generated workspace.md: its two commands for new branches, then the one for existing ones
  git --git-dir="$code" worktree remove "$code/team-other"
  git --git-dir="$code" branch --quiet -D team/other
  inline "$root/_bmad/custom/workspace.md" '**Creating it:**' > creating
  expect "workspace.md commands" "$(wc -l < creating)" '^ *3$'
  sed -n 1p creating | follow "$root" "s|{project-root}|$root|g; s|<branch>|three|g"
  sed 1d creating | follow "$root" "s|{project-root}|$root|g; $OTHER_BRANCH"
  [ -d "$code/three" ] && [ -d "$code/team-other" ] || fail "workspace.md's worktree commands went wrong"

  # The generated README.md, on another machine and after a move
  git init --quiet --bare -b main --object-format=sha1 copy.git
  git -C "$root" push --quiet "$WORK/copy.git" main 2>/dev/null || fail "can't push the planning repo"
  mkdir machine2
  block "$root/README.md" 'Setup on another machine' | follow machine2 "s|<planning-repo-url>|$WORK/copy.git|"
  mv machine2/app-planning moved
  inline moved/README.md 'If you move or rename' | follow moved "s|<absolute-path-to-each-worktree>|$WORK/moved/repos/app.git/main|"
  git -C moved/repos/app.git/main status >/dev/null || fail "moved worktree is broken"
}

case_git3new() { # Git 3.0's defaults, starting from nothing and from an empty remote
  setup_case git3new
  local repo
  for repo in code new-code new-planning; do git init --quiet --bare -b main --object-format=sha1 "$repo.git"; done
  git3_defaults
  create fresh
  check_project "$WORK/fresh-planning" fresh main
  # Both new repos can be pushed to a host that accepts only SHA-1.
  git -C "$WORK/fresh-planning" push --quiet "$WORK/new-planning.git" main || fail "can't push the new planning repo"
  git -C "$WORK/fresh-planning/repos/fresh.git/main" push --quiet "$WORK/new-code.git" main || fail "can't push the new code repo"
  create blank --code-remote "$WORK/code.git"
  check_project "$WORK/blank-planning" blank main
  git -C "$WORK/blank-planning/repos/blank.git/main" push --quiet -u origin main || fail "can't push to the empty remote"
}

case_team() { # a teammate pulls, and two sessions commit at once
  setup_case team
  git init --quiet --bare -b main planning.git
  create team --planning-remote "$WORK/planning.git" --ask-before-push 'main, release/*,a&b' > create.log
  expect "who sees planning docs" "$(cat create.log)" 'Agents push planning docs'
  local root="$WORK/team-planning" round session sessions
  asks_first "$root" '`main`, `release/*`, `a&b`'
  expect "push rules for BMad" "$(cat "$root/_bmad/custom/workspace.md")" '"Pushing" in `{project-root}/AGENTS.md`'
  block "$root/AGENTS.md" '**This repo:** push' | follow "$root" ''
  git clone --quiet planning.git mate
  (cd mate && scripts/update_qmd.sh && git config core.hooksPath .githooks)

  note "$root" quokka
  git -C "$root" push --quiet
  git -C mate pull --quiet --ff-only
  found mate quokka "a fast-forward pull"

  note "$root" wombat
  git -C "$root" push --quiet
  note mate numbat
  git -C mate pull --quiet --no-rebase --no-edit
  found mate wombat "a merge pull"
  git -C mate push --quiet

  git -C "$root" pull --quiet --ff-only
  note "$root" bilby
  git -C "$root" push --quiet
  note mate potoroo
  git -C mate pull --quiet --rebase
  found mate bilby "a rebase pull"
  found mate potoroo "a rebase pull, for the teammate's own note"

  # A rejected push, as AGENTS.md says, while another session has unsaved edits
  git -C mate push --quiet
  note "$root" dingo
  echo unsaved >> "$root/README.md"
  if git -C "$root" push --quiet origin main 2>/dev/null; then fail "the push wasn't rejected"; fi
  block "$root/AGENTS.md" 'If the push is rejected' | follow "$root" ''
  [ "$(git -C "$root" rev-parse main)" = "$(git -C planning.git rev-parse main)" ] || fail "the second push didn't work"
  expect "teammate's commit after a rejected push" "$(git -C planning.git log --format=%s main)" '^Add potoroo$'
  expect "own commit after a rejected push" "$(git -C planning.git log --format=%s main)" '^Add dingo$'
  [ "$(tail -n 1 "$root/README.md")" = unsaved ] || fail "the merge lost another session's edits"

  # The same, but the merge conflicts
  git -C mate pull --quiet --ff-only
  echo theirs > mate/memory/2000-01-01-dingo.md
  git -C mate commit --quiet -am theirs
  git -C mate push --quiet
  echo ours > "$root/memory/2000-01-01-dingo.md"
  git -C "$root" commit --quiet -m ours -- memory
  block "$root/AGENTS.md" 'If the push is rejected' > again.sh
  if (cd "$root" && bash -e "$WORK/again.sh") >/dev/null 2>&1; then fail "the merge didn't conflict"; fi
  git -C "$root" rev-parse --quiet --verify MERGE_HEAD >/dev/null || fail "no merge to abort"
  inline "$root/AGENTS.md" 'If the merge conflicts' | follow "$root" ''
  if git -C "$root" rev-parse --quiet --verify MERGE_HEAD >/dev/null; then fail "the merge is still in progress"; fi
  [ "$(git -C "$root" log -1 --format=%s)" = ours ] || fail "the local commit is gone"
  [ "$(tail -n 1 "$root/README.md")" = unsaved ] || fail "the abort lost another session's edits"
  git -C "$root" checkout --quiet README.md

  # Two sessions commit at once, as AGENTS.md says. The first round runs the
  # hook too. The others skip it, because it leaves less time for a collision.
  block "$root/AGENTS.md" 'Commit in this repo.' > commit.txt
  for round in 0 1 2 3 4 5 6 7 8 9; do
    sessions=''
    for session in a b; do
      echo "# session$session$round" > "$root/memory/2000-02-0$round-$session.md"
      commit_as_documented "$root" "memory/2000-02-0$round-$session.md" "round-$session$round" &
      sessions="$sessions $!"
    done
    for session in $sessions; do wait "$session" || fail "a session couldn't commit"; done
    git -C "$root" config core.hooksPath /dev/null
  done
  for session in a b; do
    found "$root" "session${session}0" "two commits at once"
    for round in 0 1 2 3 4 5 6 7 8 9; do
      [ "$(git -C "$root" log --format= --name-only --grep="^round-$session$round\$")" = "memory/2000-02-0$round-$session.md" ] ||
        fail "the commit round-$session$round has other files, or is missing"
    done
  done
  [ -z "$(git -C "$root" status --porcelain)" ] || fail "something wasn't committed"
}
note() { # note ROOT WORD: commits a note with WORD in it
  printf '# Note\n\n%s\n' "$2" > "$1/memory/2000-01-01-$2.md"
  git -C "$1" add memory
  git -C "$1" commit --quiet -m "Add $2"
}
found() { # found ROOT WORD WHEN
  expect "search after $3" "$(cd "$1" && qmd search "$2")" "$2"
}
commit_as_documented() { # commit_as_documented ROOT FILE MESSAGE
  sed -e "s|<files>|$2|g" -e "s|<message>|$3|" commit.txt > "commit-$3.sh"
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if (cd "$1" && bash -e "$WORK/commit-$3.sh") 2> "commit-$3.err"; then return 0; fi
    grep 'index.lock' "commit-$3.err" >/dev/null || { cat "commit-$3.err"; return 1; }
    sleep 0.$((RANDOM % 5 + 1))
  done
  return 1
}

case_noindex() { # the search index can't be finished: the project is still good
  setup_case noindex
  mkdir bin
  printf '#!/bin/sh\n[ "$1" != embed ] || { echo "no model" >&2; exit 1; }\nexec "%s" "$@"\n' "$(command -v qmd)" > bin/qmd
  chmod +x bin/qmd
  local out root="$WORK/half-planning" real_path=$PATH
  PATH="$WORK/bin:$PATH"
  out="$(create half 2>&1)" || fail "a failed index made the whole run fail: $out"
  PATH=$real_path
  expect "project reported" "$out" "^Created $root\$"
  expect "how to finish" "$out" '^ *scripts/update_qmd.sh$'
  case "$out" in *"To start over"*|*delete*) fail "the user is told to delete a good project" ;; esac
  (cd "$root" && scripts/update_qmd.sh) || fail "the printed command doesn't finish the index"
  check_project "$root" half main
}

case_update() { # projects from v0.1.1, which recorded no version
  setup_case update
  release v0.1.1
  "$TEST_BASH" v0.1.1/new-project.sh old --planning-remote git@example.invalid:you/p.git ${BMAD_REF:+--bmad-ref "$BMAD_REF"}
  local root="$WORK/old-planning" version before records out
  version="$(cat "$REPO/templates/.template-version.tmpl")"
  cp -R "$root" conflict
  cp -R "$root" removed

  # An edit on the line above one that the templates changed, and others far from it
  edit "$root/AGENTS.md" 's/^   - A hook reindexes QMD/   - My hook reindexes QMD/'
  edit "$root/AGENTS.md" 's/^# old workspace$/# My workspace/'
  edit "$root/_bmad/custom/workspace.md" 's/^- \*\*Subagents\*\* get/- **Helpers** get/'
  edit "$root/_bmad-output/status.md" 's/^- None yet\.$/- Mine?/'
  not_updated "uncommitted edits" 'uncommitted changes' "$root" --from 0.1.1
  git -C "$root" commit --quiet -am "My edits"
  touch "$root/untracked"
  not_updated "an untracked file" 'uncommitted changes' "$root" --from 0.1.1
  rm "$root/untracked"
  not_updated "no version" "doesn't say which templates it has" "$root"
  not_updated "a wrong version" "can't find the templates of version 9.9.9" "$root" --from 9.9.9
  not_updated "a branch as version" "can't find the templates" "$root" --from main
  not_updated "the code repo" 'has no code repo' "$root/repos/old.git/main" --from 0.1.1

  before="$(git -C "$root" rev-parse HEAD)" records="$(state "$root" memory _bmad-output)"
  out="$(update "$root" --from 0.1.1)"
  case "$out" in *'<<<<<<<'*|*'left alone'*) fail "a clean update reports problems: $out" ;; esac
  expect "warning about pushes" "$out" 'agents now push planning docs'
  [ "$(git -C "$root" rev-parse HEAD)" = "$before" ] || fail "the update committed"
  expect "uncommitted changes" "$(git -C "$root" status --porcelain)" '^ M AGENTS.md$'
  [ "$(state "$root" memory _bmad-output)" = "$records" ] || fail "the update changed the records"
  [ "$(cat "$root/.template-version")" = "$version" ] || fail "wrong version recorded"
  expect "my heading" "$(cat "$root/AGENTS.md")" '^# My workspace$'
  expect "my hook, then the new step" "$(sed -n '/^   - My hook/{n;p;}' "$root/AGENTS.md")" '^3\. Push this repo'
  expect "my helpers" "$(cat "$root/_bmad/custom/workspace.md")" '^- \*\*Helpers\*\* get'
  expect "new rules for BMad" "$(cat "$root/_bmad/custom/workspace.md")" '^- \*\*Pushing:\*\*'
  asks_first "$root" '`main`'
  # Apart from those edits, it's what a new project would have.
  create fresh --planning-remote git@example.invalid:you/p.git
  edit "$root/AGENTS.md" 's/^   - My hook/   - A hook/; s/^# My workspace$/# old workspace/'
  edit "$root/_bmad/custom/workspace.md" 's/\*\*Helpers\*\*/**Subagents**/'
  for file in .template-version .gitignore .githooks/post-commit .githooks/post-merge AGENTS.md README.md _bmad/custom/workspace.md scripts/update_qmd.sh; do
    [ "$(sed 's/fresh/old/g' "fresh-planning/$file")" = "$(cat "$root/$file")" ] || fail "$file differs from a new project's"
  done
  git -C "$root" add -A
  git -C "$root" commit --quiet -m "Update from the templates"
  check_project "$root" old main

  # Both changed the same line
  edit conflict/AGENTS.md "s/^3\. Don't push either repo.*/3. Push whenever you like./"
  git -C conflict commit --quiet -am "My rule"
  out="$(update conflict --from v0.1.1)"
  expect "list of conflicts" "$out" '^  AGENTS.md$'
  expect "my side" "$(sed -n '/^<<<<<<< /,/^=======$/p' conflict/AGENTS.md)" 'Push whenever you like'
  expect "the templates' side" "$(sed -n '/^=======$/,/^>>>>>>> /p' conflict/AGENTS.md)" 'Push this repo'
  [ "$(grep -c '^<<<<<<<' conflict/AGENTS.md)" = 1 ] || fail "more than one conflict"

  # Deleted, renamed and replaced files stay that way
  git -C removed rm --quiet _bmad/custom/workspace.md
  git -C removed mv README.md ABOUT.md
  mv removed/AGENTS.md removed/RULES.md
  ln -s RULES.md removed/AGENTS.md
  git -C removed add -A
  git -C removed commit --quiet -m "My layout"
  before="$(state removed ./RULES.md ./ABOUT.md)"
  out="$(update removed --from 0.1.1)"
  for file in _bmad/custom/workspace.md AGENTS.md; do
    expect "files left alone" "$(printf '%s\n' "$out" | sed -n '/left alone/,/^$/p')" "^  $file\$"
  done
  [ ! -e removed/README.md ] && [ ! -e removed/_bmad/custom/workspace.md ] || fail "a deleted file came back"
  [ -L removed/AGENTS.md ] && [ "$(state removed ./RULES.md ./ABOUT.md)" = "$before" ] || fail "a renamed file changed"
}
edit() { # edit FILE SED_SCRIPT: like sed -i, which differs between Linux and macOS
  sed "$2" "$1" > "$WORK/edit.tmp"
  if cmp -s "$1" "$WORK/edit.tmp"; then fail "the edit of $1 changed nothing"; fi
  cat "$WORK/edit.tmp" > "$1"
}

case_updatenew() { # a project from v0.1.0, and projects that recorded their version
  setup_case updatenew
  release v0.1.0
  "$TEST_BASH" v0.1.0/new-project.sh first ${BMAD_REF:+--bmad-ref "$BMAD_REF"}
  not_updated "no version" "doesn't say which templates it has" first-planning
  not_updated "a wrong version" "can't find the templates" first-planning --from 0.0.9
  # The templates of the records changed after v0.1.0, but the records must not.
  local records
  records="$(state first-planning memory _bmad-output)"
  update first-planning --from 0.1.0
  [ "$(state first-planning memory _bmad-output)" = "$records" ] || fail "the update changed the records"
  [ -x first-planning/.githooks/post-merge ] || fail "the new hook is missing, or can't run"
  git -C first-planning add -A
  git -C first-planning commit --quiet -m "Update from the templates"
  check_project "$WORK/first-planning" first main

  create listed --ask-before-push 'main,release/*'
  local root="$WORK/listed-planning" version out
  version="$(cat "$REPO/templates/.template-version.tmpl")"
  [ "$(git -C "$root" show HEAD:.template-version)" = "$version" ] || fail "the version isn't recorded"
  cp -R "$root" edited
  edit edited/AGENTS.md 's/^`main`, `release\/\*`$/`main`, `mine`/'
  git -C edited commit --quiet -am "My list"

  # A later release: this one is tagged, then the templates change.
  git clone --quiet --no-local "$REPO" tool 2>/dev/null
  (cd "$REPO" && tar -cf - --exclude ./.git .) | tar -xf - -C tool
  git -C tool add -A
  git -C tool commit --quiet --allow-empty -m "This release"
  git -C tool tag -f "v$version" >/dev/null
  echo 99.0.0 > tool/templates/.template-version.tmpl
  edit tool/templates/AGENTS.md.tmpl 's/^Ask before pushing these/Always ask before pushing these/'
  git -C tool rm --quiet templates/opencode.json.tmpl
  git -C tool commit --quiet -am "Next release"
  TOOL="$WORK/tool"
  for root in "$root" edited; do
    out="$(cd "$root" && update)"
    case "$out" in *'<<<<<<<'*) fail "the ask-first list conflicts: $out" ;; esac
    expect "new text" "$(cat "$root/AGENTS.md")" '^Always ask before pushing these'
    [ ! -e "$root/opencode.json" ] || fail "a file that the templates dropped is still there"
  done
  asks_first "$WORK/listed-planning" '`main`, `release/*`'
  asks_first edited '`main`, `mine`'

  # An older copy of the tool doesn't take a project back.
  git -C edited add -A
  git -C edited commit --quiet -m "Update from the templates"
  git -C tool tag v99.0.0
  expect "a second update" "$(update edited)" 'already up to date'
  [ -z "$(git -C edited status --porcelain)" ] || fail "a second update changed something"
  git -C tool checkout --quiet "v$version"
  not_updated "an older tool" "aren't older" edited
}

if [ $# -eq 2 ] && [ "$1" = --case ]; then
  TMP=$TMP_ROOT "case_$2"
  exit 0
fi

[ "$TEST_JOBS" -gt 0 ] 2>/dev/null || fail "TEST_JOBS must be a number above 0"
TMP_ROOT="$(mktemp -d)"
export TMP_ROOT TEST_BASH BMAD_REF
trap 'rm -rf "$TMP_ROOT"' EXIT
# Fetch BMad's installer once. Cases that did it at the same time would break
# each other's download. A refused run fetches it, and creates nothing.
(TMP=$TMP_ROOT; setup_case fetch; refused "fetching the installer" 'unknown coding agent' fetch --agents nosuchagent)

failed=0
set -- new existing empty early git3 git3new team noindex update updatenew
while [ $# -gt 0 ]; do
  pids='' running=0
  while [ $# -gt 0 ] && [ "$running" -lt "$TEST_JOBS" ]; do
    bash "${BASH_SOURCE[0]}" --case "$1" > "$TMP_ROOT/$1.log" 2>&1 &
    pids="$pids $1:$!" running=$((running + 1))
    shift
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
done
exit "$failed"
