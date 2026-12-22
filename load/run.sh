#!/usr/bin/env bash
# Load the mod on a new map and, when supplied, once on each save archive.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
py() { python3 -I "$here/$1" "${@:2}"; }

mod_path="${MOD_PATH:-}"
mods_lock="${MODS_LOCK:-}"
mods_cache="${MODS_CACHE:-}"
work_dir="${WORK_DIR:-}"
game="${FACTORIO_GAME_VERSION:-}"
ticks="${FACTORIO_TICKS:-600}"
saves="${FACTORIO_SAVES:-}"
settings="${FACTORIO_SETTINGS:-}"
log_required="${FACTORIO_LOG_REQUIRED:-}"
log_forbidden="${FACTORIO_LOG_FORBIDDEN:-}"
without_quality="${FACTORIO_WITHOUT_QUALITY:-warn}"
case_mods_dir=""
quality_case=false
quality_error_line=""

fail() {
  echo "error: $*" >&2
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "### Factorio load failed"
      echo
      echo "$*"
    } >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 1
}

case "$without_quality" in
  warn|error|off) ;;
  *) fail "without-quality must be warn, error, or off" ;;
esac

[[ "$ticks" =~ ^[0-9]+$ ]] && [ "$ticks" -gt 0 ] || fail "ticks must be a positive integer"
[ -d "$mod_path" ] || fail "mod path does not exist"
[ -f "$mods_lock" ] || fail "resolved mod lock is missing"
[ -d "$mods_cache" ] || mkdir -p "$mods_cache" || fail "cannot create the mod cache"
[ -n "$work_dir" ] || fail "working directory is missing"

py mods.py fetch --lock "$mods_lock" --dir "$mods_cache" || fail "could not download the required mods"

game_dir="$work_dir/factorio-$game"
factorio_bin="$game_dir/factorio/bin/x64/factorio"
if [ ! -x "$factorio_bin" ]; then
  if [ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]; then
    fail "the headless build requires a Linux x64 runner"
  fi
  echo "Downloading Factorio $game headless"
  mkdir -p "$game_dir" || fail "cannot create the Factorio directory"
  if ! curl -fSL --retry 3 --retry-delay 2 \
    -o "$game_dir/factorio.tar.xz" \
    "https://factorio.com/get-download/$game/headless/linux64"; then
    fail "could not download Factorio $game"
  fi
  tar -xJf "$game_dir/factorio.tar.xz" -C "$game_dir" || fail "could not unpack Factorio $game"
  rm -f "$game_dir/factorio.tar.xz"
fi

built="$("$factorio_bin" --version < /dev/null | sed -n 's/^Version: \([0-9.]*\).*/\1/p' | head -1)"
[ "$built" = "$game" ] || fail "downloaded Factorio $built, expected $game"
echo "Factorio $game"

mods_dir="$work_dir/mods"
py mods.py assemble --lock "$mods_lock" --cache "$mods_cache" --mod-path "$mod_path" --out "$mods_dir" \
  || fail "could not assemble the mod directory"
case_mods_dir="$mods_dir"
if [ -n "$settings" ]; then
  py mod_settings.py write "$mods_dir/mod-settings.dat" --game "$game" --settings "$settings" \
    || fail "could not write startup settings"
fi

run_case() {
  local name="$1" run_dir="$2"; shift 2
  local output="$run_dir/$name.txt" log="$run_dir/factorio-current.log" code error_line check_output
  mkdir -p "$run_dir/config" || fail "cannot create the Factorio run directory"
  printf '[path]\nread-data=__PATH__executable__/../../data\nwrite-data=%s\n[other]\nenable-new-mods=false\n' "$run_dir" > "$run_dir/config.ini"
  echo "Running $name"
  if timeout --signal=TERM 1500 "$factorio_bin" -c "$run_dir/config.ini" --mod-directory "$case_mods_dir" "$@" \
    < /dev/null > "$output" 2>&1; then
    if [ -n "$log_required" ] || [ -n "$log_forbidden" ]; then
      if check_output="$(py log_check.py --log "$log" --required "$log_required" --forbidden "$log_forbidden" 2>&1)"; then
        :
      else
        echo "::error title=Factorio log check failed::$name"
        printf '%s\n' "$check_output" >&2
        if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
          {
            printf '| %s | FAILED, log check |\n\n' "$name"
            echo 'Factorio log check output:'
            echo
            echo '```text'
            printf '%s\n' "$check_output"
            echo '```'
          } >> "$GITHUB_STEP_SUMMARY"
        fi
        return 1
      fi
    fi
    echo "ok   $name"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '| %s | ok |\n' "$name" >> "$GITHUB_STEP_SUMMARY"
    fi
    return 0
  else
    code=$?
  fi
  error_line="$(awk '/ Error |Failed to load|Error:/ { print; exit }' "$log" "$output" 2>/dev/null | cut -c1-900)"
  [ -n "$error_line" ] || error_line="$(tail -n 20 "$output" 2>/dev/null | cut -c1-900)"
  if [ "$quality_case" = true ]; then
    quality_error_line="$(printf '%s\n' "$error_line" | awk 'NF { print; exit }')"
    [ -n "$quality_error_line" ] || quality_error_line="$name exited with code $code"
    return 1
  fi
  echo "::error title=Factorio load failed::${name} exited with code $code"
  if [ -n "$error_line" ]; then
    printf '%s\n' "$error_line" >&2
  fi
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      printf '| %s | FAILED, exit code %s |\n\n' "$name" "$code"
      echo 'First error from the Factorio log or command output:'
      echo
      echo '```text'
      printf '%s\n' "$error_line"
      echo '```'
    } >> "$GITHUB_STEP_SUMMARY"
  fi
  return 1
}

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Factorio load, version $game"
    echo
    echo '| Run | Result |'
    echo '| --- | --- |'
  } >> "$GITHUB_STEP_SUMMARY"
fi

new_game_dir="$work_dir/new-game"
mkdir -p "$new_game_dir" || fail "cannot create the new-game directory"
run_case "new map create" "$new_game_dir" --create "$new_game_dir/map.zip" || exit $?
[ -s "$new_game_dir/map.zip" ] || fail "Factorio did not create a map archive"
run_case "new map ticks" "$new_game_dir" --benchmark "$new_game_dir/map.zip" \
  --benchmark-ticks "$ticks" --benchmark-runs 1 || exit $?

# Headless Factorio loads no images or sounds, so a prototype that names a missing file passes every run above
# and a game with graphics refuses to start. The dump lists every file the prototypes name.
api="$game_dir/factorio/doc-html/prototype-api.json"
if [ ! -f "$api" ]; then
  api="$work_dir/prototype-api-$game.json"
  [ -s "$api" ] || curl -fsSL --retry 3 --retry-delay 2 -o "$api" "https://lua-api.factorio.com/$game/prototype-api.json" \
    || { rm -f "$api"; echo "No prototype-api.json for $game: fields the game ignores count as loaded"; }
fi
# Not run_case: the log checks are for runs of the game, and a dump stops after the data stage.
echo "Running data dump"
if ! timeout --signal=TERM 1500 "$factorio_bin" -c "$new_game_dir/config.ini" --mod-directory "$mods_dir" --dump-data \
  < /dev/null > "$new_game_dir/data-dump.txt" 2>&1; then
  tail -n 20 "$new_game_dir/data-dump.txt" >&2
  fail "Factorio could not dump the prototypes"
fi
dump="$new_game_dir/script-output/data-raw-dump.json"
files_args=(--dump "$dump" --mods "$mods_dir" --data "$game_dir/factorio/data"
  --game-list "$here/../lua/game-assets.txt.gz" --game-version "$game")
[ -f "$api" ] && files_args+=(--api "$api")
files_status=0
if files_output="$(py files_check.py "${files_args[@]}" 2>&1)"; then
  printf '%s\n' "$files_output"
  while IFS= read -r line; do
    echo "::warning title=File named by a prototype is missing::${line#warning: }"
  done < <(printf '%s\n' "$files_output" | grep '^warning' | cut -c1-900)
  echo "ok   missing files"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf '| missing files | ok |\n' >> "$GITHUB_STEP_SUMMARY"
  fi
else
  printf '%s\n' "$files_output" >&2
  echo "::error title=Missing files::A prototype names a file that does not exist; a game with graphics will not start"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      printf '| missing files | FAILED |\n\n'
      echo 'Files named by prototypes that do not exist:'
      echo
      echo '```text'
      printf '%s\n' "$files_output" | sed -n '/^missing/,$p' | head -60
      echo '```'
    } >> "$GITHUB_STEP_SUMMARY"
  fi
  files_status=1
fi

icons_args=(--dump "$dump" --mods "$mods_dir" --data "$game_dir/factorio/data"
  --game-sizes "$here/../lua/game-png-sizes.txt.gz" --game-version "$game")
[ -f "$api" ] && icons_args+=(--api "$api")
icons_status=0
if icons_output="$(py icons_check.py "${icons_args[@]}" 2>&1)"; then
  printf '%s\n' "$icons_output"
  while IFS= read -r line; do
    case "$line" in
      warning:*) echo "::warning title=Icon size::${line#warning: }" ;;
    esac
  done <<< "$icons_output"
  echo "ok   icon sizes"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf '| icon sizes | ok |\n' >> "$GITHUB_STEP_SUMMARY"
  fi
else
  icons_status=$?
  printf '%s\n' "$icons_output" >&2
  while IFS= read -r line; do
    case "$line" in
      error:*) echo "::error title=Icon size::${line#error: }" ;;
      warning:*) echo "::warning title=Icon size::${line#warning: }" ;;
    esac
  done <<< "$icons_output"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      printf '| icon sizes | FAILED |\n\n'
      echo 'Icons that do not fit their PNG dimensions:'
      echo
      echo '```text'
      printf '%s\n' "$icons_output" | head -60
      echo '```'
    } >> "$GITHUB_STEP_SUMMARY"
  fi
fi

if [ "$files_status" -ne 0 ] || [ "$icons_status" -ne 0 ]; then
  exit 1
fi

if [ -n "$saves" ]; then
  if [[ "$saves" = /* ]]; then
    saves_dir="$saves"
  else
    saves_dir="$GITHUB_WORKSPACE/$saves"
  fi
  [ -d "$saves_dir" ] || fail "saves directory does not exist: $saves"
  shopt -s nullglob
  save_files=("$saves_dir"/*.zip)
  if [ "${#save_files[@]}" -eq 0 ]; then
    echo "No save archives found in $saves"
  fi
  index=0
  for save in "${save_files[@]}"; do
    index=$((index + 1))
    save_name="$(basename "$save" .zip)"
    save_dir="$work_dir/save-$index"
    mkdir -p "$save_dir" || fail "cannot create the run directory for $save_name"
    run_case "save $save_name" "$save_dir" --benchmark "$save" \
      --benchmark-ticks "$ticks" --benchmark-runs 1 || exit $?
  done
fi

if [ "$without_quality" != off ]; then
  IFS=. read -r game_major game_minor _ <<< "$game"
  if [ "$game_major" -lt 2 ] || { [ "$game_major" -eq 2 ] && [ "$game_minor" -lt 1 ]; }; then
    quality_result="skipped without quality: Factorio $game"
    echo "$quality_result"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '%s\n' "$quality_result" >> "$GITHUB_STEP_SUMMARY"
    fi
  else
    quality_check=""
    if quality_check="$(py mods.py needs-quality --lock "$mods_lock" --cache "$mods_cache" --mod-path "$mod_path" 2>&1)"; then
      if [ -n "$quality_check" ]; then
        quality_names="${quality_check//$'\n'/, }"
        quality_result="skipped without quality: required by $quality_names"
        echo "$quality_result"
        if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
          printf '%s\n' "$quality_result" >> "$GITHUB_STEP_SUMMARY"
        fi
      else
        quality_mods_dir="$work_dir/mods-without-quality"
        quality_run_dir="$work_dir/without-quality"
        if ! py mods.py assemble --lock "$mods_lock" --cache "$mods_cache" --mod-path "$mod_path" \
          --out "$quality_mods_dir" --without-quality; then
          quality_error_line="could not assemble mod directory without quality"
        elif [ -n "$settings" ] && ! py mod_settings.py write "$quality_mods_dir/mod-settings.dat" --game "$game" --settings "$settings"; then
          quality_error_line="could not write startup settings without quality"
        else
          mkdir -p "$quality_run_dir" || quality_error_line="cannot create the run directory without quality"
          if [ -z "$quality_error_line" ]; then
            old_log_required="$log_required" old_log_forbidden="$log_forbidden"
            log_required="" log_forbidden=""
            case_mods_dir="$quality_mods_dir"
            quality_case=true
            if ! run_case "without quality create" "$quality_run_dir" --create "$quality_run_dir/map.zip"; then
              :
            elif [ ! -s "$quality_run_dir/map.zip" ]; then
              quality_error_line="Factorio did not create a map archive without quality"
            elif ! run_case "without quality benchmark" "$quality_run_dir" --benchmark "$quality_run_dir/map.zip" \
              --benchmark-ticks "$ticks" --benchmark-runs 1; then
              :
            fi
            quality_case=false
            case_mods_dir="$mods_dir"
            log_required="$old_log_required" log_forbidden="$old_log_forbidden"
          fi
        fi
        if [ -n "$quality_error_line" ]; then
          first_line="${quality_error_line%%$'\n'*}"
          if [ "$without_quality" = error ]; then
            echo "::error title=Factorio load without quality::$first_line"
          else
            echo "::warning title=Factorio load without quality::$first_line"
          fi
          if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
            printf 'without quality | FAILED: %s\n' "$first_line" >> "$GITHUB_STEP_SUMMARY"
          fi
          if [ "$without_quality" = error ]; then
            exit 1
          fi
        fi
      fi
    else
      quality_error_line="the check without quality could not be prepared"
      if [ "$without_quality" = error ]; then
        echo "::error title=Factorio load without quality::$quality_error_line"
      else
        echo "::warning title=Factorio load without quality::$quality_error_line"
      fi
      if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        printf '%s\n' "$quality_error_line" >> "$GITHUB_STEP_SUMMARY"
      fi
      if [ "$without_quality" = error ]; then
        exit 1
      fi
    fi
  fi
fi

echo "Loaded $mod_path in Factorio $game"
