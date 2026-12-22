#!/usr/bin/env bash
# Self-test of portal details publishing and player-facing text validation. No portal request is sent.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
details="$root/portal/details.py"
text_check="$root/lua/check-portal-text.py"
fixture="$root/test/portal"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

expect() {
  local wanted="$1" contains="$2" output status
  shift 2
  set +e
  output="$(env -u FACTORIO_TOKEN "$@" 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne "$wanted" ]] || [[ "$output" != *"$contains"* ]]; then
    echo "::error::expected exit $wanted with '$contains', got $status:"
    printf '%s\n' "$output"
    exit 1
  fi
  printf '%s\n' "$output"
}

output="$(expect 0 'title=Portal Fixture' python3 -I "$details" "$fixture/good" --dry-run)"
[[ "$output" == *'summary=A fixture summary for portal tests.'* ]]
[[ "$output" == *'category=content'* ]]

expect 0 'the portal page is up to date' python3 -I "$details" "$fixture/good" --if-changed --page "$fixture/page-same.json"
expect 1 'differs: summary' python3 -I "$details" "$fixture/good" --if-changed --page "$fixture/page-differs.json"

env -u FACTORIO_TOKEN python3 -I "$details" "$fixture/good" --dump-request "$tmp/request.body" > "$tmp/request.header"
python3 -I - "$tmp/request.body" "$tmp/request.header" <<'PY'
from email import policy
from email.parser import BytesParser
import sys

body_path, header_path = sys.argv[1:]
header = open(header_path, "rb").read().strip()
body = open(body_path, "rb").read()
message = BytesParser(policy=policy.default).parsebytes(header + b"\r\nMIME-Version: 1.0\r\n\r\n" + body)
assert message.is_multipart(), message.get_content_type()
fields = {}
for part in message.iter_parts():
    name = part.get_param("name", header="content-disposition")
    fields.setdefault(name, []).append(part.get_payload(decode=True).decode())
for name in ("mod", "title", "summary", "description", "category", "license", "homepage", "source_url"):
    assert len(fields.get(name, [])) == 1, (name, fields)
assert fields["mod"] == ["portal-fixture"]
assert fields["category"] == ["content"]
assert fields["tags"] == ["fluids", "manufacturing"]
print("multipart request: ok")
PY

mkdir -p "$tmp/no-details/tools/portal"
printf '{"name":"fixture","title":"Fixture","description":"clean"}\n' > "$tmp/no-details/info.json"
printf 'This; must be skipped.\n' > "$tmp/no-details/tools/portal/description.md"
expect 0 'portal text: no tools/portal/details.json, skipped' python3 -I "$text_check" "$tmp/no-details"
expect 2 'details.json' python3 -I "$details" "$tmp/no-details" --dry-run

mkdir -p "$tmp/no-details/tools/portal"
cp -R "$fixture/good/." "$tmp/no-details/"
python3 -I - "$tmp/no-details/tools/portal/details.json" "$tmp/no-details/page.json" "$fixture/page-same.json" <<'PY'
import json
import sys

details_path, page_path, source_page = sys.argv[1:]
data = json.load(open(details_path))
data["tags"] = []
json.dump(data, open(details_path, "w"))
page = json.load(open(source_page))
page["tags"] = None
json.dump(page, open(page_path, "w"))
PY
expect 0 'tags=[]' python3 -I "$details" "$tmp/no-details" --dry-run
expect 0 'the portal page is up to date' python3 -I "$details" "$tmp/no-details" --if-changed --page "$tmp/no-details/page.json"

expect 0 '' python3 -I "$text_check" "$fixture/good"
set +e
bad_output="$(env -u FACTORIO_TOKEN python3 -I "$text_check" "$fixture/bad-text" 2>&1)"
bad_status=$?
set -e
if [[ "$bad_status" -ne 1 ]] || [[ "$(grep -c 'error:' <<< "$bad_output")" -ne 3 ]]; then
  echo "::error::bad-text should have exactly three findings, got exit $bad_status:"
  printf '%s\n' "$bad_output"
  exit 1
fi
printf '%s\n' "$bad_output"

set +e
image_output="$(env -u FACTORIO_TOKEN python3 -I "$text_check" "$fixture/image-links" 2>&1)"
image_status=$?
set -e
if [[ "$image_status" -ne 1 ]] || [[ "$(grep -c 'error:' <<< "$image_output")" -ne 2 ]] \
  || [[ "$image_output" != *'description.md:1: error: version number'* ]] \
  || [[ "$image_output" != *'description.md:2: error: semicolon'* ]]; then
  echo "::error::image URL contents should be ignored and captions checked:"
  printf '%s\n' "$image_output"
  exit 1
fi
printf '%s\n' "$image_output"

mkdir -p "$tmp/info-text"
cp -R "$fixture/good/." "$tmp/info-text/"
python3 -I - "$tmp/info-text/info.json" <<'PY'
import json
import sys

path = sys.argv[1]
info = json.load(open(path))
info["description"] = "Code `1.2.3; —` is ignored. Outside; version 4.5.6."
json.dump(info, open(path, "w"), indent=2)
PY
set +e
info_output="$(env -u FACTORIO_TOKEN python3 -I "$text_check" "$tmp/info-text" 2>&1)"
info_status=$?
set -e
if [[ "$info_status" -ne 1 ]] || [[ "$(grep -c 'error:' <<< "$info_output")" -ne 2 ]] \
  || [[ "$info_output" != *'info.json:'*'error: semicolon'* ]] \
  || [[ "$info_output" != *'info.json:'*'error: version number'* ]]; then
  echo "::error::in-game description must check text outside inline code:"
  printf '%s\n' "$info_output"
  exit 1
fi
printf '%s\n' "$info_output"

env -u FACTORIO_TOKEN python3 -I - "$details" "$fixture/good" <<'PY'
import contextlib
import importlib.util
import http.client
import io
import os
import sys
import urllib.error

sys.dont_write_bytecode = True
script, mod_dir = sys.argv[1:]
spec = importlib.util.spec_from_file_location("portal_details_test", script)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
details = module.load_details(mod_dir)
os.environ["FACTORIO_TOKEN"] = "test-only-token"
delays = []
module.time.sleep = delays.append

# A 503 and then a timeout are retried. Each retry reads the page and reaches the next POST.
responses = iter([
    urllib.error.HTTPError("local", 503, "temporary", {}, io.BytesIO(b"")),
    TimeoutError("local timeout"),
    (200, {"success": True}),
])
sent = []
pages = []
def send(*args):
    sent.append(args)
    result = next(responses)
    if isinstance(result, BaseException):
        raise result
    return result
module.send_request = send
module.read_page = lambda _url: pages.append(True) or {"summary": "still stale"}
captured = io.StringIO()
with contextlib.redirect_stdout(captured):
    assert module.publish(details) == 0
assert len(sent) == 3, len(sent)
assert len(pages) == 2, len(pages)
assert delays == [5, 15], delays
assert "updated https://mods.factorio.com/mod/portal-fixture" in captured.getvalue()

# An interrupted response retries just like a socket failure.
sent.clear()
pages.clear()
delays.clear()
responses = iter([http.client.IncompleteRead(b"partial"), (200, {"success": True})])
module.send_request = send
module.read_page = lambda _url: pages.append(True) or {"summary": "still stale"}
with contextlib.redirect_stdout(io.StringIO()):
    assert module.publish(details) == 0
assert len(sent) == 2 and len(pages) == 1 and delays == [5], (len(sent), len(pages), delays)

# A malformed 4xx JSON object is reported without a traceback.
sent.clear()
module.send_request = lambda *args: (_ for _ in ()).throw(
    urllib.error.HTTPError("local", 400, "Bad Request", {}, io.BytesIO(b"[1]")))
captured = io.StringIO()
with contextlib.redirect_stdout(captured):
    assert module.publish(details) == 1
assert "error: HTTP 400: Bad Request" in captured.getvalue()

# An interrupted page read in --if-changed exits 2 without attempting a POST.
module.read_page = lambda _url: (_ for _ in ()).throw(http.client.IncompleteRead(b"partial"))
module.send_request = lambda *args: (_ for _ in ()).throw(AssertionError("must not post"))
captured = io.StringIO()
with contextlib.redirect_stdout(captured):
    assert module.main([mod_dir, "--if-changed"]) == 2
assert "error: portal page:" in captured.getvalue()

# If the first failed POST actually reached the portal, the reread avoids another POST.
sent.clear()
pages.clear()
delays.clear()
module.send_request = lambda *args: sent.append(args) or (_ for _ in ()).throw(TimeoutError("local timeout"))
module.read_page = lambda _url: pages.append(True) or {
    "title": details["title"], "summary": details["summary"], "description": details["description"],
    "category": details["category"], "homepage": details["homepage"], "source_url": details["source_url"],
    "tags": details["tags"],
}
with contextlib.redirect_stdout(io.StringIO()):
    assert module.publish(details) == 0
assert len(sent) == 1 and len(pages) == 1 and not delays
print("portal retry cases: ok (mocked requests, no delays)")
PY

mkdir -p "$tmp/bare-links/tools/portal"
cp "$fixture/good/info.json" "$tmp/bare-links/info.json"
cp "$fixture/good/tools/portal/details.json" "$tmp/bare-links/tools/portal/details.json"
cat > "$tmp/bare-links/tools/portal/description.md" <<'TEXT'
Bare https://example.com/mod/1.2.3/a;b here
Auto <https://example.com/1.2.3>
[ref]: https://example.com/1.2.3
Space&nbsp;entity
TEXT
expect 0 '' python3 -I "$text_check" "$tmp/bare-links"
printf 'See https://example.com; then\n' >> "$tmp/bare-links/tools/portal/description.md"
set +e
bare_output="$(env -u FACTORIO_TOKEN python3 -I "$text_check" "$tmp/bare-links" 2>&1)"
bare_status=$?
set -e
if [[ "$bare_status" -ne 1 ]] || [[ "$(grep -c 'error:' <<< "$bare_output")" -ne 1 ]] \
  || [[ "$bare_output" != *'description.md:5: error: semicolon'* ]]; then
  echo "::error::bare links and entities should be ignored except trailing URL punctuation:"
  printf '%s\n' "$bare_output"
  exit 1
fi
printf '%s\n' "$bare_output"

echo 'portal self-test: ok'
