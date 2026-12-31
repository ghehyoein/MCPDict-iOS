#!/usr/bin/env python3
"""Refresh the bundled Android README and classification guide before a release; --check never writes."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import quote
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
HTML = ROOT / "App/AndroidAbout.html"
DIVISION = ROOT / "App/AndroidDivision.html"
DIVISION_PATH = "app/src/main/assets/help/division.htm"
SOURCE = ROOT / "App/AndroidAboutSource.json"
REPOSITORY = "osfans/MCPDict"


def api(path, *, rendered=False):
    command = ["gh", "api", f"repos/{REPOSITORY}/{path}".rstrip("/")]
    if rendered:
        command += ["-H", "Accept: application/vnd.github.html+json"]
    result = subprocess.run(command, capture_output=True)
    if result.returncode:
        # Do not print authentication configuration or response bodies.
        status = re.search(rb"HTTP (\d{3})", result.stderr)
        if status and status[1] == b"401":
            # An inherited CLI token may expire while the managed proxy's
            # identity remains valid. Retry this public README endpoint without
            # the stale header, preserving the environment's proxy and CA trust.
            request = Request("https://api.github.com/" + command[2], headers={
                "Accept": "application/vnd.github.html+json" if rendered else "application/vnd.github+json",
                "User-Agent": "MCPDict-iOS-about-sync",
            })
            try:
                with urlopen(request, timeout=30) as response:
                    body = response.read()
                return body if rendered else json.loads(body)
            except HTTPError as error:
                raise RuntimeError(f"Cannot check Android README: HTTP {error.code}") from None
            except URLError:
                raise RuntimeError("Cannot check Android README: network connection failed") from None
        detail = f"HTTP {status[1].decode()}" if status else "network or GitHub authentication error"
        raise RuntimeError(f"Cannot check Android README: {detail}")
    return result.stdout if rendered else json.loads(result.stdout)


def division_fragment(document):
    # Keep the original body and anchors without importing Android-specific CSS.
    match = re.search(r'<body\s+id="top"\s*>(.*?)</body>', document.decode("utf-8"), re.I | re.S)
    if not match:
        raise RuntimeError("Missing Android classification guide body")
    body = match[1].strip()
    if ("<h1>" not in body or "<table>" not in body or 'id="references"' not in body
            or re.search(r"<(?:script|iframe|object|embed|style|link|base|form|meta)\b|\son\w+\s*=|javascript:", body, re.I)):
        raise RuntimeError("Unexpected Android classification guide content")
    return (body.replace('id="', 'id="division-').replace('href="#', 'href="#division-') + "\n").encode()


def sync(*, check=False):
    branch = api("")["default_branch"]
    commit = api("commits/" + quote(branch, safe=""))["sha"]
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise RuntimeError("Invalid upstream commit identifier")
    readme = api("readme?ref=" + commit)
    source = json.loads(SOURCE.read_text()) if SOURCE.exists() else {}
    current = HTML.read_bytes() if HTML.exists() else b""
    same_content = source.get("readme_blob_sha") == readme["sha"]
    intact = source.get("rendered_sha256") == hashlib.sha256(current).hexdigest()
    guide = api(f"contents/{DIVISION_PATH}?ref={commit}")
    cached = DIVISION.read_bytes() if DIVISION.exists() else b""
    guide_current = (source.get("division_blob_sha") == guide["sha"]
                     and source.get("division_sha256") == hashlib.sha256(cached).hexdigest())
    if same_content and intact and guide_current:
        print("Android README and classification guide are current.")
        return False
    if check:
        raise RuntimeError("Android About needs syncing. Run python3 tools/sync_android_about.py, commit the update, and validate that commit before publishing.")
    if not guide_current:
        fragment = division_fragment(base64.b64decode(guide["content"]))
        source.update(division_blob_sha=guide["sha"], division_sha256=hashlib.sha256(fragment).hexdigest(),
                      division_url=f"https://github.com/{REPOSITORY}/blob/{commit}/{DIVISION_PATH}")
    if not (same_content and intact):
        rendered = api("readme?ref=" + commit, rendered=True)
        if b'<article' not in rendered or b'<script' in rendered.lower() or b'<iframe' in rendered.lower():
            raise RuntimeError("Unexpected upstream README rendering; existing description retained")
        source.update(repository=REPOSITORY, source_commit=commit, readme_blob_sha=readme["sha"],
                      source_url=f"https://github.com/{REPOSITORY}/blob/{commit}/{quote(readme['path'])}",
                      rendered_sha256=hashlib.sha256(rendered).hexdigest())
        HTML.write_bytes(rendered)
    if not guide_current:
        DIVISION.write_bytes(fragment)
    SOURCE.write_text(json.dumps(source, ensure_ascii=False, indent=2) + "\n")
    print(f"Updated bundled Android About content from {commit[:7]}.")
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    try:
        sync(check=args.check)
    except (RuntimeError, OSError, ValueError, KeyError) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
