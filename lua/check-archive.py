#!/usr/bin/env python3
"""Check the files that a mod release archive would contain.

  lua/check-archive.py [mod directory]    default: the current directory

Uses `git archive --worktree-attributes` on HEAD, the same source used by the release action. Files excluded by the
release action (`changes/` and `release-notes.txt`) are ignored. The mod portal refuses archives containing scripts.

Prints one error per refused file, or one success line, and exits non-zero if the archive is not publishable.
"""
import io
import os
import subprocess
import sys
import tarfile
from pathlib import Path

SCRIPT_EXTENSIONS = {".py", ".sh", ".exe", ".bat", ".ps1"}


def run_git(args: list[str]) -> subprocess.CompletedProcess:
    return subprocess.run(args, capture_output=True, check=False)


def excluded_from_release(path: str) -> bool:
    return path == "release-notes.txt" or path == "changes" or path.startswith("changes/")


def check(mod: Path) -> int:
    try:
        result = run_git(["git", "-C", str(mod), "rev-parse", "--show-toplevel"])
    except OSError as error:
        print(f"error: could not run git: {error}")
        return 1

    if result.returncode != 0:
        print("archive: not a git repository, skipped")
        return 0

    repo = Path(os.fsdecode(result.stdout).strip()).resolve()
    try:
        relative = mod.relative_to(repo)
    except ValueError:
        print(f"error: {mod} is outside the git repository at {repo}")
        return 1

    tree = "HEAD" if relative == Path(".") else f"HEAD:{relative.as_posix()}"
    try:
        result = run_git(["git", "-C", str(repo), "archive", "--format=tar", "--worktree-attributes", tree])
    except OSError as error:
        print(f"error: could not create release archive: {error}")
        return 1
    if result.returncode != 0:
        message = os.fsdecode(result.stderr).strip()
        print(f"error: could not create release archive{': ' + message if message else ''}")
        return 1

    try:
        with tarfile.open(fileobj=io.BytesIO(result.stdout), mode="r:") as archive:
            members = [member for member in archive.getmembers() if not excluded_from_release(member.name)]
    except (tarfile.TarError, OSError) as error:
        print(f"error: could not read release archive: {error}")
        return 1

    files = [member for member in members if member.isfile()]
    problems = []
    for member in members:
        if member.isdir():
            continue
        if Path(member.name).suffix.lower() in SCRIPT_EXTENSIONS:
            problems.append(
                f"error: {member.name} would go into the release zip and the mod portal refuses scripts; "
                "add it to .gitattributes with export-ignore"
            )
    if not any(member.name == "info.json" and member.isfile() for member in members):
        problems.append("error: info.json is missing from the root of the release archive")

    if problems:
        print("\n".join(problems))
        return 1

    print(f"archive: {len(files)} files, no scripts")
    return 0


def main() -> int:
    if len(sys.argv) > 2:
        print("usage: lua/check-archive.py [mod directory]", file=sys.stderr)
        return 2
    mod = Path(sys.argv[1] if len(sys.argv) == 2 else ".").resolve()
    return check(mod)


if __name__ == "__main__":
    sys.exit(main())
