#!/usr/bin/env bash
# Self-test of lua/check-archive.py against temporary release archives.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
check="$root/lua/check-archive.py"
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
  local message="$1" path oid
  shift
  {
    printf 'commit refs/heads/main\n'
    printf 'author Test <test@example.com> 1700000000 +0000\n'
    printf 'committer Test <test@example.com> 1700000000 +0000\n'
    printf 'data %s\n%s\n' "${#message}" "$message"
    if git -C "$repo" rev-parse --verify HEAD >/dev/null 2>&1; then
      printf 'from %s\n' "$(git -C "$repo" rev-parse HEAD)"
    fi
    printf 'deleteall\n'
    for path in "$@"; do
      oid="$(git -C "$repo" hash-object -w -- "$repo/$path")"
      printf 'M 100644 %s %s\n' "$oid" "$path"
    done
    printf '\n'
  } | git -C "$repo" fast-import --quiet
}

expect() {
  local expected="$1" text="$2" output status
  set +e
  output="$(python3 -I "$check" "$repo" 2>&1)"
  status=$?
  set -e
  if [ "$status" -ne "$expected" ] || [[ "$output" != *"$text"* ]]; then
    echo "::error::expected exit $expected with '$text', got $status:"
    printf '%s\n' "$output"
    exit 1
  fi
}

reset_files
write_file info.json '{"name":"test-mod","version":"1.0.0"}'
write_file data.lua 'return {}'
commit_files base info.json data.lua
expect 0 'archive: 2 files, no scripts'

write_file graphics/make_art.py 'pass'
commit_files script info.json data.lua graphics/make_art.py
expect 1 'graphics/make_art.py'

write_file .gitattributes '*.py export-ignore'
commit_files ignored-script info.json data.lua graphics/make_art.py .gitattributes
expect 0 'archive: 3 files, no scripts'

write_file tools/RUN.BAT '@echo off'
commit_files uppercase-extension info.json data.lua graphics/make_art.py .gitattributes tools/RUN.BAT
expect 1 'tools/RUN.BAT'

reset_files
write_file info.json '{"name":"test-mod","version":"1.0.0"}'
write_file data.lua 'return {}'
write_file changes/x.py 'pass'
write_file release-notes.txt 'Release notes'
commit_files release-notes info.json data.lua changes/x.py release-notes.txt
expect 0 'archive: 2 files, no scripts'

reset_files
write_file mods/example/info.json '{"name":"test-mod","version":"1.0.0"}'
write_file mods/example/data.lua 'return {}'
write_file sibling/generate.py 'pass'
commit_files nested-mod mods/example/info.json mods/example/data.lua sibling/generate.py
expect_nested="$(python3 -I "$check" "$repo/mods/example" 2>&1)"
if [[ "$expect_nested" != 'archive: 2 files, no scripts' ]]; then
  echo '::error::the nested mod archive must not include files from a sibling directory:'
  printf '%s\n' "$expect_nested"
  exit 1
fi

reset_files
write_file data.lua 'return {}'
commit_files missing-info data.lua
expect 1 'info.json is missing from the root'

mkdir -p "$tmp/no-git"
output="$(python3 -I "$check" "$tmp/no-git" 2>&1)"
if [[ "$output" != 'archive: not a git repository, skipped' ]]; then
  echo '::error::a directory outside git must be skipped:'
  printf '%s\n' "$output"
  exit 1
fi

echo 'archive self-test: ok'
