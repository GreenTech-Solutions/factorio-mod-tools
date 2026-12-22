#!/usr/bin/env bash
# Self-test of the optional load without Factorio's quality mod. Uses only a fake factorio executable.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
failed=0

mkdir -p "$tmp/mod" "$tmp/cache" "$tmp/mandatory" "$tmp/optional" "$tmp/tilde"
printf '{"name":"fixture-mod","version":"1.0.0","dependencies":["quality"]}\n' > "$tmp/mod/info.json"
printf '{"name":"mandatory","version":"1.0.0","dependencies":["quality"]}\n' > "$tmp/mandatory/info.json"
printf '{"name":"optional","version":"1.0.0","dependencies":["? quality","(?) quality","+ quality"]}\n' > "$tmp/optional/info.json"
printf '{"name":"tilde","version":"1.0.0","dependencies":["~ quality"]}\n' > "$tmp/tilde/info.json"
python3 -I - "$tmp/cache/mandatory.zip" "$tmp/cache/optional.zip" <<'PY'
import json
import sys
import zipfile

for path, name, dependencies in (
    (sys.argv[1], "mandatory", ["quality"]),
    (sys.argv[2], "optional", ["? quality", "(?) quality", "+ quality"]),
):
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr(name + "/info.json", json.dumps({"name": name, "version": "1.0.0", "dependencies": dependencies}))
PY
python3 -I - "$tmp/cache/nested-first.zip" <<'PY'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1], "w") as archive:
    archive.writestr("fixture-mod/examples/addon/info.json", '{"name":"addon","dependencies":["quality"]}')
    archive.writestr("fixture-mod/info.json", '{"name":"fixture-mod","dependencies":[]}')
PY
mkdir -p "$tmp/cache/tilde-dir"
cp "$tmp/tilde/info.json" "$tmp/cache/tilde-dir/info.json"
cat > "$tmp/lock.json" <<JSON
{"game":"2.1.25","mods":[
 {"name":"mandatory","file_name":"mandatory.zip"},
 {"name":"optional","file_name":"optional.zip"},
 {"name":"tilde","file_name":"tilde-dir"}
]}
JSON

output="$(python3 -I load/mods.py needs-quality --lock "$tmp/lock.json" --cache "$tmp/cache" --mod-path "$tmp/mod")"
if [ "$output" != $'fixture-mod\nmandatory\ntilde' ]; then
  echo "FAIL: required dependency names were '$output'"; failed=1
fi
printf '{"game":"2.1.25","mods":[{"name":"fixture-mod","file_name":"nested-first.zip"}]}\n' > "$tmp/nested-lock.json"
output="$(python3 -I load/mods.py needs-quality --lock "$tmp/nested-lock.json" --cache "$tmp/cache" --mod-path "$tmp/optional")"
if [ -n "$output" ]; then echo "FAIL: nested info.json was used: $output"; failed=1; fi
printf '{"game":"2.1.25","mods":[]}\n' > "$tmp/empty-lock.json"
python3 -I load/mods.py assemble --lock "$tmp/empty-lock.json" --cache "$tmp/cache" --mod-path "$tmp/mod" --out "$tmp/assembled"
python3 -I - "$tmp/assembled/mod-list.json" <<'PY'
import json
import sys

mods = {mod["name"]: mod["enabled"] for mod in json.load(open(sys.argv[1]))["mods"]}
assert mods == {"base": True, "space-age": True, "quality": True, "elevated-rails": True,
                "recycler": True, "fixture-mod": True}, mods
PY
python3 -I load/mods.py assemble --lock "$tmp/empty-lock.json" --cache "$tmp/cache" --mod-path "$tmp/mod" \
  --out "$tmp/assembled-without-quality" --without-quality
python3 -I - "$tmp/assembled-without-quality/mod-list.json" <<'PY'
import json
import sys

mods = {mod["name"]: mod["enabled"] for mod in json.load(open(sys.argv[1]))["mods"]}
assert mods == {"base": True, "space-age": True, "quality": False, "elevated-rails": True,
                "recycler": True, "fixture-mod": True}, mods
PY

game_dir="$tmp/work/factorio-2.1.25/factorio"
fake="$game_dir/bin/x64/factorio"
mkdir -p "$(dirname "$fake")" "$game_dir/doc-html" "$game_dir/data"
mkdir -p "$game_dir/data/base"
printf '{"name":"base","version":"2.1.25"}\n' > "$game_dir/data/base/info.json"
printf '{}' > "$game_dir/doc-html/prototype-api.json"
cat > "$fake" <<'FAKE'
#!/usr/bin/env bash
set -u
if [ "${1:-}" = --version ]; then
  echo "Version: ${FAKE_VERSION:-2.1.25} (build 80000, linux64, headless)"
  exit 0
fi
config=""
mods=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -c) config="$2"; shift 2 ;;
    --mod-directory) mods="$2"; shift 2 ;;
    *) break ;;
  esac
done
write_data="$(sed -n 's/^write-data=//p' "$config")"
printf '%s\n' "$*" >> "$FAKE_CALLS"
without_quality=0
if grep -A1 '"name": "quality"' "$mods/mod-list.json" | grep -q 'false'; then
  without_quality=1
fi
if [ "$without_quality" -eq 1 ] && [[ " $* " == *' --create '* ]]; then
  if [ ! -f "$mods/mod-settings.dat" ]; then
    echo 'without-quality settings were not written'
    exit 1
  fi
  case "${FAKE_QUALITY_FAILURE:-text}" in
    silent) exit 1 ;;
    blank-first) printf '\nError: fake map creation failed without quality\n' ;;
    *) echo 'Error: fake map creation failed without quality' ;;
  esac
  exit 1
fi
if [[ " $* " == *' --create '* ]]; then
  last=""
  for argument in "$@"; do last="$argument"; done
  if [ "${FAKE_NO_MAP:-0}" != 1 ]; then printf 'fake map' > "$last"; fi
  exit 0
fi
if [[ " $* " == *' --benchmark '* ]]; then
  if [ "$without_quality" -eq 1 ]; then echo 'benchmark ran without quality' >> "$FAKE_CALLS"; fi
  exit 0
fi
if [[ " $* " == *' --dump-data '* ]]; then
  mkdir -p "$write_data/script-output"
  printf '{}\n' > "$write_data/script-output/data-raw-dump.json"
  exit 0
fi
exit 0
FAKE
chmod +x "$fake"

run_case() {
  local mode="$1" mod_info="$2" expected_code="$3" expected_text="$4" bad_info="${5:-false}"
  local failure="${6:-text}" version="${7:-2.1.25}" output code summary calls
  local run work="$tmp/work-$mode-$version" lock="$tmp/lock-$mode-$version.json" cache="$tmp/cache-$mode-$version"
  run="$(mktemp -d "$tmp/run-$mode.XXXX")"
  mkdir -p "$cache"
  mkdir -p "$work/factorio-$version/factorio"
  cp -R "$game_dir/." "$work/factorio-$version/factorio/"
  printf '{"game":"%s","mods":[]}\n' "$version" > "$lock"
  printf '%s\n' "$mod_info" > "$tmp/mod/info.json"
  cp "$tmp/empty-lock.json" "$lock"
  if [ "$bad_info" = true ]; then
    printf '{bad json' > "$cache/bad.zip"
    printf '{"game":"2.1.25","mods":[{"name":"broken","file_name":"bad.zip"}]}\n' > "$lock"
  fi
  summary="$run/summary.md"
  calls="$run/calls.txt"
  mkdir -p "$run"
  set +e
  output="$(MOD_PATH="$tmp/mod" MODS_LOCK="$lock" MODS_CACHE="$cache" WORK_DIR="$work" \
    FACTORIO_GAME_VERSION="$version" FAKE_VERSION="$version" FAKE_QUALITY_FAILURE="$failure" \
    FACTORIO_WITHOUT_QUALITY="$mode" FACTORIO_SETTINGS='{"fixture-setting":true}' \
    GITHUB_STEP_SUMMARY="$summary" \
    FAKE_CALLS="$calls" bash load/run.sh 2>&1)"
  code=$?
  set -e
  if [ "$code" -ne "$expected_code" ]; then
    echo "FAIL ($mode): exit $code, expected $expected_code"; printf '%s\n' "$output"; failed=1
  fi
  if [ -n "$expected_text" ] && [[ "$output" != *"$expected_text"* ]]; then
    echo "FAIL ($mode): no '$expected_text' in:"; printf '%s\n' "$output"; failed=1
  fi
  if [[ "$expected_text" == *'title=Factorio load without quality'* ]]; then
    if [ "$(grep -c -- '--create' "$calls" 2>/dev/null || true)" -ne 2 ]; then
      echo "FAIL ($mode): expected normal and without-quality create calls"; cat "$calls" 2>/dev/null; failed=1
    fi
    if grep -q 'benchmark ran without quality' "$calls"; then
      echo "FAIL ($mode): benchmark ran after map creation failed"; failed=1
    fi
  elif [ "$bad_info" = true ] || [[ "$expected_text" == *'skipped without quality: required by'* ]]; then
    if [ "$(grep -c -- '--create' "$calls" 2>/dev/null || true)" -ne 1 ]; then
      echo "FAIL ($mode): game ran for a check that should have been skipped"; failed=1
    fi
  elif [[ "$expected_text" == *'skipped without quality: Factorio '* ]]; then
    if [ "$(grep -c -- '--create' "$calls" 2>/dev/null || true)" -ne 1 ]; then
      echo "FAIL ($mode): game ran for a Factorio version that should have been skipped"; failed=1
    fi
  elif [ "$mode" = off ]; then
    if [ "$(grep -c -- '--create' "$calls" 2>/dev/null || true)" -ne 1 ] || grep -q 'without quality' "$summary"; then
      echo 'FAIL (off): the additional load was not disabled'; failed=1
    fi
  fi
  if [ -f "$summary" ] && [ "$mode" != off ]; then
    grep -q 'without quality' "$summary" || { echo "FAIL ($mode): summary has no without-quality result"; failed=1; }
  fi
}

run_case warn '{"name":"fixture-mod","version":"1.0.0","dependencies":[]}' 0 '::warning title=Factorio load without quality::Error: fake map creation failed without quality'
run_case error '{"name":"fixture-mod","version":"1.0.0","dependencies":[]}' 1 '::error title=Factorio load without quality::Error: fake map creation failed without quality'
run_case warn '{"name":"fixture-mod","version":"1.0.0","dependencies":[]}' 0 '::warning title=Factorio load without quality::without quality create exited with code 1' false silent
run_case error '{"name":"fixture-mod","version":"1.0.0","dependencies":[]}' 1 '::error title=Factorio load without quality::without quality create exited with code 1' false silent
run_case warn '{"name":"fixture-mod","version":"1.0.0","dependencies":[]}' 0 '::warning title=Factorio load without quality::Error: fake map creation failed without quality' false blank-first
run_case warn '{"name":"fixture-mod","version":"1.0.0","dependencies":["quality"]}' 0 'skipped without quality: required by fixture-mod'
run_case warn '{"name":"fixture-mod","version":"1.0.0","dependencies":[]}' 0 \
  'the check without quality could not be prepared' true
run_case off '{"name":"fixture-mod","version":"1.0.0","dependencies":[]}' 0 'Loaded '
run_case warn '{"name":"fixture-mod","version":"1.0.0","dependencies":[]}' 0 'skipped without quality: Factorio 2.0.76' false text 2.0.76

set +e
output="$(FACTORIO_WITHOUT_QUALITY=invalid bash load/run.sh 2>&1)"
code=$?
set -e
if [ "$code" -ne 1 ] || [[ "$output" != *'without-quality must be warn, error, or off'* ]]; then
  echo 'FAIL: an unknown without-quality value was accepted'
  printf '%s\n' "$output"
  failed=1
fi

if [ "$failed" -eq 0 ]; then echo 'without_quality self-test: ok'; fi
exit "$failed"
