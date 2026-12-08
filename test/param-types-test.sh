#!/usr/bin/env bash
# Self-test of lua/check-param-types.py on a throwaway git repository: an old untyped function passes, a new one fails.
set -euo pipefail

check="$(cd "$(dirname "$0")/.." && pwd)/lua/check-param-types.py"
repo="$(mktemp -d)"
trap 'rm -rf "$repo"' EXIT
cd "$repo"
git init -q -b main
git config user.email test@example.com
git config user.name test
mkdir -p scripts prototypes
printf 'local M = {}\nfunction M.old(entity)\n\treturn entity.name\nend\nreturn M\n' > scripts/old.lua
git add . && git commit -q -m base
git branch base

expect() {
  local code="$1" text="$2" output status
  set +e
  output="$(FACTORIO_MOD_CHECK_BASE=base python3 "$check" . 2>&1)"
  status=$?
  set -e
  if [ "$status" -ne "$code" ] || [[ "$output" != *"$text"* ]]; then
    echo "::error::expected exit $code with '$text', got $status:"
    printf '%s\n' "$output"
    exit 1
  fi
}

# Only the old untyped function: nothing new to check.
expect 0 "0 untyped parameters"

# A committed new function with a typed parameter, an anonymous handler and data stage code pass.
cat > scripts/typed.lua <<'LUA'
local M = {}
---@param section LuaLogisticSection
---@param _context table
function M.typed(section, _context, ...)
	return section.filters_count
end
script.on_event(defines.events.on_tick, function(event) return event end)
return M
LUA
printf 'local function untyped(prototype)\n\treturn prototype\nend\nreturn untyped\n' > prototypes/data.lua
printf 'local function untyped(prototype)\n\treturn prototype\nend\nreturn untyped\n' > data-final-fixes.lua
git add . && git commit -q -m typed
expect 0 "0 untyped parameters"

# A changed line in the old function's file that is not a definition stays unchecked.
printf 'local M = {}\nfunction M.old(entity)\n\treturn entity.name .. ""\nend\nreturn M\n' > scripts/old.lua
expect 0 "0 untyped parameters"

# An untracked new file with an untyped parameter fails, also in the `name = function` form.
printf 'local M = {}\nM.new = function(section, quality)\n\treturn section.slots_count, quality\nend\nreturn M\n' > scripts/new.lua
expect 1 "scripts/new.lua:2: error: parameter 'section' of new function M.new has no ---@param type"
expect 1 "2 untyped parameters"

# No base branch: skipped.
rm scripts/new.lua
set +e
output="$(FACTORIO_MOD_CHECK_BASE=missing GITHUB_BASE_REF='' python3 "$check" . 2>&1)"
status=$?
set -e
if [ "$status" -ne 0 ] || [[ "$output" != *"skipped"* ]]; then
  echo "::error::expected a skip without a base, got $status: $output"
  exit 1
fi
echo "param types self-test: ok"
