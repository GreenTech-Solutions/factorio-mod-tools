#!/usr/bin/env bash
# Self-test of lua/check-mutants.py on a throwaway git repository: a weak test lets a mutant survive, a strong one
# catches them all, and the repository is the same after the run.
set -euo pipefail

check="$(cd "$(dirname "$0")/.." && pwd)/lua/check-mutants.py"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
CHECK_MUTANTS="$check" PYTHONDONTWRITEBYTECODE=1 python3 - <<'PYTHON'
import importlib.util
import os

spec = importlib.util.spec_from_file_location("check_mutants", os.environ["CHECK_MUTANTS"])
mutants = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mutants)

def lua(line):
    return mutants.mutate(line, mutants.code_mask(line))

def py(line):
    return mutants.py_mutate(line, mutants.py_mask(line))

for line, run in (("if a and a then", lua), ("if a and a:", py)):
    result = run(line)
    descriptions = [description for _, description in result]
    assert len(result) == 2 and descriptions.count('drop "and a"') == 1, (line, result)

for line, run in (("if a and b and c then", lua), ("if a and b and c:", py)):
    result = run(line)
    assert len(result) <= 3 and len({mutated for mutated, _ in result}) == len(result), (line, result)
    assert {mutated for mutated, description in result if description.startswith("drop ")} == {
        line.replace("a and b and c", "a and c"),
        line.replace("a and b and c", "b and c"),
    }, (line, result)

for line, run in (
    ("if (a and b) or c then", lua),
    ("if a and b or c then", lua),
    ('local text = "a and b or c"', lua),
    ("return a or b, c", lua),
    ("if (a and b) or c:", py),
    ('value = "a and b or c"', py),
):
    assert not any(description.startswith("drop ") for _, description in run(line)), (line, run(line))

assert [description for _, description in lua('require("x").run()')] == ['delete call "require("x").run()"']
assert [description for _, description in py("    target.run(value)")] == ['delete call "target.run(value)"']
assert not lua("M.apply(")
assert not py("    apply(")
assert not lua("M.apply([)])")
assert not any(description.startswith("delete call ") for _, description in lua("local value = M.apply(target)"))
assert not any(description.startswith("delete call ") for _, description in py("    value = apply(target)"))
assert any(description == 'drop "or fallback"' for _, description in lua("return value or fallback"))
assert any(description == 'drop "or fallback"' for _, description in py("    return value or fallback"))
assert {description for _, description in lua("    return a and b end") if description.startswith("drop ")} == {
    'drop "and b"', 'drop "a and"'
}
masked_lua = lua("local value = 1 -- and or")
masked_python = py("    value = 1 # and or")
assert not any(description in ("and -> or", "or -> and") or description.startswith("drop ")
               for _, description in masked_lua + masked_python)
for line in ('log("x")', 'error("x")', 'print("x")', 'assert(True)'):
    assert not py(line), (line, py(line))
PYTHON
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
  LAST_OUTPUT="$output"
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
cat > lib/new_mutants.lua <<'LUA'
local M = {}
function M.condition(a, b)
	if a == "x" and b then return true end
	return false
end
function M.both(a, b)
	if a and b then return true end
	return false
end
function M.scale(first, size)
	local s = first.scale or 32 / size
	return s
end
function M.apply(t)
	t.calls = t.calls + 1
end
function M.call(t)
	M.apply(t)
end
function M.visible(enabled)
	local visible = not enabled
	return {visible = visible}
end
function M.grouped(a, b, c)
	local value = (a and b) or c
	return value
end
function M.text()
	local value = "words and or in a string"
	return value
end
return M
LUA
cat > tests/lua/test_cost.lua <<'LUA'
dofile(os.getenv("MUTANT_TEST_HELPER"))
_G.log = function() end
local cost = require("lib.cost")
local extra = require("lib.new_mutants")
check(cost.apply({}, 1, 2).same == nil, "different values are not the same")

check(extra.condition("x", true) == true, "matching name and fluid are accepted")
check(extra.condition("other", true) == false, "a different name is rejected")
check(extra.both(true, true) == true, "both operands are accepted")
check(extra.both(false, true) == false, "the left operand is required")
check(extra.scale({scale = 17}, 4) == 17, "explicit scale is kept")
local direct = {calls = 0}
extra.apply(direct)
check(direct.calls == 1, "apply runs")
local call_only = {calls = 0}
extra.call(call_only)
check(extra.visible(true).visible ~= nil, "visibility is present")
LUA
export MUTANT_TEST_HELPER=../helper.lua
before="$(cat lib/cost.lua lib/new_mutants.lua tests/lua/test_cost.lua)"
expect 0 'lib/cost.lua:3: warning: mutant survived: delete "t.time = 60 -- a comment with == and 5" (tests: tests/lua/test_cost.lua)'
expect 0 'lib/cost.lua:5: warning: mutant survived: delete "t.same = true"'
expect 0 'lib/cost.lua:8: warning: mutant survived: delete "t.unit = "s" -- a string value"'
expect 0 'mutant survived: drop "and b"'
expect 0 'mutant survived: drop "or 32 / size"'
expect 0 'mutant survived: delete call "M.apply(t)"'
expect 0 'mutant survived: drop not'
condition_line="$(grep -nE '^[[:space:]]*if a == "x" and b then' lib/new_mutants.lua | cut -d: -f1)"
both_line="$(grep -nE '^[[:space:]]*if a and b then' lib/new_mutants.lua | cut -d: -f1)"
scale_line="$(grep -nE '^[[:space:]]*local s = first.scale or' lib/new_mutants.lua | cut -d: -f1)"
call_line="$(grep -nE '^[[:space:]]*M\.apply\(t\)$' lib/new_mutants.lua | cut -d: -f1)"
not_line="$(grep -nE '^[[:space:]]*local visible = not enabled' lib/new_mutants.lua | cut -d: -f1)"
grouped_line="$(grep -nE '^[[:space:]]*local value = \(a and b\) or c' lib/new_mutants.lua | cut -d: -f1)"
text_line="$(grep -nE '^[[:space:]]*local value = "words and or in a string"' lib/new_mutants.lua | cut -d: -f1)"
for location in "$condition_line" "$both_line" "$scale_line" "$call_line" "$not_line"; do
  if [[ "$LAST_OUTPUT" != *"lib/new_mutants.lua:$location: warning: mutant survived:"* ]]; then
    echo "::error::expected a surviving mutant on lib/new_mutants.lua:$location"
    printf '%s\n' "$LAST_OUTPUT"
    exit 1
  fi
done
for location in "$grouped_line" "$text_line"; do
  if [[ "$LAST_OUTPUT" == *"lib/new_mutants.lua:$location: warning: mutant survived: drop "* ]]; then
    echo "::error::unexpected logical operand mutant on masked/nested line lib/new_mutants.lua:$location"
    printf '%s\n' "$LAST_OUTPUT"
    exit 1
  fi
done
expect 1 "lib/cost.lua:3: error: mutant survived" --strict

# The run left the mod as it was.
if [ "$(cat lib/cost.lua lib/new_mutants.lua tests/lua/test_cost.lua)" != "$before" ] || [ -e luac.out ]; then
  echo "::error::the mutant run changed the mod"
  exit 1
fi

# A strong test catches every mutant.
cat >> tests/lua/test_cost.lua <<'LUA'
check(cost.apply({}, 1, 2).time == 60, "time is 60")
check(cost.apply({}, 1, 1).same == true, "equal values are the same")
check(cost.apply({}, 1, 2).unit == "s", "unit is s")
check(extra.condition("x", false) == false, "fluid is required")
check(extra.both(true, false) == false, "the right operand is required")
check(extra.scale({}, 4) == 8, "scale fallback is used")
local invoked = {calls = 0}
extra.call(invoked)
check(invoked.calls == 1, "the call is kept")
check(extra.visible(false).visible == true, "disabled means visible")
check(extra.grouped(false, true, false) == false, "grouped left expression")
check(extra.grouped(false, true, true) == true, "grouped right expression")
check(extra.grouped(true, false, false) == false, "nested and is preserved")
check(extra.grouped(true, true, false) == true, "grouped and is true")
check(extra.text() == "words and or in a string", "logical words in strings are text")
LUA
expect 0 "0 survived"
expect 0 "mutants:" --strict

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


def condition(a, b):
    if a == "x" and b:
        return True
    return False


def both(a, b):
    if a and b:
        return True
    return False


def scale(first, size):
    value = first or 32 / size
    return value


def apply(state):
    state["calls"] = state["calls"] + 1


def call(state):
    apply(state)


def visible(enabled):
    value = not enabled
    return {"visible": value}


def grouped(a, b, c):
    value = (a and b) or c
    return value


def text():
    value = "words and or in a string"
    return value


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

    def test_new_mutants_weak(self):
        self.assertTrue(family.condition("x", True))
        self.assertFalse(family.condition("other", True))
        self.assertTrue(family.both(True, True))
        self.assertFalse(family.both(False, True))
        self.assertEqual(family.scale(17, 4), 17)
        direct = {"calls": 0}
        family.apply(direct)
        self.assertEqual(direct["calls"], 1)
        call_only = {"calls": 0}
        family.call(call_only)
        self.assertIsNotNone(family.visible(True)["visible"])
PYTHON
expect 0 "tools/family.py:8: warning: mutant survived: 1 -> 2 (tests: tools/tests/test_family.py)" --python
expect 0 'mutant survived: drop "and b"' --python
expect 0 'mutant survived: drop "or 32 / size"' --python
expect 0 'mutant survived: delete call "apply(state)"' --python
expect 0 'mutant survived: drop not' --python
py_grouped_line="$(grep -nE '^[[:space:]]+value = \(a and b\) or c' tools/family.py | cut -d: -f1)"
py_text_line="$(grep -nE '^[[:space:]]+value = "words and or in a string"' tools/family.py | cut -d: -f1)"
if [[ "$LAST_OUTPUT" == *"tools/family.py:$py_grouped_line: warning: mutant survived: drop "* ||
   "$LAST_OUTPUT" == *"tools/family.py:$py_text_line: warning: mutant survived: drop "* ]]; then
  echo "::error::unexpected Python logical operand mutant on a masked/nested line"
  printf '%s\n' "$LAST_OUTPUT"
  exit 1
fi
cat >> tools/tests/test_family.py <<'PYTHON'

    def test_new_mutants_strong(self):
        self.assertFalse(family.condition("x", False))
        self.assertFalse(family.both(True, False))
        self.assertEqual(family.scale(None, 4), 8)
        invoked = {"calls": 0}
        family.call(invoked)
        self.assertEqual(invoked["calls"], 1)
        self.assertIs(family.visible(False)["visible"], True)
        self.assertIs(family.grouped(False, True, False), False)
        self.assertIs(family.grouped(False, True, True), True)
        self.assertIs(family.grouped(True, False, False), False)
        self.assertIs(family.grouped(True, True, False), True)
        self.assertEqual(family.text(), "words and or in a string")
PYTHON
sed -i.bak 's/self.assertGreaterEqual(family.count(\["FAMILY:a", "FAMILY:b", "x"\]), 1)/self.assertEqual(family.count(["FAMILY:a", "FAMILY:b", "x"]), 2)/' tools/tests/test_family.py
rm tools/tests/test_family.py.bak
expect 0 "0 survived" --python

# A test package that reaches its module through helpers.py, as the skills do.
printf 'LIMIT = 3\n\n\ndef over(value):\n    return value > LIMIT\n' > skill/core.py
touch skill/tests/__init__.py
printf 'import importlib\nimport sys\nfrom pathlib import Path\n\n\ndef load():\n    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))\n    return importlib.import_module("core")\n' > skill/tests/helpers.py
printf 'import unittest\n\nfrom .helpers import load\n\n\nclass CoreTests(unittest.TestCase):\n    def test_over(self):\n        self.assertTrue(load().over(5))\n' > skill/tests/test_core.py
expect 0 "skill/core.py:5: warning: mutant survived: > -> >= (tests: skill/tests/test_core.py)" --python
expect 0 "mutants:" --python
if [ -n "$(find . -name __pycache__ -not -path './.git/*')" ]; then
  echo "::error::the Python mutant run left __pycache__ in the folder"
  exit 1
fi
echo "mutants self-test: ok"
