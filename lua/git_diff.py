"""The git diff of a mod against its base branch, shared by the checks that hold only new code to a rule.

The base is the override, else $FACTORIO_MOD_CHECK_BASE, else origin/$GITHUB_BASE_REF (the target of a pull request,
which action.yml fetches), else origin/dev, else origin/HEAD. The diff starts at the merge base with it, or at the
base itself when the history is too shallow for a merge base (the merge commit CI checks out). Committed, uncommitted
and untracked files count.
"""
import os
import re
import subprocess

HUNK = re.compile(r"^@@ -\d+(?:,\d+)? \+(?P<start>\d+)(?:,(?P<count>\d+))? @@")


def git(mod, *args):
    result = subprocess.run(["git", "-C", mod, *args], capture_output=True, text=True)
    return result.returncode, result.stdout


def base_ref(mod, override=None):
    candidates = []
    if override:
        candidates.append(override)
    if os.environ.get("FACTORIO_MOD_CHECK_BASE"):
        candidates.append(os.environ["FACTORIO_MOD_CHECK_BASE"])
    if os.environ.get("GITHUB_BASE_REF"):
        candidates.append("origin/" + os.environ["GITHUB_BASE_REF"])
    candidates += ["origin/dev", "origin/HEAD"]
    for ref in candidates:
        code, _ = git(mod, "rev-parse", "--verify", "--quiet", ref + "^{commit}")
        if code == 0:
            return ref
    return None


def added_lines(mod, base, checked):
    """{path relative to the mod: set of added line numbers, or None for a whole new file}, for paths checked() keeps."""
    code, merge_base = git(mod, "merge-base", base, "HEAD")
    start = merge_base.strip() if code == 0 else base
    code, diff = git(mod, "diff", "--relative", "--no-color", "--no-ext-diff", "--src-prefix=a/", "--dst-prefix=b/", "-U0", "--diff-filter=AM", start, "--", ".")
    if code != 0:
        return None
    result, path = {}, None
    for line in diff.splitlines():
        if line.startswith("+++ "):
            path = line[6:] if line.startswith("+++ b/") else None
            if path is not None and checked(path):
                result.setdefault(path, set())
            else:
                path = None
        elif path is not None:
            hunk = HUNK.match(line)
            if hunk:
                first = int(hunk.group("start"))
                count = int(hunk.group("count") or 1)
                result[path].update(range(first, first + count))
    _, untracked = git(mod, "ls-files", "--others", "--exclude-standard", "--", ".")
    for path in untracked.splitlines():
        if checked(path):
            result[path] = None
    return result
