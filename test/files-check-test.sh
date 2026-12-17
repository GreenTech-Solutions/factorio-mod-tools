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

expect() {  # expect <exit code> <text> <output> <code>
  if [ "$4" != "$1" ]; then
    echo "FAIL: exit $4, expected $1"; printf '%s\n' "$3"; failed=1
  elif ! grep -qF -- "$2" <<< "$3"; then
    echo "FAIL: no '$2' in:"; printf '%s\n' "$3"; failed=1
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
unset FILES_CHECK_GAME_LIST

# without a list of the game's images, paths into the built-in mods are left out
output="$(python3 -I load/files_check.py --mods "$dir/mods" --data "$dir/data" --dump "$dir/dump-fail.json" 2>&1)"; code=$?
expect 1 "1 images and sounds of the built-in mods not checked" "$output" "$code"
expect 1 "2 missing" "$output" "$code"

[ "$failed" -eq 0 ] && echo "files_check self-test: ok"
exit "$failed"
