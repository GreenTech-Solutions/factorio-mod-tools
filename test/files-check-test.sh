#!/usr/bin/env bash
# Self-test of load/files_check.py on the fixtures in test/files-check.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
dir=test/files-check
failed=0
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT

run() {
  python3 -I load/files_check.py --mods "$dir/mods" --data "$dir/data" \
    --game-list "${FILES_CHECK_GAME_LIST:-$dir/game-assets.txt}" \
    --api "$dir/api.json" "$@" 2>&1
}

run_custom() {
  local mods="$1" data="$2"
  shift 2
  python3 -I load/files_check.py --mods "$mods" --data "$data" \
    --game-list "${FILES_CHECK_GAME_LIST:-$dir/game-assets.txt}" \
    --api "$dir/api.json" "$@" 2>&1
}

expect() {  # expect <exit code> <text> <output> <code>
  if [ "$4" != "$1" ]; then
    echo "FAIL: exit $4, expected $1"; printf '%s\n' "$3"; failed=1
  elif ! grep -qF -- "$2" <<< "$3"; then
    echo "FAIL: no '$2' in:"; printf '%s\n' "$3"; failed=1
  fi
}

expect_absent() {  # expect_absent <text> <output>
  if grep -qF -- "$1" <<< "$2"; then
    echo "FAIL: found '$1' in:"; printf '%s\n' "$2"; failed=1
  fi
}

output="$(run --dump "$dir/dump-pass.json")"; code=$?
expect 0 "0 missing" "$output" "$code"
# skipped paths: icon beside icons, filename beside stripes, filenames past the frames
expect 0 "3 never read" "$output" "$code"
# warnings: vehicle_impact_sound, a field the prototype does not have
expect 0 "warning: missing, the game starts without it: __base__/sound/car-metal-impact.ogg" "$output" "$code"
expect 0 "box not_a_container_field" "$output" "$code"

output="$(run --dump "$dir/dump-fail.json")"; code=$?
expect 1 "missing __fixture-mod__/graphics/box_beam.png (no such file in fixture-mod)" "$output" "$code"
expect 1 "  container/box picture.layers[2].filename" "$output" "$code"
expect 1 "missing __fixture-mod__/graphics/lamp.png (differs in case from graphics/Lamp.png)" "$output" "$code"
expect 1 "missing __base__/graphics/icons/copper-plate.png" "$output" "$code"
expect 1 "3 missing" "$output" "$code"

# A game-list version mismatch warns about one missing built-in file; a matching version still fails.
cp "$dir/game-assets.txt" "$tmp/game-assets.txt"
printf '{"item":{"missing-game-file":{"icon":"__base__/graphics/icons/not-in-list.png"}}}\n' \
  > "$tmp/dump-game-version.json"
export FILES_CHECK_GAME_LIST="$tmp/game-assets.txt"
output="$(run --dump "$tmp/dump-game-version.json" --game-version 2.1.25)"; code=$?
expect 0 "warning: missing built-in file" "$output" "$code"
expect 0 "__base__/graphics/icons/not-in-list.png" "$output" "$code"
output="$(run --dump "$tmp/dump-game-version.json" --game-version 2.1.24)"; code=$?
expect 1 "missing __base__/graphics/icons/not-in-list.png" "$output" "$code"
expect 1 "1 missing" "$output" "$code"

# The focused stale-list cases use the 2.1.25 list against game version 2.1.28.
sed '1s/^# Factorio .*/# Factorio 2.1.25/' "$dir/game-assets.txt" > "$tmp/game-assets-2.1.25.txt"
export FILES_CHECK_GAME_LIST="$tmp/game-assets-2.1.25.txt"

# A stale game list does not warn about a path in an icon field skipped because icons is present.
printf '{"item":{"skipped-icon":{"icon":"__base__/graphics/icons/not-in-list.png","icons":[]}}}\n' \
  > "$tmp/dump-game-version-skipped.json"
output="$(run --dump "$tmp/dump-game-version-skipped.json" --game-version 2.1.28)"; code=$?
expect 0 "0 missing" "$output" "$code"
expect_absent "__base__/graphics/icons/not-in-list.png" "$output"

# A stale game list does not change the ordinary warning for a tolerated sound field.
printf '{"item":{"tolerated-sound":{"vehicle_impact_sound":"__base__/sound/not-in-list.ogg"}}}\n' \
  > "$tmp/dump-game-version-tolerated.json"
output="$(run --dump "$tmp/dump-game-version-tolerated.json" --game-version 2.1.28)"; code=$?
expect 0 "warning: missing, the game starts without it: __base__/sound/not-in-list.ogg" "$output" "$code"
expect_absent "warning: missing built-in file" "$output"
unset FILES_CHECK_GAME_LIST

# A disabled built-in mod is not indexed, even if its files are present in data/.
disabled_mods="$tmp/disabled-mods"
disabled_data="$tmp/disabled-data"
mkdir -p "$disabled_mods"
cp -R "$dir/data" "$disabled_data"
mkdir -p "$disabled_data/quality"
printf '{"name":"quality","version":"1.1.0"}\n' > "$disabled_data/quality/info.json"
printf 'image\n' > "$disabled_data/quality/x.png"
printf '{"mods":[{"name":"quality","enabled":false}]}\n' > "$disabled_mods/mod-list.json"
printf '{"item":{"disabled-quality":{"icon":"__quality__/x.png"}}}\n' \
  > "$tmp/dump-disabled-quality.json"
output="$(run_custom "$disabled_mods" "$disabled_data" --dump "$tmp/dump-disabled-quality.json")"; code=$?
expect 1 "missing __quality__/x.png (mod quality is not loaded)" "$output" "$code"

# Strings used as JSON object keys are not file paths.
printf '{"mod-data":{"x":{"data":{"__base__/no.png":true}}}}\n' > "$tmp/dump-path-key.json"
output="$(run --dump "$tmp/dump-path-key.json")"; code=$?
expect 0 "none missing" "$output" "$code"

# When multiple versions are installed, numeric version order selects 1.10.0 over 1.9.0.
versioned_mods="$tmp/versioned-mods"
mkdir -p "$versioned_mods/foo_1.9.0" "$versioned_mods/foo_1.10.0/graphics"
printf '{"name":"foo","version":"1.9.0"}\n' > "$versioned_mods/foo_1.9.0/info.json"
printf '{"name":"foo","version":"1.10.0"}\n' > "$versioned_mods/foo_1.10.0/info.json"
printf 'image\n' > "$versioned_mods/foo_1.10.0/graphics/newest.png"
printf '{"item":{"newest-mod":{"icon":"__foo__/graphics/newest.png"}}}\n' \
  > "$tmp/dump-newest-mod.json"
output="$(run_custom "$versioned_mods" "$dir/data" --dump "$tmp/dump-newest-mod.json")"; code=$?
expect 0 "none missing" "$output" "$code"

# At equal versions, a folder takes precedence over a ZIP even when the ZIP sorts later.
tie_mods="$tmp/tie-mods"
mkdir -p "$tie_mods/a-foo/graphics"
printf '{"name":"foo","version":"1.10.0"}\n' > "$tie_mods/a-foo/info.json"
printf 'image\n' > "$tie_mods/a-foo/graphics/folder-only.png"
python3 -I - "$tie_mods/z-foo.zip" <<'PY'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1], "w") as archive:
    archive.writestr("foo/info.json", '{"name":"foo","version":"1.10.0"}')
    archive.writestr("foo/graphics/folder-only.png", "zip image")
PY
printf '{"item":{"folder-mod":{"icon":"__foo__/graphics/folder-only.png"}}}\n' \
  > "$tmp/dump-folder-over-zip.json"
output="$(run_custom "$tie_mods" "$dir/data" --dump "$tmp/dump-folder-over-zip.json")"; code=$?
expect 0 "none missing" "$output" "$code"

# A headless data directory may have an empty graphics directory; the game list still supplements it.
headless_data="$tmp/headless-data"
mkdir -p "$headless_data"
cp -R "$dir/data/." "$headless_data/"
mkdir -p "$headless_data/base/graphics"
printf '# Factorio 2.1.25\nbase/graphics/icons/iron-plate.png\n' > "$tmp/headless-game-assets.txt"
printf '{"item":{"iron-plate":{"icon":"__base__/graphics/icons/iron-plate.png"}}}\n' \
  > "$tmp/dump-headless-pass.json"
output="$(python3 -I load/files_check.py --mods "$dir/mods" --data "$headless_data" \
  --game-list "$tmp/headless-game-assets.txt" --game-version 2.1.25 --api "$dir/api.json" \
  --dump "$tmp/dump-headless-pass.json" 2>&1)"; code=$?
expect 0 "none missing" "$output" "$code"
expect 0 "built-in mods from the game files and Factorio 2.1.25" "$output" "$code"

# utility-constants names menu simulation saves that a headless build does not include.
printf '# Factorio 2.1.25\nbase/menu-simulations/menu-simulation-a.zip\n' > "$tmp/menu-game-assets.txt"
printf '{"utility-constants":{"default":{"main_menu_simulations":{"a":{"save":"__base__/menu-simulations/menu-simulation-a.zip"}}}}}\n' \
  > "$tmp/dump-menu-simulation.json"
output="$(python3 -I load/files_check.py --mods "$dir/mods" --data "$headless_data" \
  --game-list "$tmp/menu-game-assets.txt" --game-version 2.1.25 --api "$dir/api.json" \
  --dump "$tmp/dump-menu-simulation.json" 2>&1)"; code=$?
expect 0 "none missing" "$output" "$code"

printf '# Factorio 2.1.25\n' > "$tmp/menu-game-assets.txt"
output="$(python3 -I load/files_check.py --mods "$dir/mods" --data "$headless_data" \
  --game-list "$tmp/menu-game-assets.txt" --game-version 2.1.25 --api "$dir/api.json" \
  --dump "$tmp/dump-menu-simulation.json" 2>&1)"; code=$?
expect 1 "missing __base__/menu-simulations/menu-simulation-a.zip" "$output" "$code"

printf '{"item":{"missing-game-file":{"icon":"__base__/graphics/icons/not-in-list.png"}}}\n' \
  > "$tmp/dump-headless-fail.json"
output="$(python3 -I load/files_check.py --mods "$dir/mods" --data "$headless_data" \
  --game-list "$tmp/headless-game-assets.txt" --game-version 2.1.25 --api "$dir/api.json" \
  --dump "$tmp/dump-headless-fail.json" 2>&1)"; code=$?
expect 1 "missing __base__/graphics/icons/not-in-list.png" "$output" "$code"

# without a list of the game's images, paths into the built-in mods are left out
output="$(python3 -I load/files_check.py --mods "$dir/mods" --data "$dir/data" --dump "$dir/dump-fail.json" 2>&1)"; code=$?
expect 1 "1 images and sounds of the built-in mods not checked" "$output" "$code"
expect 1 "2 missing" "$output" "$code"

[ "$failed" -eq 0 ] && echo "files_check self-test: ok"
exit "$failed"
