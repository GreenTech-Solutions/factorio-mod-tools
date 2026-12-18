#!/usr/bin/env bash
# Self-test of load/icons_check.py and load/png_sizes.py using temporary PNG fixtures.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
dir=test/icons-check
failed=0
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT

python3 -I - "$tmp" "$dir" <<'PY'
import binascii
import json
import os
import struct
import sys
import zlib
import zipfile

root, fixture = sys.argv[1:]

def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", binascii.crc32(kind + data) & 0xffffffff)

def png(width, height):
    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    rows = b"".join(b"\0" + b"\0\0\0\xff" * width for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows))
            + chunk(b"IEND", b""))

def write(path, content):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as file:
        file.write(content)

mod = os.path.join(root, "mods", "fixture-mod")
os.makedirs(os.path.join(mod, "graphics"), exist_ok=True)
with open(os.path.join(fixture, "mods", "fixture-mod", "info.json"), "rb") as source:
    write(os.path.join(mod, "info.json"), source.read())
for filename, dimensions in {
    "icon.png": (64, 64), "mipmaps.png": (120, 64), "small.png": (32, 32),
    "starmap.png": (64, 64), "list-default.png": (64, 64), "small-default.png": (32, 32),
}.items():
    write(os.path.join(mod, "graphics", filename), png(*dimensions))
write(os.path.join(mod, "graphics", "empty.png"), b"")

data = os.path.join(root, "game-data", "base")
os.makedirs(os.path.join(data, "graphics", "icons"), exist_ok=True)
with open(os.path.join(fixture, "data", "base", "info.json"), "rb") as source:
    write(os.path.join(data, "info.json"), source.read())
write(os.path.join(data, "graphics", "icons", "builtin.png"), png(64, 64))

source_zip = os.path.join(root, "source", "fixture-mod_1.0.0.zip")
empty_zip = os.path.join(root, "zip-mods", "fixture-mod_1.0.0.zip")
os.makedirs(os.path.dirname(source_zip), exist_ok=True)
os.makedirs(os.path.dirname(empty_zip), exist_ok=True)
info = json.dumps({"name": "fixture-mod", "version": "1.0.0"})
with zipfile.ZipFile(source_zip, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("fixture-mod_1.0.0/info.json", info)
    archive.writestr("fixture-mod_1.0.0/graphics/indexed.png", png(64, 64))
with zipfile.ZipFile(empty_zip, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("fixture-mod_1.0.0/info.json", info)
    archive.writestr("fixture-mod_1.0.0/graphics/indexed.png", b"")
PY

python3 -I - "$tmp/mods/fixture-mod" <<'PY'
import importlib.util
import sys

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("png_sizes_test", "load/png_sizes.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
indexed = module.index_dir(sys.argv[1])
assert indexed["__fixture-mod__/graphics/icon.png"] == (64, 64), indexed
assert "__fixture-mod__/graphics/empty.png" not in indexed, indexed
assert module.png_size(b"not a PNG") is None
PY

run() {
  python3 -I load/icons_check.py --mods "$tmp/mods" "$@" 2>&1
}

expect() {  # expect <exit code> <text> <output> <actual code>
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

output="$(run --dump "$dir/dump.json")"; code=$?
expect 0 "icons: 1 icons checked" "$output" "$code"

printf '{"item":{"mipmaps":{"icon":"__fixture-mod__/graphics/mipmaps.png","icon_size":64}}}\n' \
  > "$tmp/dump-mipmaps.json"
output="$(run --dump "$tmp/dump-mipmaps.json")"; code=$?
expect 0 "icons: 1 icons checked" "$output" "$code"

printf '{"item":{"too-large":{"icon_size":256,"icons":[{"icon":"__fixture-mod__/graphics/icon.png","icon_size":256}]}}}\n' \
  > "$tmp/dump-layer-fail.json"
output="$(run --dump "$tmp/dump-layer-fail.json")"; code=$?
expect 1 "icons[1] icon_size 256 does not fit __fixture-mod__/graphics/icon.png (64x64)" "$output" "$code"

printf '{"item":{"default-layer":{"icon_size":256,"icons":[{"icon":"__fixture-mod__/graphics/list-default.png"}]}}}\n' \
  > "$tmp/dump-layer-default.json"
output="$(run --dump "$tmp/dump-layer-default.json")"; code=$?
expect 0 "icons: 1 icons checked" "$output" "$code"

printf '{"item":{"small-default":{"icons":[{"icon":"__fixture-mod__/graphics/small.png"}]}}}\n' \
  > "$tmp/dump-layer-small.json"
output="$(run --dump "$tmp/dump-layer-small.json")"; code=$?
expect 1 "icons[1] icon_size 64 does not fit __fixture-mod__/graphics/small.png (32x32)" "$output" "$code"

printf '{"item":{"unused-single":{"icon":"__fixture-mod__/graphics/icon.png","icon_size":256,"icons":[{"icon":"__fixture-mod__/graphics/icon.png","icon_size":64}]}}}\n' \
  > "$tmp/dump-single-skipped.json"
output="$(run --dump "$tmp/dump-single-skipped.json")"; code=$?
expect 0 "icons: 1 icons checked" "$output" "$code"
expect_absent "error:" "$output"

printf '{"item":{"starmap":{"starmap_icon":"__fixture-mod__/graphics/starmap.png","starmap_icon_size":512}}}\n' \
  > "$tmp/dump-starmap.json"
output="$(run --dump "$tmp/dump-starmap.json")"; code=$?
expect 1 "starmap_icon icon_size 512" "$output" "$code"

printf '{"item":{"other-families":{"small_icon":"__fixture-mod__/graphics/icon.png","small_icon_size":128,"dark_background_icon":"__fixture-mod__/graphics/icon.png","dark_background_icon_size":128,"icon_tintable":"__fixture-mod__/graphics/icon.png","icon_tintable_size":128,"icon_tintable_mask":"__fixture-mod__/graphics/icon.png","icon_tintable_mask_size":128}}}\n' \
  > "$tmp/dump-other-families.json"
output="$(run --dump "$tmp/dump-other-families.json")"; code=$?
expect 1 "small_icon icon_size 128" "$output" "$code"
expect 1 "dark_background_icon icon_size 128" "$output" "$code"
expect 1 "icon_tintable icon_size 128" "$output" "$code"
expect 1 "icon_tintable_mask icon_size 128" "$output" "$code"

printf '{"item":{"mask-only":{"icon_tintable_mask":"__fixture-mod__/graphics/icon.png","icon_tintable_mask_size":256},"sprite-value":{"icon":{"filename":"__fixture-mod__/graphics/icon.png"},"icon_size":256}}}\n' \
  > "$tmp/dump-ignored-values.json"
output="$(run --dump "$tmp/dump-ignored-values.json")"; code=$?
expect 0 "icons: 0 icons checked" "$output" "$code"
expect_absent "error:" "$output"

printf '{"mod-data":{"ignored":{"icon":"__fixture-mod__/graphics/icon.png","icon_size":256}}}\n' \
  > "$tmp/dump-mod-data.json"
output="$(run --dump "$tmp/dump-mod-data.json")"; code=$?
expect 0 "icons: 0 icons checked" "$output" "$code"

printf '{"no-icon":{"ignored":{"icon":"__fixture-mod__/graphics/icon.png","icon_size":256}}}\n' \
  > "$tmp/dump-api-filter.json"
output="$(run --dump "$tmp/dump-api-filter.json" --api "$dir/api.json")"; code=$?
expect 0 "icons: 0 icons checked" "$output" "$code"
output="$(run --dump "$tmp/dump-api-filter.json")"; code=$?
expect 1 "icon_size 256" "$output" "$code"
printf '{"prototype-type-not-in-api":{"ignored":{"icon":"__fixture-mod__/graphics/icon.png","icon_size":256}}}\n' \
  > "$tmp/dump-api-unknown-type.json"
output="$(run --dump "$tmp/dump-api-unknown-type.json" --api "$dir/api.json")"; code=$?
expect 1 "icon_size 256" "$output" "$code"

printf '{"item":{"empty":{"icon":"__fixture-mod__/graphics/empty.png","icon_size":64}}}\n' \
  > "$tmp/dump-empty.json"
output="$(run --dump "$tmp/dump-empty.json")"; code=$?
expect 0 "note: 1 icons without a size index" "$output" "$code"
expect 0 "mods: fixture-mod" "$output" "$code"

python3 -I load/png_sizes.py game "$tmp/game-data" --out "$tmp/game-png-sizes.txt.gz" < /dev/null >/dev/null
game_header="$(gzip -cd "$tmp/game-png-sizes.txt.gz" | head -1)"
expect 0 "# png-sizes v1 game=2.1.25" "$game_header" 0
printf '{"item":{"builtin":{"icon":"__base__/graphics/icons/builtin.png","icon_size":128}}}\n' \
  > "$tmp/dump-builtin.json"
output="$(run --dump "$tmp/dump-builtin.json" --game-sizes "$tmp/game-png-sizes.txt.gz" --game-version 2.1.26)"; code=$?
expect 0 "warning: item/builtin icon icon_size 128" "$output" "$code"
expect 0 "PNG size index is for Factorio 2.1.25, expected 2.1.26" "$output" "$code"
output="$(run --dump "$tmp/dump-builtin.json" --game-sizes "$tmp/game-png-sizes.txt.gz" --game-version 2.1.25)"; code=$?
expect 1 "error: item/builtin icon icon_size 128" "$output" "$code"
printf '{"item":{"builtin":{"icon":"__base__/graphics//icons/builtin.png","icon_size":128}}}\n' \
  > "$tmp/dump-builtin-normalized.json"
output="$(run --dump "$tmp/dump-builtin-normalized.json" --game-sizes "$tmp/game-png-sizes.txt.gz" --game-version 2.1.25)"; code=$?
expect 1 "error: item/builtin icon icon_size 128" "$output" "$code"
output="$(run --dump "$tmp/dump-builtin.json" --data "$tmp/game-data")"; code=$?
expect 1 "error: item/builtin icon icon_size 128" "$output" "$code"

python3 -I load/png_sizes.py index "$tmp/source/fixture-mod_1.0.0.zip" --out "$tmp/zip-index.tsv" < /dev/null >/dev/null
grep -q '^# png-sizes v1 sha1=' "$tmp/zip-index.tsv" || { echo "FAIL: missing ZIP index header"; failed=1; }
grep -qF $'__fixture-mod__/graphics/indexed.png\t64\t64' "$tmp/zip-index.tsv" \
  || { echo "FAIL: missing indexed ZIP PNG"; failed=1; }
sha1="$(sed -n '1s/^# png-sizes v1 sha1=//p' "$tmp/zip-index.tsv")"
mkdir -p "$tmp/sizes"
cp "$tmp/zip-index.tsv" "$tmp/sizes/$sha1.tsv"
printf '{"mods":[{"name":"fixture-mod","file_name":"fixture-mod_1.0.0.zip","sha1":"%s"}]}\n' "$sha1" \
  > "$tmp/mods.lock"
printf '{"item":{"zip-index":{"icons":[{"icon":"__fixture-mod__/graphics/indexed.png","icon_size":256}]}}}\n' \
  > "$tmp/dump-zip-index.json"
output="$(python3 -I load/icons_check.py --dump "$tmp/dump-zip-index.json" --mods "$tmp/zip-mods" \
  --sizes "$tmp/sizes" --lock "$tmp/mods.lock" 2>&1)"; code=$?
expect 1 "icons[1] icon_size 256 does not fit __fixture-mod__/graphics/indexed.png (64x64)" "$output" "$code"
printf '{"item":{"zip-index":{"icons":[{"icon":"__fixture-mod__/graphics/./indexed.png","icon_size":256}]}}}\n' \
  > "$tmp/dump-zip-index-normalized.json"
output="$(python3 -I load/icons_check.py --dump "$tmp/dump-zip-index-normalized.json" --mods "$tmp/zip-mods" \
  --sizes "$tmp/sizes" --lock "$tmp/mods.lock" 2>&1)"; code=$?
expect 1 "icons[1] icon_size 256 does not fit __fixture-mod__/graphics/indexed.png (64x64)" "$output" "$code"

tail -n +2 "$tmp/zip-index.tsv" > "$tmp/index-body.tsv"
{ printf '# png-sizes v1 sha1=%040d\n' 1; cat "$tmp/index-body.tsv"; } > "$tmp/sizes/$sha1.tsv"
output="$(python3 -I load/icons_check.py --dump "$tmp/dump-zip-index.json" --mods "$tmp/zip-mods" \
  --sizes "$tmp/sizes" --lock "$tmp/mods.lock" 2>&1)"; code=$?
expect 2 "PNG size index header does not match" "$output" "$code"

if [ "$failed" -eq 0 ]; then
  echo "icons_check self-test: ok"
fi
exit "$failed"
