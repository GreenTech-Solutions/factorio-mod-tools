#!/usr/bin/env python3
"""Read and publish the Factorio mod portal page details."""

import argparse
import http.client
import json
import os
import sys
import time
import urllib.error
import urllib.request
import uuid


PORTAL = "https://mods.factorio.com"
EDIT_URL = PORTAL + "/api/v2/mods/edit_details"
PAGE_URL = PORTAL + "/api/mods/{}/full"
TIMEOUT = 30
RETRY_DELAYS = (5, 15)
DETAIL_KEYS = {"category", "tags", "license", "source_url"}
COMPARE_FIELDS = ("title", "summary", "description", "category", "homepage", "source_url")


class InputError(Exception):
    pass


def read_json(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise InputError(f"{path}: {exc}") from exc


def read_text(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read()
    except (OSError, UnicodeError) as exc:
        raise InputError(f"{path}: {exc}") from exc


def required_string(obj, key, path):
    value = obj.get(key)
    if not isinstance(value, str) or not value.strip():
        raise InputError(f"{path}: required field '{key}' must be a non-empty string")
    return value


def load_details(mod_dir):
    info_path = os.path.join(mod_dir, "info.json")
    description_path = os.path.join(mod_dir, "tools", "portal", "description.md")
    details_path = os.path.join(mod_dir, "tools", "portal", "details.json")
    info = read_json(info_path)
    detail = read_json(details_path)
    if not isinstance(info, dict):
        raise InputError(f"{info_path}: expected a JSON object")
    if not isinstance(detail, dict):
        raise InputError(f"{details_path}: expected a JSON object")
    name = required_string(info, "name", info_path)
    title = required_string(info, "title", info_path)
    summary = required_string(info, "description", info_path)
    homepage = info.get("homepage", "")
    if homepage is None:
        homepage = ""
    if not isinstance(homepage, str):
        raise InputError(f"{info_path}: field 'homepage' must be a string")
    if set(detail) != DETAIL_KEYS:
        missing = sorted(DETAIL_KEYS - set(detail))
        extra = sorted(set(detail) - DETAIL_KEYS)
        problems = []
        if missing:
            problems.append("missing " + ", ".join(missing))
        if extra:
            problems.append("unexpected " + ", ".join(extra))
        raise InputError(f"{details_path}: " + "; ".join(problems))
    for key in ("category", "license", "source_url"):
        required_string(detail, key, details_path)
    tags = detail["tags"]
    if not isinstance(tags, list) or any(not isinstance(tag, str) or not tag for tag in tags):
        raise InputError(f"{details_path}: field 'tags' must be a list of non-empty strings")
    description = read_text(description_path)
    return {
        "mod": name,
        "title": title,
        "summary": summary,
        "description": description,
        "category": detail["category"],
        "tags": tags,
        "license": detail["license"],
        "homepage": homepage,
        "source_url": detail["source_url"],
    }


def normalized(value):
    return (value or "").replace("\r\n", "\n").strip() if isinstance(value, str) or value is None else value


def differences(details, page):
    if not isinstance(page, dict):
        raise ValueError("portal page must be a JSON object")
    changed = [key for key in COMPARE_FIELDS if normalized(page.get(key)) != normalized(details[key])]
    page_tags = page.get("tags") or []
    if not isinstance(page_tags, list) or any(not isinstance(tag, str) for tag in page_tags):
        raise ValueError("portal page field 'tags' must be a list of strings or null")
    if set(page_tags) != set(details["tags"]):
        changed.append("tags")
    return changed


def read_page(url):
    request = urllib.request.Request(url, headers={"Accept": "application/json"})
    with urllib.request.urlopen(request, timeout=TIMEOUT) as response:
        return json.loads(response.read().decode("utf-8"))


def encode_multipart(details):
    boundary = "----factorio-portal-" + uuid.uuid4().hex
    chunks = []
    for key in ("mod", "title", "summary", "description", "category", "license", "homepage", "source_url"):
        chunks.extend([
            f"--{boundary}\r\n".encode(),
            f'Content-Disposition: form-data; name="{key}"\r\n\r\n'.encode(),
            details[key].encode("utf-8"),
            b"\r\n",
        ])
    for tag in details["tags"]:
        chunks.extend([
            f"--{boundary}\r\n".encode(),
            b'Content-Disposition: form-data; name="tags"\r\n\r\n',
            tag.encode("utf-8"),
            b"\r\n",
        ])
    chunks.append(f"--{boundary}--\r\n".encode())
    return b"".join(chunks), f"multipart/form-data; boundary={boundary}"


def send_request(url, body, content_type, token):
    request = urllib.request.Request(
        url,
        data=body,
        headers={"Content-Type": content_type, "Authorization": f"Bearer {token}"},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=TIMEOUT) as response:
        return response.status, json.loads(response.read().decode("utf-8"))


def dump_request(details, path):
    body, content_type = encode_multipart(details)
    try:
        with open(path, "wb") as handle:
            handle.write(body)
    except OSError as exc:
        raise InputError(f"{path}: {exc}") from exc
    print(f"Content-Type: {content_type}")


def publish(details):
    token = os.environ.get("FACTORIO_TOKEN")
    if not token:
        print("error: FACTORIO_TOKEN is not set")
        return 1
    body, content_type = encode_multipart(details)
    last_reason = "request failed"
    for attempt in range(3):
        try:
            status, response = send_request(EDIT_URL, body, content_type, token)
            if status >= 500:
                last_reason = f"HTTP {status}"
            elif not isinstance(response, dict):
                print("error: portal response must be a JSON object")
                return 1
            elif response.get("success"):
                print(f"updated {PORTAL}/mod/{details['mod']}")
                return 0
            else:
                error = response.get("error", "error")
                message = response.get("message", "request was rejected")
                print(f"error: {error}: {message}")
                return 1
        except urllib.error.HTTPError as exc:
            last_reason = f"HTTP {exc.code}"
            if exc.code < 500:
                try:
                    payload = json.loads(exc.read().decode("utf-8"))
                except (ValueError, UnicodeError):
                    print(f"error: HTTP {exc.code}: {exc.reason}")
                    return 1
                if not isinstance(payload, dict):
                    print(f"error: HTTP {exc.code}: {exc.reason}")
                    return 1
                print(f"error: {payload.get('error', 'error')}: {payload.get('message', str(exc))}")
                return 1
        except (urllib.error.URLError, TimeoutError, OSError, http.client.HTTPException) as exc:
            last_reason = str(getattr(exc, "reason", exc))
        except (ValueError, UnicodeError) as exc:
            print(f"error: invalid portal response: {exc}")
            return 1
        if attempt == 2:
            break
        try:
            page = read_page(PAGE_URL.format(details["mod"]))
            if not differences(details, page):
                print("the portal page is up to date")
                return 0
        except (urllib.error.URLError, TimeoutError, OSError, http.client.HTTPException,
                ValueError, json.JSONDecodeError):
            pass
        time.sleep(RETRY_DELAYS[attempt])
    print(f"::warning::portal page of {details['mod']} not updated: {last_reason}")
    return 1


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("mod_dir")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--dry-run", action="store_true")
    modes.add_argument("--if-changed", action="store_true")
    modes.add_argument("--dump-request", metavar="FILE")
    parser.add_argument("--page", metavar="FILE")
    args = parser.parse_args(argv)
    if args.page and not args.if_changed:
        parser.error("--page requires --if-changed")
    if args.if_changed and args.dump_request:
        parser.error("--if-changed cannot be combined with --dump-request")
    try:
        details = load_details(args.mod_dir)
        if args.dry_run:
            for key in ("mod", "title", "summary", "category", "tags", "license", "homepage", "source_url"):
                print(f"{key}={details[key]}")
            description = details["description"]
            print(f"description={len(description)} chars: {description[:80].replace(chr(10), ' ')}")
            return 0
        if args.dump_request:
            dump_request(details, args.dump_request)
            return 0
        if args.if_changed:
            try:
                page = read_json(args.page) if args.page else read_page(PAGE_URL.format(details["mod"]))
                changed = differences(details, page)
            except (InputError, urllib.error.URLError, TimeoutError, OSError, http.client.HTTPException,
                    ValueError, json.JSONDecodeError) as exc:
                print(f"error: portal page: {exc}")
                return 2
            if not changed:
                print("the portal page is up to date")
                return 0
            print("differs: " + ", ".join(changed))
            if args.page:
                return 1
        return publish(details)
    except InputError as exc:
        print(f"error: {exc}")
        return 2


if __name__ == "__main__":
    sys.exit(main())
