#!/usr/bin/env bash
# Bring an existing project up to date with the templates. See README.md.
# Works with bash 3.2, which macOS ships.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: update-project.sh [DIR] [--from VERSION]

Applies the template changes made since the planning repo in DIR (default: the
current directory) was created or last updated, and keeps your own edits. Never
changes memory/ or _bmad-output/. Leaves its changes uncommitted, for you to
review. Pushes nothing.

Options:
  --from VERSION  The release the project was created with, such as 0.1.1, or a
                  commit of this repo. Needed only if the project has no
                  .template-version file, which releases before 0.2.0 didn't
                  write.
  -h, --help      Show this help
USAGE
}
die() { printf 'update-project.sh: %s\nNothing was changed.\n' "$*" >&2; exit 1; }

DIR='' FROM=''
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --from)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--from needs a value"
      FROM=$2
      shift 2 ;;
    -*) die "unknown option $1 (see --help)" ;;
    *) [ -z "$DIR" ] || die "unexpected argument $1"; DIR=$1; shift ;;
  esac
done
DIR=${DIR:-.}
command -v git >/dev/null || die "git is not installed"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib.sh"
[ -d "$DIR" ] || die "$DIR is not a directory"
ROOT="$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null)" || die "$DIR is not in a git repo"

# What new-project.sh was told, read back from the project.
NAME=''
for repo in "$ROOT"/repos/*.git; do
  [ -d "$repo" ] || continue
  [ -z "$NAME" ] || die "$ROOT/repos has more than one code repo"
  NAME="$(basename "$repo" .git)"
done
[ -n "$NAME" ] ||
  die "$ROOT has no code repo in repos/. Name the planning repo. If this is a new clone of it, follow the setup steps in its README.md first"
PLANNING="$NAME-planning"
MAIN="$(git --git-dir="$ROOT/repos/$NAME.git" symbolic-ref --short HEAD)" || die "can't tell the code repo's default branch"
first_match() { # first_match FILE SED_SCRIPT
  if [ -f "$ROOT/$1" ]; then sed -n "$2" "$ROOT/$1" | sed -n 1p; fi
}
# Not from git's own settings: a remote URL there may hold a password.
PLANNING_REMOTE="$(first_match README.md "s|^git clone \([^ ]*\) $PLANNING\$|\1|p")"
CODE_REMOTE="$(first_match README.md "/^git clone --bare /s|^.* \([^ ]*\) repos/$NAME\.git\$|\1|p")"
BMAD_VERSION="$(first_match README.md 's/^.*BMad Method \([0-9][0-9A-Za-z.-]*[0-9A-Za-z]\).*$/\1/p')"
ASK_FIRST="$(first_match AGENTS.md '/^## Pushing/,/^## [^P]/{/^`[^`]/p;}')"
ASK_FIRST=${ASK_FIRST:-"\`$MAIN\`"}

[ -z "$(git -C "$ROOT" status --porcelain --untracked-files=normal)" ] ||
  die "$ROOT has uncommitted changes. Commit them first"

# The templates the project has now, from this repo's history.
VERSION="$(cat "$HERE/templates/.template-version.tmpl")"
[ -n "$FROM" ] || FROM="$(first_match .template-version p)"
[ -n "$FROM" ] ||
  die "$ROOT doesn't say which templates it has. Name the release it was created with, such as --from 0.1.1"
[ "$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$HERE" && pwd -P)" ] ||
  die "$HERE has no git history, which holds the older templates. Get this tool with git clone"
FROM=${FROM#v}
BASE="$(git -C "$HERE" rev-parse --quiet --verify "refs/tags/v$FROM^{commit}")" || BASE=''
if [ -z "$BASE" ]; then
  case "$FROM" in
    *[!0-9a-f]*) ;;
    *) BASE="$(git -C "$HERE" rev-parse --quiet --verify "$FROM^{commit}")" || BASE='' ;;
  esac
fi
[ -n "$BASE" ] && git -C "$HERE" cat-file -e "$BASE:templates" 2>/dev/null ||
  die "can't find the templates of version $FROM. If it's a real version, run this and try again: git -C '$HERE' fetch --tags"
git -C "$HERE" merge-base --is-ancestor "$BASE" HEAD ||
  die "the project's templates ($FROM) aren't older than the ones here ($VERSION). To get the newest, run: git -C '$HERE' pull"

# Work everything out in a temporary folder first, so that a failure on the way
# leaves the project as it was.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/history" "$TMP/old" "$TMP/new" "$TMP/result"
git -C "$HERE" archive "$BASE" templates | tar -xf - -C "$TMP/history"
fill_templates "$TMP/history/templates" "$TMP/old"
fill_templates "$HERE/templates" "$TMP/new"
rm -rf "$TMP"/old/memory "$TMP"/old/_bmad-output "$TMP"/new/memory "$TMP"/new/_bmad-output
rm -f "$TMP/old/.template-version" "$TMP/new/.template-version"

# Git reports a conflict for edits on neighboring lines. A line between every
# two lines keeps those apart, so that only edits of the same line conflict.
SEPARATOR=$'\001'
spread() { awk -v separator="$SEPARATOR" '{ print; print separator }' "$1"; }
merge() { # merge FILE: writes $TMP/result/FILE, and adds FILE to CONFLICTS if it has any
  local status=0
  mkdir -p "$(dirname "$TMP/result/$1")"
  spread "$ROOT/$1" > "$TMP/yours"
  if [ -e "$TMP/old/$1" ]; then spread "$TMP/old/$1"; fi > "$TMP/base"
  spread "$TMP/new/$1" > "$TMP/theirs"
  git merge-file -p -L "this project" -L "old template" -L "new template" \
    "$TMP/yours" "$TMP/base" "$TMP/theirs" > "$TMP/merged" || status=$?
  [ "$status" -lt 128 ] || die "can't merge $1"
  awk -v separator="$SEPARATOR" '$0 != separator' "$TMP/merged" > "$TMP/result/$1"
  [ "$status" -eq 0 ] || CONFLICTS="$CONFLICTS  $1"$'\n'
}
# The same text, and no new permission to run it
same() { [ -e "$1" ] && [ -e "$2" ] && cmp -s "$1" "$2" && { [ -x "$1" ] || [ ! -x "$2" ]; }; }

CONFLICTS='' SKIPPED='' REMOVED=''
while IFS= read -r file; do
  yours="$ROOT/$file" old="$TMP/old/$file" new="$TMP/new/$file" result="$TMP/result/$file"
  if same "$old" "$new"; then continue; fi # the templates didn't change
  if [ ! -e "$yours" ] && [ ! -L "$yours" ]; then
    if [ ! -e "$old" ]; then
      mkdir -p "$(dirname "$result")"
      cp -p "$new" "$result"
    elif [ -e "$new" ]; then # deleted or renamed by the user
      SKIPPED="$SKIPPED  $file"$'\n'
    fi
  elif [ ! -f "$yours" ] || [ -L "$yours" ] ||
    ! git -C "$ROOT" ls-files --error-unmatch -- "$file" >/dev/null 2>&1; then
    SKIPPED="$SKIPPED  $file"$'\n' # git couldn't undo a change to it
  elif [ ! -e "$new" ]; then
    if cmp -s "$yours" "$old"; then REMOVED="$REMOVED$file"$'\n'; else SKIPPED="$SKIPPED  $file"$'\n'; fi
  else
    merge "$file"
    if [ -x "$new" ] && [ ! -x "$old" ]; then chmod +x "$result"; fi
  fi
done < <(cd "$TMP" && { (cd old && find . -type f); (cd new && find . -type f); } | sed 's|^\./||' | sort -u)
printf '%s\n' "$VERSION" > "$TMP/result/.template-version"

# From here on, the project changes. cat keeps a file's own permissions.
while IFS= read -r file; do
  if [ -e "$ROOT/$file" ]; then
    cmp -s "$TMP/result/$file" "$ROOT/$file" || cat "$TMP/result/$file" > "$ROOT/$file"
    if [ -x "$TMP/result/$file" ]; then chmod +x "$ROOT/$file"; fi
  else
    mkdir -p "$(dirname "$ROOT/$file")"
    cp "$TMP/result/$file" "$ROOT/$file"
  fi
done < <(cd "$TMP/result" && find . -type f | sed 's|^\./||' | sort)
printf '%s' "$REMOVED" | while IFS= read -r file; do rm -f "$ROOT/$file"; done

changes="$(git -C "$ROOT" status --short --untracked-files=all)"
if [ -z "$changes" ]; then
  echo "$ROOT is already up to date with version $VERSION"
else
  echo "Updated $ROOT from version $FROM to $VERSION. Changed files:"
  printf '%s\n' "$changes"
fi
if [ -n "$SKIPPED" ]; then
  echo
  echo "The templates of these files changed too, but they were left alone. You have"
  echo "deleted, renamed or replaced them, or git doesn't track them:"
  printf '%s' "$SKIPPED"
fi
if [ -n "$CONFLICTS" ]; then
  echo
  echo "You and the templates changed the same lines in these files. Edit each place"
  echo "marked with <<<<<<< and >>>>>>>, and keep what you want:"
  printf '%s' "$CONFLICTS"
fi
[ -n "$changes" ] || exit 0
if ! grep -q '^## Pushing' "$TMP/old/AGENTS.md" && grep -q '^## Pushing' "$TMP/new/AGENTS.md"; then
  cat <<'NOTE'

New: agents now push planning docs without asking, so everyone who can read the
planning repo's remote sees them. To change that, edit "Pushing" in AGENTS.md
before you start an agent.
NOTE
fi
cat <<'DONE'

Nothing was committed or pushed. Next, in the planning repo:
  - Review the changes: git status, then git diff
  - Commit them:        git add -A && git commit -m "Update from the templates"
  - Or put them aside:  git stash -u
DONE
