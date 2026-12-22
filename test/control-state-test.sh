#!/usr/bin/env bash
# Self-test of lua/check-control-state.py against temporary mods.
set -euo pipefail

check="$(cd "$(dirname "$0")/.." && pwd)/lua/check-control-state.py"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

expect() {
  local name="$1" count="$2" text="$3" output actual
  shift 3
  local mod="$work/$name"
  mkdir -p "$mod"
  printf '%s\n' "$@" > "$mod/control.lua"
  output="$(python3 "$check" "$mod" 2>&1)"
  actual="$(printf '%s\n' "$output" | grep -c 'warning:' || true)"
  if [ "$actual" -ne "$count" ] || { [ -n "$text" ] && [[ "$output" != *"$text"* ]]; }; then
    echo "::error::expected $count warnings containing '$text' for $name, got $actual:"
    printf '%s\n' "$output"
    exit 1
  fi
  if [ "$count" -gt 0 ] && [[ "$output" != *'control.lua:1: warning:'* ]]; then
    echo "::error::warning did not include its file and line for $name:"
    printf '%s\n' "$output"
    exit 1
  fi
}

expect storage-read 1 'storage is read or written at file top level' 'local value = storage.value'
expect storage-write 1 'storage is read or written at file top level' 'storage = {}'
expect settings-global 1 'settings.global is read at file top level' 'local x = settings.global["a"].value'
expect settings-startup 0 '' 'local x = settings.startup["a"].value'
expect in-function 0 '' 'local function read() return storage.value end'

mkdir -p "$work/migration/migrations"
printf '%s\n' 'local value = storage.value' > "$work/migration/migrations/1.lua"
output="$(python3 "$check" "$work/migration" 2>&1)"
if [[ "$output" == *'warning:'* ]]; then
  echo "::error::migrations directory was checked: $output"
  exit 1
fi

expect on-load-write 1 'storage is written in an on_load handler' 'script.on_load(function() storage.a = 1 end)'
expect on-load-read 0 '' 'script.on_load(function() local value = storage.a end)'
expect replaced-register 0 '' 'script.on_load(function() local v = storage.a; v = {}; v.x = 1 end)'
expect storage-is-rhs 0 '' 'script.on_load(function() other[storage.a] = 1 end)'
expect branch-merge 1 'storage is written in an on_load handler' 'script.on_load(function() local t = storage.a if gate then t = {} end t.x = 1 end)'
expect local-storage 0 '' 'script.on_load(function() local storage = {}; storage.a = 1 end)'

mkdir -p "$work/non-utf8"
python3 - "$work/non-utf8/control.lua" <<'PY'
import pathlib, sys
pathlib.Path(sys.argv[1]).write_bytes(b'-- comment \xe9\nscript.on_load(function() storage.a = 1 end)\n')
PY
output="$(python3 "$check" "$work/non-utf8" 2>&1)"
actual="$(printf '%s\n' "$output" | grep -c 'warning:' || true)"
if [ "$actual" -ne 1 ] || [[ "$output" != *'control.lua:2: warning: storage is written in an on_load handler'* ]]; then
  echo "::error::expected one on_load warning for a non-UTF-8 Lua file:"
  printf '%s\n' "$output"
  exit 1
fi

mkdir -p "$work/form-feed"
printf '%s\n' $'-- comment\f\nscript.on_load(function() storage.a = 1 end)' > "$work/form-feed/control.lua"
output="$(python3 "$check" "$work/form-feed" 2>&1)"
actual="$(printf '%s\n' "$output" | grep -c 'warning:' || true)"
if [ "$actual" -ne 1 ] || [[ "$output" != *'control.lua:2: warning: storage is written in an on_load handler'* ]]; then
  echo "::error::expected one on_load warning on line 2 after a form feed:"
  printf '%s\n' "$output"
  exit 1
fi

output="$(GITHUB_ACTIONS=true python3 "$check" "$work/storage-read" 2>&1)"
if [[ "$output" != *'::warning file=control.lua,line=1::storage is read or written at file top level'* ]]; then
  echo "::error::GitHub Actions warning annotation is missing:"
  printf '%s\n' "$output"
  exit 1
fi

mkdir -p "$work/bad-lua"
printf '%s\n' 'local = not valid Lua' > "$work/bad-lua/control.lua"
set +e
output="$(python3 "$check" "$work/bad-lua" 2>&1)"
status=$?
set -e
if [ "$status" -ne 2 ] || [[ "$output" != *'could not parse control.lua'* ]]; then
  echo "::error::expected exit 2 for invalid Lua, got $status:"
  printf '%s\n' "$output"
  exit 1
fi

set +e
output="$(FACTORIO_LUA_HOME="$work/no-toolchain" python3 "$check" "$work/storage-read" 2>&1)"
status=$?
set -e
if [ "$status" -ne 2 ] || [[ "$output" != *'luac not found'* ]]; then
  echo "::error::expected exit 2 when luac is missing, got $status:"
  printf '%s\n' "$output"
  exit 1
fi

echo 'control state self-test: ok'
