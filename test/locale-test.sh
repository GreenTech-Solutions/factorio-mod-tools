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
expect 0 '0 error(s), 1 warning(s)'
expect 0 '__ENTITY__radar__ is written as plain text'

reset_case
for i in $(seq 1 12); do
  if [ "$i" -eq 1 ]; then printf '[entity-name]\n'; fi
  printf 'radar%d=__ENTITY__radar__\n' "$i"
done > "$repo/locale/en/base.cfg"
printf '[entity-name]\n' > "$repo/locale/ru/base.cfg"
for i in $(seq 1 12); do printf 'radar%d=Радар\n' "$i"; done >> "$repo/locale/ru/base.cfg"
expect 0 '12 warning(s)'
count_text 10 'is written as plain text'
expect 0 '... and 2 more names written as plain text'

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
printf '[item-name]\n' > "$repo/locale/en/base.cfg"
for i in $(seq 1 12); do printf 'en%d=English %d\n' "$i" "$i"; done >> "$repo/locale/en/base.cfg"
: > "$repo/locale/ru/base.cfg"
expect 0 '12 warning(s)'
count_text 10 'has no Russian text'
expect 0 '... and 2 more keys without Russian text'

reset_case
: > "$repo/locale/en/base.cfg"
printf '[item-name]\n' > "$repo/locale/ru/base.cfg"
for i in $(seq 1 12); do printf 'ru%d=Russian %d\n' "$i" "$i"; done >> "$repo/locale/ru/base.cfg"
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
expect 1 '[item-name] forge is repeated in the file'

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

reset_case
pair $'[item-name]\ncable=Copper cable from copper ore' $'[item-name]\ncable=__ITEM__copper-cable__'
expect 0 '0 error(s)'
reset_case
pair $'[entity-name]\nforge=Forge' $'[entity-name]\nforge=__CONTROL_LEFT_CLICK__ Кузня'
expect 0 '0 error(s)'
reset_case
pair $'[entity-name]\nforge=Forge' $'[entity-name]\nforge=__2__ Кузня'
expect 1 '__2__ is not in the English text'

reset_case
pair $'[item-name]\nplate=Iron plate' $'[item-name]\nplate='
expect 1 'the Russian text is empty'
pair $'[item-name]\nplate=__1__' $'[item-name]\nplate='
expect 1 '1 error(s), 0 warning(s)'
pair $'[item-name]\nplate=' $'[item-name]\nplate='
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[controls]\npress=Press __CONTROL__build__' $'[controls]\npress=Нажмите'
expect 1 '__CONTROL__build__ is missing'
pair $'[item-name]\nday=__plural_for_parameter__1__{1=One day|rest=Several days}__' $'[item-name]\nday=__1__ дн.'
expect 0 '0 error(s), 0 warning(s)'
pair $'[item-name]\nday=__plural_for_parameter__1__{1=One day|rest=Several days}__' $'[item-name]\nday=__2__ дн.'
expect 1 '__2__ is not in the English text'

reset_case
printf '\t[item-name]\n\tplate=__1__\n' > "$repo/locale/en/base.cfg"
printf '[item-name]\nplate=__1__\n' > "$repo/locale/ru/base.cfg"
expect 0 '0 error(s), 0 warning(s)'
printf '[item-name]\nplate=__1__\n' > "$repo/locale/en/base.cfg"
printf '[item-name]\nplate =__1__\n' > "$repo/locale/ru/base.cfg"
expect 0 '0 error(s), 2 warning(s)'
pair $'[item-name]\nplate=Iron plate' $'[item-name]\nplate=Железная плита'
printf '  ; old=__1__\n[item-name]\nplate=Iron plate\n' > "$repo/locale/en/base.cfg"
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[item-name]\nplate=Iron plate' $'[item-name]\nplate=Железная плита'
mkdir "$repo/locale/ru/dir.cfg"
expect 0 '0 error(s), 0 warning(s)'

reset_case
pair $'[item-name]\nplate=Iron plate\nnot-a-key' $'[item-name]\nplate=Железная плита\nnot-a-key'
expect 1 'locale/ru/base.cfg:3: error: no "=" in the line'

reset_case
pair $'[item-name]\nplate=Iron plate\n[item-name]\nother=Other' $'[item-name]\nplate=Железная плита'
expect 1 'section [item-name] is repeated in the file'
pair $'[item-name]\nplate=Iron plate' $'[item-name]\nplate=Железная плита\n[item-name]\nother=Other'
expect 1 'section [item-name] is repeated in the file'

reset_case
pair $'[item-name]\nplate=Iron plate\nplate=Other' $'[item-name]\nplate=Железная плита'
expect 1 '[item-name] plate is repeated in the file'

reset_case
printf '[item-name]\nplate=__1__\n' > "$repo/locale/en/a.cfg"
printf '[item-name]\nplate=Last\n' > "$repo/locale/en/b.cfg"
printf '[item-name]\nplate=Последняя\n' > "$repo/locale/ru/base.cfg"
expect 0 '0 error(s), 0 warning(s)'
printf '[item-name]\nplate=Last\n' > "$repo/locale/en/a.cfg"
printf '[item-name]\nplate=__1__\n' > "$repo/locale/en/b.cfg"
expect 1 '__1__ is missing'

reset_case
pair $'[item-description]\ntank=[font=default-bold]Tank[/font]' $'[item-description]\ntank=[font=default-bold]Танк'
expect 1 '[/font] is missing'
pair $'[item-description]\ntank=[color=red]Tank[.color]' $'[item-description]\ntank=[color=red]Танк'
expect 1 '[.color] is missing'
pair $'[item-name]\ntank=Tank ' $'[item-name]\ntank=Танк'
expect 0 '0 error(s), 0 warning(s)'
pair $'[item-name]\nforge=Forge' $'[item-name]\nforge=__10__ Кузня'
expect 1 '__10__ is not in the English text'

reset_case
printf '[item-name]\nfirst=__1__\nsecond=__1__\n' > "$repo/locale/en/base.cfg"
printf '[item-name]\nfirst=Первый\nsecond=Второй\n' > "$repo/locale/ru/base.cfg"
output="$(python3 -I "$check" "$repo" 2>&1 || true)"
first_line="$(printf '%s\n' "$output" | grep -n 'base.cfg:2:' | cut -d: -f1)"
second_line="$(printf '%s\n' "$output" | grep -n 'base.cfg:3:' | cut -d: -f1)"
if [ -z "$first_line" ] || [ -z "$second_line" ] || [ "$first_line" -ge "$second_line" ]; then
  echo "::error::locale errors are not sorted by source line"
  printf '%s\n' "$output"
  exit 1
fi

reset_case
rm -rf "$repo/locale/en"
printf '[item-name]\nplate=Plate\n' > "$repo/locale/ru/base.cfg"
expect 0 'locale: no locale/en, skipped'

reset_case
pair $'[item-description]\nrequire=Requires [space-age]' $'[item-description]\nrequire=Требуется дополнение'
expect 1 '[space-age] is missing'
pair $'[item-description]\nmode=Mode [off]' $'[item-description]\nmode=Режим [выкл]'
expect 0 '0 error(s)'

echo 'locale self-test: ok'
