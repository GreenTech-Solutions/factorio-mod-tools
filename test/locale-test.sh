#!/usr/bin/env bash
# Self-test of lua/check-locale.py against disposable locale files.
set -euo pipefail

check="$(cd "$(dirname "$0")/.." && pwd)/lua/check-locale.py"
repo="$(mktemp -d)"
trap 'rm -rf "$repo"' EXIT

reset_case() {
  rm -rf "$repo/locale"
  mkdir -p "$repo/locale/en" "$repo/locale/ru"
}

pair() {
  printf '%s\n' "$1" > "$repo/locale/en/base.cfg"
  printf '%s\n' "$2" > "$repo/locale/ru/base.cfg"
}

expect() {
  local code="$1" text="$2" output status
  set +e
  output="$(python3 -I "$check" "$repo" 2>&1)"
  status=$?
  set -e
  if [ "$status" -ne "$code" ] || [[ "$output" != *"$text"* ]]; then
    echo "::error::expected exit $code with '$text', got $status:"
    printf '%s\n' "$output"
    exit 1
  fi
}

count_text() {
  local expected="$1" text="$2" output actual
  output="$(python3 -I "$check" "$repo" 2>&1)"
  actual="$(printf '%s\n' "$output" | grep -F -c -- "$text" || true)"
  if [ "$actual" -ne "$expected" ]; then
    echo "::error::expected $expected lines containing '$text', got $actual:"
    printf '%s\n' "$output"
    exit 1
  fi
}

reset_case
rm -rf "$repo/locale/ru"
printf '[item-name]\nplate=Iron plate\n' > "$repo/locale/en/base.cfg"
expect 0 'locale: no locale/ru, skipped'

reset_case
pair $'[item-name]\nplate=Iron plate' $'[item-name]\nplate=Железная плита'
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[entity-name]\nforge=__1__' $'[entity-name]\nforge=Кузня'
expect 1 '__1__ is missing'

reset_case
pair $'[entity-name]\nforge=Forge' $'[entity-name]\nforge=__2__ Кузня'
expect 1 '__2__ is not in the English text'

reset_case
pair $'[item-name]\nday=__1__ __plural_for_parameter__1__{1=day|rest=days}__' $'[item-name]\nday=__1__ дн.'
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[item-description]\nforge=__CONTROL_STYLE_BEGIN__good__CONTROL_STYLE_END__' $'[item-description]\nforge=__CONTROL_STYLE_BEGIN__хорошо__CONTROL_STYLE_END__'
expect 0 '0 error(s)'

reset_case
pair $'[entity-description]\nforge=__CONTROL_LEFT_CLICK__ to flush __1__' $'[entity-description]\nforge=__CONTROL_LEFT_CLICK__ для слива __1__'
expect 0 '0 error(s)'
pair $'[entity-description]\nforge=__CONTROL_LEFT_CLICK__ to flush __1__' $'[entity-description]\nforge=для слива __1__'
expect 1 '__CONTROL_LEFT_CLICK__ is missing'

reset_case
pair $'[controls]\nopen=__ALT_CONTROL__1__open-factoriopedia__' $'[controls]\nopen=__ALT_CONTROL__1__open-map__'
expect 1 '__ALT_CONTROL__1__open-factoriopedia__ is missing'

reset_case
pair $'[entity-description]\nradar=__ENTITY__radar__' $'[entity-description]\nradar=Радар'
expect 1 '__ENTITY__radar__ is missing'

reset_case
pair $'[item-description]\nore=[item=iron-plate]' $'[item-description]\nore=Железная плита'
expect 1 '[item=iron-plate] is missing'
pair $'[item-description]\nore=Ore' $'[item-description]\nore=[item=iron-plate] Руда'
expect 0 '0 error(s)'

reset_case
pair $'[entity-description]\ntank=[color=red]Tank[/color]' $'[entity-description]\ntank=[color=красный]Танк'
expect 1 '[/color] is missing'

reset_case
pair $'[item-description]\nprovider=[tooltip=Provider chests,key]' $'[item-description]\nprovider=[tooltip=Сундуки снабжения,key]'
expect 0 '0 error(s)'
pair $'[item-description]\nprovider=[tooltip=Provider chests,key]' $'[item-description]\nprovider=[tooltip=Сундуки снабжения,other]'
expect 1 '[tooltip=key] is missing'
pair $'[item-description]\nprovider=[tooltip=Provider chests,key]' $'[item-description]\nprovider=Сундуки снабжения'
expect 1 '[tooltip=key] is missing'

reset_case
pair $'[item-description]\nore=[color=128, 206, 240]Ore[/color]' $'[item-description]\nore=Руда[/color]'
expect 1 '[color=128, 206, 240] is missing'

reset_case
pair $'[entity-description]\ntank=Emission: ' $'[entity-description]\ntank=Выброс:'
expect 1 'the space after the colon is missing'

reset_case
for i in $(seq 1 12); do printf '[item-name]\nen%d=English %d\n' "$i" "$i"; done > "$repo/locale/en/base.cfg"
: > "$repo/locale/ru/base.cfg"
expect 0 '12 warning(s)'
count_text 10 'has no Russian text'
expect 0 '... and 2 more keys without Russian text'

reset_case
: > "$repo/locale/en/base.cfg"
for i in $(seq 1 12); do printf '[item-name]\nru%d=Russian %d\n' "$i" "$i"; done > "$repo/locale/ru/base.cfg"
expect 0 '12 warning(s)'
count_text 10 'is not in locale/en'
expect 0 '... and 2 more keys not in locale/en'

reset_case
printf '[item-name]\nvalid=English __1__\n' > "$repo/locale/en/base.cfg"
printf '[item-name]\nvalid=Русский\n' > "$repo/locale/ru/base.cfg"
printf '\377\n' > "$repo/locale/ru/bad.cfg"
expect 1 'locale: 1 English keys, 1 Russian, 2 error(s), 0 warning(s)'
expect 1 'locale/ru/bad.cfg: error: not UTF-8'
expect 1 '__1__ is missing'

reset_case
pair $'[item-name]\nforge=__1__' $'[item-name]\nforge=без параметра\nforge=__1__ Кузня'
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[entity-description]\nitems=__ENTITY__radar____ITEM__plate__' $'[entity-description]\nitems=__ENTITY__radar__ и __ITEM__plate__'
expect 0 '0 error(s), 0 warning(s)'
pair $'[entity-description]\nforge=__CONTROL_STYLE_BEGIN____CONTROL__build____CONTROL_STYLE_END__' \
     $'[entity-description]\nforge=__CONTROL_STYLE_BEGIN____CONTROL__build__'
expect 1 '__CONTROL_STYLE_END__ is missing'

reset_case
pair $'[item-description]\nshift=[Shift = fast]' $'[item-description]\nshift=[Shift = быстро]'
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[item-description]\ntip=[tooltip=Foo, key]' $'[item-description]\ntip=[tooltip=Фу,key]'
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[item-name]\nplate=Iron plate' $'[item-name] \nplate=Железная плита'
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[item-name]\ntext=A B __1__' $'[item-name]\ntext=А Б'
expect 1 '__1__ is missing'
printf '[item-name]\nemission=Emission: \n' > "$repo/locale/en/base.cfg"
printf '[item-name]\r\nemission=Emission: \r\n' > "$repo/locale/ru/base.cfg"
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[item-name]\nday=__1__ __plural_for_parameter__2__{1=day|rest=days}__' $'[item-name]\nday=__1__ дн.'
expect 0 '0 error(s), 0 warning(s)'

reset_case
printf '\357\273\277[item-name]\nplate=Iron plate\n' > "$repo/locale/en/base.cfg"
printf '[item-name]\nplate=Железная плита\n' > "$repo/locale/ru/base.cfg"
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[item-name]\nplate=Iron plate\n;old=__1__\n#older=__1__' $'[item-name]\nplate=Железная плита'
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[item-description]\nbuild=__ALT_CONTROL__1__build____ITEM__plate__' \
     $'[item-description]\nbuild=__ALT_CONTROL__1__build__ и __ITEM__plate__'
expect 0 '0 error(s)'

echo 'locale self-test: ok'
