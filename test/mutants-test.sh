#!/usr/bin/env bash
# Self-test of lua/check-mutants.py on a throwaway git repository: a weak test lets a mutant survive, a strong one
# catches them all, and the repository is the same after the run.
set -euo pipefail

check="$(cd "$(dirname "$0")/.." && pwd)/lua/check-mutants.py"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
repo="$work/mod"
mkdir -p "$repo"
cd "$repo"
git init -q -b main
git config user.email test@example.com
git config user.name test
printf '{"name": "mutant-test"}\n' > info.json
git add . && git commit -q -m base
git branch base

expect() {
  local code="$1" text="$2" output status
  shift 2
  set +e
  output="$(FACTORIO_MOD_CHECK_BASE=base python3 "$check" "$@" . 2>&1)"
  status=$?
  set -e
  if [ "$status" -ne "$code" ] || [[ "$output" != *"$text"* ]]; then
    echo "::error::expected exit $code with '$text', got $status:"
    printf '%s\n' "$output"
    exit 1
  fi
}

# No tests/lua/test_*.lua: skipped.
mkdir -p lib tests/lua
cat > lib/cost.lua <<'LUA'
local M = {}
function M.apply(t, a, b)
	t.time = 60 -- a comment with == and 5
	if a == b then
		t.same = true
	end
	log("cost applied")
	t.unit = "s" -- a string value
	return t
end
return M
LUA
expect 0 "mutants: no tests/lua/test_*.lua, skipped"

# A weak test: it never looks at the time or at equal values, so deleting those lines survives. The helper comes through an environment
# value that starts with ../, which must still point to it from the copy the mutants run in.
printf 'function check(ok, message) if not ok then error(message, 2) end end\n' > "$work/helper.lua"
cat > tests/lua/test_cost.lua <<'LUA'
dofile(os.getenv("MUTANT_TEST_HELPER"))
_G.log = function() end
local cost = require("lib.cost")
check(cost.apply({}, 1, 2).same == nil, "different values are not the same")
LUA
export MUTANT_TEST_HELPER=../helper.lua
before="$(cat lib/cost.lua tests/lua/test_cost.lua)"
expect 0 'lib/cost.lua:3: warning: mutant survived: delete "t.time = 60 -- a comment with == and 5" (tests: tests/lua/test_cost.lua)'
expect 0 'lib/cost.lua:5: warning: mutant survived: delete "t.same = true"'
expect 0 'lib/cost.lua:8: warning: mutant survived: delete "t.unit = "s" -- a string value"'
expect 0 "5 mutants, 2 killed, 3 survived"
expect 1 "lib/cost.lua:3: error: mutant survived" --strict

# The run left the mod as it was.
if [ "$(cat lib/cost.lua tests/lua/test_cost.lua)" != "$before" ] || [ -e luac.out ]; then
  echo "::error::the mutant run changed the mod"
  exit 1
fi

# A strong test catches every mutant.
cat >> tests/lua/test_cost.lua <<'LUA'
check(cost.apply({}, 1, 2).time == 60, "time is 60")
check(cost.apply({}, 1, 1).same == true, "equal values are the same")
check(cost.apply({}, 1, 2).unit == "s", "unit is s")
LUA
expect 0 "0 survived"
expect 0 "5 mutants, 5 killed" --strict

# A module no test loads is named, not counted as a survivor.
printf 'local limit = 1\nreturn limit\n' > lib/other.lua
expect 0 "lib/other.lua: no test requires this module"

# A module loaded through another module is still tested by that test.
printf 'local cost = require("lib.cost")\nreturn {cost = cost, scale = 2}\n' > lib/init_wrapper.lua
printf 'dofile(os.getenv("MUTANT_TEST_HELPER"))\n_G.log = function() end\nlocal w = require("lib.init_wrapper")\ncheck(w.cost.apply({}, 1, 1).time == 60, "time")\n' > tests/lua/test_wrapper.lua
expect 0 "lib/init_wrapper.lua:2: warning: mutant survived: 2 -> 3 (tests: tests/lua/test_wrapper.lua)"

# A test that fails without mutants is left out.
printf 'require("lib.cost")\nerror("red")\n' > tests/lua/test_red.lua
expect 0 "tests/lua/test_red.lua: warning: test fails without mutants, left out"
rm tests/lua/test_red.lua

# The mutant limit leaves the rest unchecked.
expect 0 "not checked" --max-mutants 1

# No base branch: skipped.
set +e
output="$(FACTORIO_MOD_CHECK_BASE=missing GITHUB_BASE_REF='' python3 "$check" . 2>&1)"
status=$?
set -e
if [ "$status" -ne 0 ] || [[ "$output" != *"skipped"* ]]; then
  echo "::error::expected a skip without a base, got $status: $output"
  exit 1
fi
echo "mutants self-test: ok"
