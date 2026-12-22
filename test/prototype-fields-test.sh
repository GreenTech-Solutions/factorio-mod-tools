#!/usr/bin/env bash
# Self-test of lua/check-prototype-fields.py using a tiny temporary API library.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
check="$repo/lua/check-prototype-fields.py"
# shellcheck source=lua/versions.sh
source "$repo/lua/versions.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
library="$work/library"
mkdir -p "$library/prototype-api/prototypes"
cat > "$library/prototype-api/data.lua" <<'LUA'
---@field ["recipe"] table<string, RecipePrototype>
---@field ["simple-entity"] table<string, SimpleEntityPrototype>
LUA
cat > "$library/prototype-api/prototypes/Prototype.lua" <<'LUA'
---@class (exact) Prototype
---@field name string
LUA
cat > "$library/prototype-api/prototypes/RecipePrototype.lua" <<'LUA'
---@class (exact) RecipePrototype:Prototype
---@field energy_required? number
---@field categories string[]
LUA
cat > "$library/prototype-api/prototypes/EntityPrototype.lua" <<'LUA'
---@class (exact) EntityPrototype:Prototype
---@field max_health number
LUA
cat > "$library/prototype-api/prototypes/SimpleEntityPrototype.lua" <<'LUA'
---@class (exact) SimpleEntityPrototype:EntityPrototype
---@field picture table
LUA

expect() {
  local wanted_code="$1" wanted_text="$2" dir="$3" output code
  set +e
  output="$(python3 "$check" "$dir" "$library" 2>&1)"
  code=$?
  set -e
  if [ "$code" -ne "$wanted_code" ] || [[ "$output" != *"$wanted_text"* ]]; then
    echo "::error::expected exit $wanted_code containing '$wanted_text', got $code:"
    printf '%s\n' "$output"
    exit 1
  fi
}

make_mod() {
  local name="$1"
  mkdir -p "$work/$name"
  printf '{"name":"prototype-check-test","factorio_version":"2.1"}\n' > "$work/$name/info.json"
  printf '%s\n' 'data:extend({' > "$work/$name/data.lua"
}

make_mod removed
printf '%s\n' '  { type = "recipe", name = "x", category = "crafting" }' '})' >> "$work/removed/data.lua"
expect 1 'data.lua:2: error: RecipePrototype::category was removed in 2.1.7, use categories' "$work/removed"

make_mod inherited
printf '%s\n' '  { type = "simple-entity", name = "x", build_base_evolution_requirement = 1 }' '})' >> "$work/inherited/data.lua"
expect 1 'SimpleEntityPrototype::build_base_evolution_requirement was removed in 2.1.7' "$work/inherited"

make_mod quoted
printf '%s\n' '  { type = "recipe", name = "x", ["category"] = "crafting" }' '})' >> "$work/quoted/data.lua"
expect 1 'data.lua:2: error: RecipePrototype::category' "$work/quoted"

make_mod typo
printf '%s\n' '  { type = "recipe", name = "x", energy_requird = 2 }' '})' >> "$work/typo/data.lua"
expect 0 'warning: RecipePrototype has no field energy_requird, did you mean energy_required?' "$work/typo"

make_mod own-field
printf '%s\n' '  { type = "recipe", name = "x", rigor_blacklist = true }' '})' >> "$work/own-field/data.lua"
expect 0 'prototype fields: 1 tables, 0 error(s), 0 warning(s)' "$work/own-field"

make_mod product
printf '%s\n' '  { type = "recipe", name = "x", amount = 5, category = "crafting" }' '})' >> "$work/product/data.lua"
expect 0 'prototype fields: 0 tables, 0 error(s), 0 warning(s)' "$work/product"

make_mod function-field
cat >> "$work/function-field/data.lua" <<'LUA'
  { type = "recipe", name = "x", callback = function()
      category = "inside-function"
    end }
})
LUA
expect 0 'prototype fields: 1 tables, 0 error(s), 0 warning(s)' "$work/function-field"

make_mod comments-and-strings
cat >> "$work/comments-and-strings/data.lua" <<'LUA'
  --[=[ { type = "recipe", name = "long-comment", category = "crafting" } ]=]
  -- { type = "recipe", name = "comment", category = "crafting" }
  { type = "recipe", name = "x", description = "category = this is a string", note = [[category = this is a long string]] }
})
LUA
expect 0 'prototype fields: 1 tables, 0 error(s), 0 warning(s)' "$work/comments-and-strings"

make_mod line-numbers
printf '%b' '  { type = "recipe", name = "first",\n category = "x" },\n\f  { type = "recipe", name = "second",\n category = "x" }\n})\n' >> "$work/line-numbers/data.lua"
expect 1 'data.lua:3: error: RecipePrototype::category' "$work/line-numbers"
expect 1 'data.lua:5: error: RecipePrototype::category' "$work/line-numbers"

make_mod non-utf8
python3 - "$work/non-utf8/data.lua" <<'PY'
import pathlib, sys
pathlib.Path(sys.argv[1]).write_bytes(b'-- bad byte: \xe9\n{ type = "recipe", name = "x", category = "crafting" }\n')
PY
expect 1 'data.lua:2: error: RecipePrototype::category' "$work/non-utf8"

make_mod excluded
mkdir -p "$work/excluded/tests"
printf '%s\n' '{ type = "recipe", name = "x", category = "crafting" }' > "$work/excluded/tests/data.lua"
expect 0 'prototype fields: 0 tables, 0 error(s), 0 warning(s)' "$work/excluded"

make_mod old-version
printf '{"name":"prototype-check-test","factorio_version":"2.0"}\n' > "$work/old-version/info.json"
printf '%s\n' '{ type = "recipe", name = "x", category = "crafting" }' > "$work/old-version/data.lua"
expect 0 'skipped (factorio_version 2.0, requires 2.1)' "$work/old-version"

mkdir -p "$work/empty-library/prototype-api/prototypes"
set +e
output="$(python3 "$check" "$work/removed" "$work/empty-library" 2>&1)"
code=$?
set -e
if [ "$code" -ne 2 ] || [[ "$output" != *'no prototype type mapping or classes'* ]]; then
  echo "::error::expected exit 2 for empty prototype library, got $code:"
  printf '%s\n' "$output"
  exit 1
fi

make_mod eof-comment
printf '%s' '  { type = "recipe", name = "x", categories = { "crafting" } } }) --' >> "$work/eof-comment/data.lua"
expect 0 'prototype fields: 1 tables, 0 error(s), 0 warning(s)' "$work/eof-comment"

make_mod comparison
printf '%s\n' '  { type = "recipe", name = "x", enabled = category == "a" }' '})' >> "$work/comparison/data.lua"
expect 0 'prototype fields: 1 tables, 0 error(s), 0 warning(s)' "$work/comparison"

make_mod wrapped-function
printf '%s\n' '  { type = "recipe", name = "x", cb = wrap(function() local a, category = 1, 2 end) }' '})' >> "$work/wrapped-function/data.lua"
expect 0 'prototype fields: 1 tables, 0 error(s), 0 warning(s)' "$work/wrapped-function"

make_mod after-wrapped-function
cat >> "$work/after-wrapped-function/data.lua" <<'LUA'
  { type = "recipe", name = "x",
    cb = wrap(function() local a, category = 1, 2 end),
    category = "a" }
})
LUA
expect 1 'data.lua:4: error: RecipePrototype::category was removed in 2.1.7, use categories' "$work/after-wrapped-function"
expect 1 'prototype fields: 1 tables, 1 error(s), 0 warning(s)' "$work/after-wrapped-function"

make_mod loop-do
cat >> "$work/loop-do/data.lua" <<'LUA'
  { type = "recipe", name = "x", cb = function()
      for i = 1, 2 do
        do local z = 1 end
      end
      category = 1
    end }
})
LUA
expect 0 'prototype fields: 1 tables, 0 error(s), 0 warning(s)' "$work/loop-do"

make_mod after-loop-do
cat >> "$work/after-loop-do/data.lua" <<'LUA'
  { type = "recipe", name = "x", cb = function()
      for i = 1, 2 do
        do local z = 1 end
      end
      category = 1
    end,
    category = "a" }
})
LUA
expect 1 'data.lua:8: error: RecipePrototype::category was removed in 2.1.7, use categories' "$work/after-loop-do"
expect 1 'prototype fields: 1 tables, 1 error(s), 0 warning(s)' "$work/after-loop-do"

make_mod after-nested-call
printf '%s\n' '  { type = "recipe", name = "x", ingredients = f({1}), category = "a" }' '})' >> "$work/after-nested-call/data.lua"
expect 1 'data.lua:2: error: RecipePrototype::category was removed in 2.1.7, use categories' "$work/after-nested-call"
expect 1 'prototype fields: 1 tables, 1 error(s), 0 warning(s)' "$work/after-nested-call"

make_mod concat-type
printf '%s\n' '  { type = "recipe" .. suffix, name = "x", category = "crafting" }' '})' >> "$work/concat-type/data.lua"
expect 0 'prototype fields: 0 tables, 0 error(s), 0 warning(s)' "$work/concat-type"

make_mod non-ascii-id
cat > "$work/non-ascii-id/data.lua" <<'LUA'
local café = 1
data:extend({
  { type = "recipe", name = "x", categories = { "crafting" } }
})
LUA
expect 0 'prototype fields: 1 tables, 0 error(s), 0 warning(s)' "$work/non-ascii-id"

# The installed API regression check protects the real recipe category case.
real_library="${FACTORIO_LUA_HOME:-$HOME/.local/share/factorio-lua}/fmtk/$factorio_api_version/factorio/library"
make_mod real-api
printf '%s\n' '  { type = "recipe", name = "x", category = "crafting" }' '})' >> "$work/real-api/data.lua"
expect 1 'RecipePrototype::category was removed in 2.1.7, use categories' "$work/real-api" # small library
set +e
output="$(python3 "$check" "$work/real-api" "$real_library" 2>&1)"
code=$?
set -e
if [ "$code" -ne 1 ] || [[ "$output" != *'data.lua:2: error: RecipePrototype::category was removed in 2.1.7, use categories'* ]]; then
  echo "::error::expected the real Factorio 2.1 API to reject recipe.category, got $code:"
  printf '%s\n' "$output"
  exit 1
fi

echo 'prototype fields self-test: ok'
