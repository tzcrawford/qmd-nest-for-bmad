#!/usr/bin/env bash
# Create a planning repo with a code repo nested inside it. See README.md.
# Works with bash 3.2, which macOS ships.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: new-project.sh NAME [options]

Creates NAME-planning (the planning repo) and, inside it, repos/NAME.git (a bare
clone of the code repo) with a worktree for its default branch. Pushes nothing.

Options:
  --dir DIR              Create NAME-planning in DIR (default: current directory)
  --code-remote URL      Clone the code repo from here. Without it, or if the
                         remote is empty, the code repo starts with a README.
  --planning-remote URL  Set as origin of the planning repo
  --agents LIST          Coding agents that get the BMad skills, comma-separated
                         (default: claude-code). For all IDs, run:
                         npx bmad-method@7.3.0 --list-tools
  --ask-before-push LIST Code branches that agents must ask before pushing,
                         comma-separated. * matches any text, so 'main,release/*'
                         works, and '*' means every branch (default: the code
                         repo's default branch)
  --bmad-ref REF         BMad Method v7 release tag or branch (default: v7.3.0,
                         the version this was tested with). A release tag also
                         selects the installer of that version, if npm has it.
  -h, --help             Show this help

An http or https remote URL can't contain a username, password or token.
USAGE
}
die() { echo "new-project.sh: $*" >&2; exit 1; }
refuse_credentials() { # refuse_credentials OPTION URL
  local host
  case "$2" in
    [Hh][Tt][Tt][Pp]://*|[Hh][Tt][Tt][Pp][Ss]://*) ;;
    *) return 0 ;;
  esac
  host=${2#*://}
  host=${host%%[/?#]*}
  host=${host#\[*\]} # an IPv6 address
  # The URL ends up in the committed README.md. Don't print it here either.
  # Text after a colon that isn't a port is a password with a / ? or # in it.
  case "$host" in
    *@*|*:*[!0-9]*) die "the $1 URL has a username, password or token in it. Remove it, and use a git credential helper or an SSH URL" ;;
  esac
}
check_qmd() { # older releases may not support a project's own search index
  local needed=2.6.3 version major minor patch
  version="$(qmd --version 2>/dev/null | sed -n 's/^qmd \([0-9]*\.[0-9]*\.[0-9]*\).*/\1/p')" || true
  [ -n "$version" ] || die "can't tell which version of QMD is installed. QMD $needed or newer is required"
  IFS=. read -r major minor patch <<<"$version"
  [ $((major * 1000000 + minor * 1000 + patch)) -ge 2006003 ] ||
    die "QMD $version is too old; $needed or newer is required. To update it, run: npm install -g @tobilu/qmd"
}
check_agents() { # check_agents INSTALLER_VERSION: accepts what the installer accepts
  local listed unknown errors
  errors="$(mktemp)"
  if ! listed="$(npx --yes "bmad-method@$1" --list-tools </dev/null 2>"$errors")"; then
    cat "$errors" >&2
    rm -f "$errors"
    die "can't run the BMad installer; see the error above. To try it yourself, run: npx bmad-method@$1 --list-tools"
  fi
  rm -f "$errors"
  # Each line has an ID, a display name and a folder, with two or more spaces between.
  unknown="$(printf '%s\n' "$listed" | AGENTS="$AGENTS" awk -F '  +' '
    { known[tolower($1)] = 1; known[tolower($2)] = 1 }
    END {
      n = split(ENVIRON["AGENTS"], agents, ",")
      for (i = 1; i <= n; i++) {
        agent = agents[i]
        gsub(/^[ \t]+|[ \t]+$/, "", agent)
        if (agent != "" && !(tolower(agent) in known)) { printf "%s%s", separator, agent; separator = ", " }
      }
    }')"
  [ -z "$unknown" ] || die "unknown coding agent in --agents: $unknown. For all IDs, run: npx bmad-method@$1 --list-tools"
}
ask_first_list() { # ask_first_list LIST: prints it for AGENTS.md, as `a`, `b`
  local rest="$1," entry list=''
  while [ -n "$rest" ]; do
    entry="$(printf '%s' "${rest%%,*}" | sed 's/^ *//; s/ *$//')"
    rest=${rest#*,}
    [ -n "$entry" ] || continue
    # Git allows a backtick in a branch name, but it would break the Markdown.
    case "$entry" in -*|*\`*) die "--ask-before-push can't use this branch name: $entry" ;; esac
    git check-ref-format --refspec-pattern "refs/heads/$entry" ||
      die "--ask-before-push has an invalid branch name or pattern: $entry. A pattern can have one *"
    list="$list${list:+, }\`$entry\`"
  done
  [ -n "$list" ] || die "--ask-before-push needs at least one branch"
  printf '%s\n' "$list"
}
absolute_remote() { # absolute_remote URL: prints it, with a relative path made absolute
  case "$1" in
    ''|/*|*://*) printf '%s\n' "$1"; return ;;
  esac
  case "${1%%/*}" in
    *:*) printf '%s\n' "$1"; return ;; # host:path, for SSH
  esac
  if [ -d "$1" ]; then (CDPATH='' cd -- "$1" && pwd); else printf '%s\n' "$PWD/${1#./}"; fi
}

NAME='' DIR=. CODE_REMOTE='' PLANNING_REMOTE='' AGENTS=claude-code BMAD_REF=v7.3.0
ASK_BEFORE_PUSH='' ASK_FIRST=''
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --dir|--code-remote|--planning-remote|--agents|--ask-before-push|--bmad-ref)
      [ $# -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --dir) DIR=$2 ;;
        --code-remote) CODE_REMOTE=$2 ;;
        --planning-remote) PLANNING_REMOTE=$2 ;;
        --agents) AGENTS=$2 ;;
        # The comma keeps an empty list apart from no list.
        --ask-before-push) ASK_BEFORE_PUSH=$2, ;;
        --bmad-ref) BMAD_REF=$2 ;;
      esac
      shift 2 ;;
    -*) die "unknown option $1 (see --help)" ;;
    *) [ -z "$NAME" ] || die "unexpected argument $1"; NAME=$1; shift ;;
  esac
done

refuse_credentials --code-remote "$CODE_REMOTE"
refuse_credentials --planning-remote "$PLANNING_REMOTE"
[ -n "$NAME" ] || { usage >&2; exit 1; }
case "$AGENTS" in *[!\ ,]*) ;; *) die "--agents needs at least one coding agent" ;; esac
case "$NAME" in
  [!a-z0-9]*|*[!a-z0-9_-]*) die "NAME must be lowercase letters, digits, - and _" ;;
esac
case "$BMAD_REF" in v[0-6].*) die "BMad Method $BMAD_REF is too old; v7 is required" ;; esac
for tool in git npx uv qmd; do
  command -v "$tool" >/dev/null || die "$tool is not installed (see Requirements in README.md)"
done
if [ -n "$ASK_BEFORE_PUSH" ]; then ASK_FIRST="$(ask_first_list "$ASK_BEFORE_PUSH")"; fi
check_qmd
# Use the installer of the same release. Branches, and the few releases without
# an installer on npm, get the tested one.
INSTALLER=7.3.0
case "$BMAD_REF" in
  "v$INSTALLER") ;;
  v[0-9]*.[0-9]*.[0-9]*)
    if npm view "bmad-method@${BMAD_REF#v}" version >/dev/null 2>&1; then INSTALLER=${BMAD_REF#v}; fi ;;
esac
git var GIT_COMMITTER_IDENT >/dev/null 2>&1 || die "set git's user.name and user.email first"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLANNING="$NAME-planning"
[ -d "$DIR" ] || die "$DIR is not a directory"
ROOT="$(cd "$DIR" && pwd)/$PLANNING"
CODE="$ROOT/repos/$NAME.git"
[ ! -e "$ROOT" ] || die "$ROOT already exists"
if [ "$(git -C "$DIR" rev-parse --is-inside-work-tree 2>/dev/null)" = true ]; then
  die "$DIR is inside another git repo; choose a different --dir"
fi
CODE_REMOTE="$(absolute_remote "$CODE_REMOTE")"
PLANNING_REMOTE="$(absolute_remote "$PLANNING_REMOTE")"
check_agents "$INSTALLER"

STEP=''
step() { STEP=$1; echo "==> $1"; }
trap 'echo "new-project.sh: failed while $STEP. To start over, delete $ROOT" >&2' ERR

# Git 3.0 plans to use SHA-256 for new repos, but not every host accepts those.
FORMAT=sha1

step "creating the code repo"
mkdir -p "$ROOT/repos"
# Git 3.0 uses a bare repo only if --git-dir names it, so don't use git -C here.
if [ -n "$CODE_REMOTE" ]; then
  # Only the default branch: local copies of the others would go stale.
  git clone --bare --single-branch "$CODE_REMOTE" "$CODE"
  # A bare clone doesn't track remote branches until this is set.
  git --git-dir="$CODE" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
  git --git-dir="$CODE" fetch origin
else
  git init --quiet --bare -b main --object-format="$FORMAT" "$CODE"
fi
MAIN="$(git --git-dir="$CODE" symbolic-ref --short HEAD)"
NEW_CODE=''
if [ -z "$(git --git-dir="$CODE" for-each-ref refs/heads refs/remotes)" ]; then
  # Feature worktrees need a commit to branch from.
  NEW_CODE=yes
  SEED="$(mktemp -d)"
  # An empty remote may use another object format.
  git init --quiet -b "$MAIN" --object-format="$(git --git-dir="$CODE" rev-parse --show-object-format)" "$SEED"
  echo "# $NAME" > "$SEED/README.md"
  git -C "$SEED" add README.md
  git -C "$SEED" commit --quiet -m "Initial commit"
  git --git-dir="$CODE" fetch --quiet "$SEED" "$MAIN:$MAIN"
  rm -rf "$SEED"
fi
git --git-dir="$CODE" worktree add "$CODE/$MAIN" "$MAIN"
if [ -n "$CODE_REMOTE" ] && [ -z "$NEW_CODE" ]; then
  git -C "$CODE/$MAIN" branch --set-upstream-to="origin/$MAIN" "$MAIN"
fi

step "installing BMad Method $BMAD_REF with installer $INSTALLER"
git init --quiet -b main --object-format="$FORMAT" "$ROOT"
npx --yes "bmad-method@$INSTALLER" install --directory "$ROOT" --tools "$AGENTS" \
  --modules "core-tools#$BMAD_REF,method#$BMAD_REF" --yes --no-telemetry </dev/null
# The installer only adds skills. This does what "bmad setup" does in a chat.
BMAD_SKILL="$(find "$ROOT" -path "$ROOT/repos" -prune -o -path '*/skills/bmad/SKILL.md' -print | sed -n 1p)"
BMAD_SKILL="${BMAD_SKILL%/SKILL.md}"
ANSWERS="$(mktemp)"
cat > "$ANSWERS" <<'TOML'
[modules."method"]
"repo_topology" = "polyrepo"
[modules."core-tools"]
"design_system" = ""
TOML
SETUP="$(uv run --no-cache "$BMAD_SKILL/scripts/setup.py" --project-root "$ROOT" \
  --skill "$BMAD_SKILL" --module-answers "$ANSWERS" 2>&1)" || { echo "$SETUP" >&2; false; }
rm -f "$ANSWERS"
BMAD_VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$(dirname "$BMAD_SKILL")/bmod-method/bmod.toml" | sed -n 1p)"

step "writing the planning files"
[ -n "$ASK_FIRST" ] || ASK_FIRST="\`$MAIN\`"
quote() { printf '%s' "$1" | sed 's/[\\&|]/\\&/g'; }
fill() {
  sed -e "s|@@NAME@@|$(quote "$NAME")|g" \
      -e "s|@@PLANNING@@|$(quote "$PLANNING")|g" \
      -e "s|@@MAIN@@|$(quote "$MAIN")|g" \
      -e "s|@@DATE@@|$(date +%Y-%m-%d)|g" \
      -e "s|@@BMAD_VERSION@@|$(quote "$BMAD_VERSION")|g" \
      -e "s|@@CODE_REMOTE@@|$(quote "${CODE_REMOTE:-<code-repo-url>}")|g" \
      -e "s|@@PLANNING_REMOTE@@|$(quote "${PLANNING_REMOTE:-<planning-repo-url>}")|g" \
      -e "s|@@ASK_FIRST@@|$(quote "$ASK_FIRST")|g"
}
while IFS= read -r template; do
  out="$ROOT/$(printf '%s\n' "${template%.tmpl}" | fill)"
  mkdir -p "$(dirname "$out")"
  fill < "$HERE/templates/$template" > "$out"
  if [ -x "$HERE/templates/$template" ]; then chmod +x "$out"; fi
done < <(cd "$HERE/templates" && find . -name '*.tmpl' | sed 's|^\./||' | sort)

step "committing the planning repo"
if [ -n "$PLANNING_REMOTE" ]; then git -C "$ROOT" remote add origin "$PLANNING_REMOTE"; fi
git -C "$ROOT" add -A
git -C "$ROOT" commit --quiet -m "Set up planning repo with BMad Method $BMAD_VERSION and QMD"
# Set after the first commit, so the next step's indexing isn't done twice.
git -C "$ROOT" config core.hooksPath .githooks

step "indexing the docs in QMD"
# The project is complete without the index, so a failure here isn't fatal.
INDEXED=yes
"$ROOT/scripts/update_qmd.sh" || INDEXED=''

trap - ERR
cat <<DONE

Created $ROOT
  Planning docs  _bmad-output/ and memory/
  Code           repos/$NAME.git/$MAIN
  Search         qmd search "<keywords>", from anywhere inside

Nothing was pushed. Next, from that directory:
DONE
if [ -z "$INDEXED" ]; then
  echo "  - Finish the search index, which failed (see the error above):"
  echo "      scripts/update_qmd.sh"
fi
if [ -z "$PLANNING_REMOTE" ] || [ -z "$CODE_REMOTE" ]; then
  echo "  - Create the missing remote repos, empty, and put their URLs in README.md"
fi
cat <<'NOTE'
  - Check who can read the planning repo's remote. Agents push planning docs
    there without asking, so those people see them. To change when agents push,
    edit "Pushing" in AGENTS.md
NOTE
echo "  - Push the planning repo:"
[ -n "$PLANNING_REMOTE" ] || echo "      git remote add origin <planning-repo-url>"
echo "      git push -u origin main"
if [ -n "$NEW_CODE" ]; then
  echo "  - Push the code repo:"
  [ -n "$CODE_REMOTE" ] || echo "      git --git-dir=repos/$NAME.git remote add origin <code-repo-url>"
  echo "      git -C repos/$NAME.git/$MAIN push -u origin $MAIN"
fi
cat <<DONE
  - Start your coding agent there and say: hey bmad, where do I start?
  - Add a worktree for each feature:
      git --git-dir=repos/$NAME.git worktree add --no-track -b <branch> repos/$NAME.git/<branch> $MAIN
DONE
