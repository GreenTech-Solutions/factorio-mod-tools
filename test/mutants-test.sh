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

# Python (--python): a counter checked with >= 1 lets "+ 1" become "+ 2", the exact count catches it.
py="$work/py"
mkdir -p "$py/tools/tests" "$py/skill/tests"
cd "$py"
git init -q -b main
git config user.email test@example.com
git config user.name test
printf '# pack\n' > README.md
git add . && git commit -q -m base
git branch base
cat > tools/family.py <<'PYTHON'
"""Counts family flags."""


def count(rows):
    total = 0  # running count
    for row in rows:
        if row.startswith("FAMILY:"):
            total += 1
    return total


if __name__ == "__main__":
    print(count(["FAMILY:a"]))
PYTHON
cat > tools/tests/test_family.py <<'PYTHON'
import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location("family", Path(__file__).resolve().parents[1] / "family.py")
family = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(family)


class FamilyTests(unittest.TestCase):
    def test_counts(self):
        self.assertGreaterEqual(family.count(["FAMILY:a", "FAMILY:b", "x"]), 1)
PYTHON
expect 0 "tools/family.py:8: warning: mutant survived: 1 -> 2 (tests: tools/tests/test_family.py)" --python
sed -i.bak 's/self.assertGreaterEqual(family.count(\["FAMILY:a", "FAMILY:b", "x"\]), 1)/self.assertEqual(family.count(["FAMILY:a", "FAMILY:b", "x"]), 2)/' tools/tests/test_family.py
rm tools/tests/test_family.py.bak
expect 0 "2 mutants, 2 killed, 0 survived" --python

# A test package that reaches its module through helpers.py, as the skills do.
printf 'LIMIT = 3\n\n\ndef over(value):\n    return value > LIMIT\n' > skill/core.py
touch skill/tests/__init__.py
printf 'import importlib\nimport sys\nfrom pathlib import Path\n\n\ndef load():\n    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))\n    return importlib.import_module("core")\n' > skill/tests/helpers.py
printf 'import unittest\n\nfrom .helpers import load\n\n\nclass CoreTests(unittest.TestCase):\n    def test_over(self):\n        self.assertTrue(load().over(5))\n' > skill/tests/test_core.py
expect 0 "skill/core.py:5: warning: mutant survived: > -> >= (tests: skill/tests/test_core.py)" --python
expect 0 "4 mutants, 3 killed, 1 survived" --python
if [ -n "$(find . -name __pycache__ -not -path './.git/*')" ]; then
  echo "::error::the Python mutant run left __pycache__ in the folder"
  exit 1
fi
echo "mutants self-test: ok"
