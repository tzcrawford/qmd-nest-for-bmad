# Shared by new-project.sh and update-project.sh. Works with bash 3.2.

quote() { printf '%s' "$1" | sed 's/[\\&|]/\\&/g'; }
fill() { # fill: replaces the placeholders in stdin with the variables of the same name
  sed -e "s|@@NAME@@|$(quote "$NAME")|g" \
      -e "s|@@PLANNING@@|$(quote "$PLANNING")|g" \
      -e "s|@@MAIN@@|$(quote "$MAIN")|g" \
      -e "s|@@DATE@@|$(date +%Y-%m-%d)|g" \
      -e "s|@@BMAD_VERSION@@|$(quote "$BMAD_VERSION")|g" \
      -e "s|@@CODE_REMOTE@@|$(quote "${CODE_REMOTE:-<code-repo-url>}")|g" \
      -e "s|@@PLANNING_REMOTE@@|$(quote "${PLANNING_REMOTE:-<planning-repo-url>}")|g" \
      -e "s|@@ASK_FIRST@@|$(quote "$ASK_FIRST")|g"
}
fill_templates() { # fill_templates TEMPLATES DIR: writes the filled-in templates to DIR
  local template out
  while IFS= read -r template; do
    out="$2/$(printf '%s\n' "${template%.tmpl}" | fill)"
    mkdir -p "$(dirname "$out")"
    fill < "$1/$template" > "$out"
    if [ -x "$1/$template" ]; then chmod +x "$out"; fi
  done < <(cd "$1" && find . -name '*.tmpl' | sed 's|^\./||' | sort)
}
