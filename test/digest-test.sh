#!/usr/bin/env bash
# Self-test of notes/digest.py against temporary git histories.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
check="$root/notes/digest.py"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"
mkdir -p "$repo"
git -C "$repo" init -q -b main
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
git -C "$repo" config core.attributesFile /dev/null

reset_files() {
  find "$repo" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf -- {} +
}

write_file() {
  local path="$1" content="$2"
  mkdir -p "$repo/$(dirname "$path")"
  printf '%s\n' "$content" > "$repo/$path"
}

commit_files() {
  local branch="$1" message="$2" parent="$3" path oid
  shift 3
  {
    printf 'commit refs/heads/%s\n' "$branch"
    printf 'author Test <test@example.com> 1700000000 +0000\n'
    printf 'committer Test <test@example.com> 1700000000 +0000\n'
    printf 'data %s\n%s\n' "${#message}" "$message"
    if [ -n "$parent" ]; then
      printf 'from %s\n' "$parent"
    fi
    printf 'deleteall\n'
    for path in "$@"; do
      oid="$(git -C "$repo" hash-object -w -- "$repo/$path")"
      printf 'M 100644 %s %s\n' "$oid" "$path"
    done
    printf '\n'
  } | git -C "$repo" fast-import --quiet
  git -C "$repo" rev-parse "$branch"
}

make_base() {
  local label="$1" info="$2" control="${3:-script = {}}" extra_path="${4:-}" extra_content="${5:-}"
  local -a paths=(info.json settings.lua control.lua tools/types/storage.lua)
  reset_files
  write_file info.json "$info"
  write_file settings.lua 'data:extend({ {name = "old-setting", default_value = false} })'
  write_file control.lua "$control"
  write_file tools/types/storage.lua 'return { old_field = true }'
  if [ -n "$extra_path" ]; then
    write_file "$extra_path" "$extra_content"
    paths+=("$extra_path")
  fi
  commit_files "base-$label" "base $label" '' "${paths[@]}"
}

make_case() {
  local label="$1" parent="$2"
  shift 2
  commit_files "case-$label" "$label" "$parent" "$@"
}

capture_digest() {
  local base="$1" head="$2"
  DIGEST_BASE="$base"
  DIGEST_HEAD="$head"
  set +e
  DIGEST_OUTPUT="$(cd "$repo" && python3 -I "$check" "$base" "$head" 2>&1)"
  DIGEST_STATUS=$?
  set -e
}

expect_status() {
  local expected="$1"
  if [ "$DIGEST_STATUS" -ne "$expected" ]; then
    echo "::error::expected digest exit $expected, got $DIGEST_STATUS:"
    printf '%s\n' "$DIGEST_OUTPUT"
    exit 1
  fi
}

for arg_count in 0 1; do
  set +e
  if [ "$arg_count" -eq 0 ]; then
    usage_output="$(python3 -I "$check" 2>&1)"
  else
    usage_output="$(python3 -I "$check" base-sha 2>&1)"
  fi
  usage_status=$?
  set -e
  if [ "$usage_status" -ne 2 ] || [ "$usage_output" != 'usage: digest.py <base sha> <head sha>' ]; then
    echo "::error::digest.py with $arg_count arguments should print usage and exit 2"
    printf '%s\n' "$usage_output"
    exit 1
  fi
done

expect_contains() {
  local text="$1"
  if [[ "$DIGEST_OUTPUT" != *"$text"* ]]; then
    echo "::error::digest output did not contain: $text"
    git -C "$repo" diff --no-renames --name-status "$DIGEST_BASE...$DIGEST_HEAD"
    printf '%s\n' "$DIGEST_OUTPUT"
    exit 1
  fi
}

expect_not_contains() {
  local text="$1"
  if [[ "$DIGEST_OUTPUT" == *"$text"* ]]; then
    echo "::error::digest output unexpectedly contained: $text"
    printf '%s\n' "$DIGEST_OUTPUT"
    exit 1
  fi
}

info='{"name":"test-mod","version":"1.0.0","factorio_version":"2.0","dependencies":["? foo"]}'
base="$(make_base no-change "$info")"
write_file README.md 'A harmless documentation edit.'
head="$(make_case no-change "$base" info.json settings.lua control.lua tools/types/storage.lua README.md)"
capture_digest "$base" "$head"
expect_status 0
expect_contains 'No change a running save would notice.'

base="$(make_base dependencies "$info")"
write_file info.json '{"name":"test-mod","version":"1.0.0","factorio_version":"2.1","dependencies":["foo","+ bar >= 1.2","+ Flare Stack >= 1.4.0"]}'
head="$(make_case dependencies "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains '### Dependencies'
expect_contains "- changed: \`? foo\` → \`foo\`"
expect_contains "- added: \`+ bar >= 1.2\`"
expect_contains "- added: \`+ Flare Stack >= 1.4.0\`"
expect_contains "Factorio version \`2.0\` → \`2.1\`"
expect_not_contains $'\n+ '

info='{"name":"test-mod","version":"1.0.0","dependencies":["foo >= 1.0","foo < 2.0"]}'
base="$(make_base duplicate-dependencies "$info")"
write_file info.json '{"name":"test-mod","version":"1.0.0","dependencies":["foo >= 1.0","foo > 3.0"]}'
head="$(make_case duplicate-dependencies "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains "- added: \`foo > 3.0\`"
expect_contains "- removed: \`foo < 2.0\`"
expect_not_contains '- changed:'

base="$(make_base settings '{"name":"test-mod","version":"1.0.0","dependencies":[]}')"
write_file settings.lua 'data:extend({ {name = "old-setting", default_value = true}, {name = "new-setting", default_value = false} })'
head="$(make_case settings "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains '### Startup settings'
expect_contains "\`settings.lua\`"
expect_contains "  - added setting \`new-setting\`"
expect_not_contains "added setting \`old-setting\`"
expect_not_contains "removed setting \`old-setting\`"
expect_contains '  - was `'
expect_contains '  - now `'

base="$(make_base migration '{"name":"test-mod","version":"1.0.0","dependencies":[]}')"
write_file tools/types/storage.lua 'return { new_field = true }'
write_file migrations/1.2.0.lua 'game.print("migrated")'
head="$(make_case migration "$base" info.json settings.lua control.lua tools/types/storage.lua migrations/1.2.0.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains '### Migrations'
expect_contains "\`migrations/1.2.0.lua\`"
expect_not_contains '⚠'

base="$(make_base storage-warning '{"name":"test-mod","version":"1.0.0","dependencies":[]}')"
write_file tools/types/storage.lua 'return { old_field = true, changed = true }'
head="$(make_case storage-warning "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains '⚠ storage changed without a migration'

base="$(make_base storage-field '{"name":"test-mod","version":"1.0.0","dependencies":[]}')"
write_file control.lua 'storage.new_field = {}'
head="$(make_case storage-field "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains '⚠ storage changed without a migration'

base="$(make_base storage-handler '{"name":"test-mod","version":"1.0.0","dependencies":[]}' 'script.on_configuration_changed(function() end)')"
write_file control.lua $'script.on_configuration_changed(function() end)\nstorage.new_field = {}'
head="$(make_case storage-handler "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_not_contains '⚠'

base="$(make_base handler-in-test '{"name":"test-mod","version":"1.0.0","dependencies":[]}')"
write_file control.lua 'storage.new_field = {}'
write_file tests/t.lua 'script.on_configuration_changed(function() end)'
head="$(make_case handler-in-test "$base" info.json settings.lua control.lua tools/types/storage.lua tests/t.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains '⚠ storage changed without a migration'
expect_not_contains '### Event handlers'

base="$(make_base deleted-migration '{"name":"test-mod","version":"1.0.0","dependencies":[]}' 'script = {}' 'migrations/old.lua' 'return {}')"
write_file control.lua 'storage.new_field = {}'
head="$(make_case deleted-migration "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains '⚠ storage changed without a migration'

base="$(make_base event-handler '{"name":"test-mod","version":"1.0.0","dependencies":[]}')"
write_file control.lua $'script = {}\nscript.on_event(defines.events.on_tick, function() end)'
head="$(make_case event-handler "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains '### Event handlers'
expect_contains "\`control.lua\`"

info='{"name":"test-mod","version":"1.0.0","dependencies":["(?) foo >= 1.0"]}'
base="$(make_base dependency-condition "$info")"
write_file info.json '{"name":"test-mod","version":"1.0.0","dependencies":["(?) foo < 2.0"]}'
head="$(make_case dependency-condition "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains "\`(?) foo >= 1.0\`"
expect_contains "\`(?) foo < 2.0\`"

base="$(make_base missing-base '{"name":"test-mod","version":"1.0.0","dependencies":[]}')"
write_file README.md 'A harmless documentation edit.'
head="$(make_case missing-base "$base" info.json settings.lua control.lua tools/types/storage.lua README.md)"
capture_digest missing-base "$head"
expect_status 2
expect_contains 'fatal:'

base="$(make_base removed-file '{"name":"test-mod","version":"1.0.0","dependencies":[]}' 'script = {}' 'prototypes/removed.lua' 'return {}')"
head="$(make_case removed-file "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 0
expect_contains '### Removed files'
expect_contains "\`prototypes/removed.lua\`"

base="$(make_base merge-base '{"name":"test-mod","version":"1.0.0","dependencies":["a >= 1"]}')"
write_file README.md 'PR change.'
head="$(make_case merge-base "$base" info.json settings.lua control.lua tools/types/storage.lua README.md)"
write_file info.json '{"name":"test-mod","version":"1.0.0","dependencies":["a >= 2"]}'
base_after_hotfix="$(make_case merge-base-hotfix "$base" info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base_after_hotfix" "$head"
expect_status 0
expect_contains 'No change a running save would notice.'

base="$(make_base no-merge-base '{"name":"test-mod","version":"1.0.0","dependencies":[]}')"
head="$(commit_files disconnected-head disconnected '' info.json settings.lua control.lua tools/types/storage.lua)"
capture_digest "$base" "$head"
expect_status 2

echo 'digest self-test: ok'
