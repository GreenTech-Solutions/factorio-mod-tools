#!/usr/bin/env bash
# Checks a Factorio mod; exits non-zero if any check fails. Needs lua/setup.sh once.
#   1. syntax of every .lua under Lua 5.2 (luac -p): catches 5.3+ syntax (//, &, |, ~, <<, >>) the game rejects
#   2. luacheck with lua/luacheckrc.lua, then the mod's .luacheckrc on top of it
#   3. emmylua_check with lua/emmyrc.json merged with the mod's .emmyrc.json, against the Factorio API library:
#      catches fields and functions the game does not have, like defines.default_icon_size after 2.1
#   4. changelog.txt (and release-notes.txt, if there is one) against the format the game parses (lua/check-changelog.py)
#   5. info.json: a fork takes over the saves of the mod it replaces (migrates_from, lua/check-info.py)
#   6. sound and image paths in the Lua ("__base__/sound/….ogg") exist in the mod or the game (lua/check-assets.py):
#      a headless game never loads them, so a wrong path passes every other check and every headless test
#   7. every new runtime function types its parameters with ---@param (lua/check-param-types.py): emmylua_check
#      sees no field of an untyped parameter, so section.slots_count passes when section has no type
#   8. prototype fields: removed fields and likely misspellings in top-level prototype tables (lua/check-prototype-fields.py)
#   9. control state: storage and settings.global are not accessed at file top level; on_load does not write storage
#      (lua/check-control-state.py). Warnings only; conditional event registration still needs review
#   10. portal description fields use the allowed punctuation and version format (lua/check-portal-text.py)
#   11. the Russian locale keeps the parameters, tags and trailing spaces of the English one (lua/check-locale.py).
#       Missing and extra keys are warnings
#   12. the files git archive puts into the release zip: no scripts the mod portal refuses, info.json at the top
#       (lua/check-archive.py)
#   13. only with --mutants: one mutant on each changed line of a Lua module, run against the tests/lua/test_*.lua that
#      load it (lua/check-mutants.py). A mutant the tests pass is a warning, with --mutants=strict an error
#   lua/check.sh [--mutants|--mutants=strict] [mod directory]    default: the current directory
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
mutants=()
case "${1:-}" in
  --mutants) mutants=(.); shift ;;
  --mutants=strict) mutants=(--strict .); shift ;;
  --mutants=*) echo "error: unknown $1, use --mutants or --mutants=strict" >&2; exit 1 ;;
esac
mod="$(cd "${1:-.}" && pwd)" || exit 1
# shellcheck source=lua/versions.sh
source "$here/versions.sh"
root="${FACTORIO_LUA_HOME:-$HOME/.local/share/factorio-lua}"
bin="$root/5.2/bin"
emmylua="$root/emmylua/$emmylua_version/emmylua_check"
library="$root/fmtk/$factorio_api_version/factorio/library"
if [ ! -x "$bin/luac" ] || [ ! -x "$bin/luacheck" ] || [ ! -x "$emmylua" ] || [ ! -d "$library" ]; then
  echo "error: no check toolchain in $root; run $here/setup.sh" >&2
  exit 1
fi

cd "$mod" || exit 1
status=0

# find does not follow symlinks. A test cache that links back to the mod (razi-protocol's .load) would make
# luacheck, which walks "." through symlinks, recurse until it runs out of memory, so luacheck gets this list too.
lua_files=()
while IFS= read -r -d '' file; do
  lua_files+=("$file")
done < <(find . -name '*.lua' -not -path './node_modules/*' -not -path './.git/*' -print0)
files=${#lua_files[@]}
failed=0
for file in ${lua_files[@]+"${lua_files[@]}"}; do
  if ! "$bin/luac" -p -- "$file"; then failed=$((failed + 1)); fi
done
rm -f luac.out
echo "syntax (Lua 5.2): $files files, $failed failed"
[ "$failed" -eq 0 ] || status=1

if [ "$files" -gt 0 ]; then
  "$bin/luacheck" --no-color --formatter plain --config "$here/luacheckrc.lua" -- "${lua_files[@]}" || status=1
fi
echo "luacheck: done"

config=$(mktemp)
trap 'rm -f "$config" "$config.out"' EXIT
python3 - "$here/emmyrc.json" .emmyrc.json "$library" "$config" <<'PY'
import json, os, sys

def merge(base, own):
    """The mod's settings on top of the base: tables merge, lists add up, other values replace."""
    if isinstance(base, dict) and isinstance(own, dict):
        return {key: merge(base[key], own[key]) if key in base and key in own else own.get(key, base.get(key))
                for key in {**base, **own}}
    if isinstance(base, list) and isinstance(own, list):
        return base + [value for value in own if value not in base]
    return own

base_path, own_path, library, out = sys.argv[1:]
config = json.load(open(base_path))
if os.path.exists(own_path):
    config = merge(config, json.load(open(own_path)))
config.setdefault("workspace", {})["library"] = [library]
json.dump(config, open(out, "w"))
PY
"$emmylua" . -c "$config" --warnings-as-errors > "$config.out" 2>&1 || status=1
grep -v '^Check finished$' "$config.out"
echo "emmylua_check (Factorio $factorio_api_version API): done"

if [ -f changelog.txt ]; then
  python3 "$here/check-changelog.py" changelog.txt || status=1
else
  echo "changelog: no changelog.txt"
fi
if [ -f release-notes.txt ]; then
  python3 "$here/check-changelog.py" --notes release-notes.txt || status=1
fi
if [ -d changes ]; then
  if command -v node >/dev/null 2>&1; then
    node "$here/../release/notes.cjs" fragments "$mod/changes" || status=1
  else
    echo "warning: node is not installed; changes/ fragments were not checked" >&2
  fi
fi

python3 "$here/check-info.py" . || status=1

python3 "$here/check-assets.py" . || status=1

python3 "$here/check-param-types.py" . || status=1

python3 "$here/check-prototype-fields.py" . "$library" || status=1

python3 "$here/check-control-state.py" . || status=1

python3 -I "$here/check-portal-text.py" . || status=1

python3 -I "$here/check-locale.py" . || status=1

python3 "$here/check-archive.py" . || status=1

if [ "${#mutants[@]}" -gt 0 ]; then
  python3 "$here/check-mutants.py" "${mutants[@]}" || status=1
fi

exit "$status"
