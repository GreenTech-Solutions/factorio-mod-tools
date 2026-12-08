#!/usr/bin/env python3
"""Check that every new runtime function gives each of its parameters a type.

emmylua_check reports a field the game does not have (section.slots_count on a LuaLogisticSection) only when it knows
the type of the value. A parameter without ---@param is `any`, and any field on it passes. Typing the whole of an old
mod at once is a large change, so this check holds only new code to it.

  lua/check-param-types.py [mod directory]    default: the current directory

New code is what the mod's git repository has on top of the base: committed, uncommitted and untracked files. The
base is $FACTORIO_MOD_CHECK_BASE, else origin/$GITHUB_BASE_REF (the target of a pull request, which action.yml
fetches), else origin/dev, else origin/HEAD. The diff starts at the merge base with it, or at the base itself when
the history is too shallow for a merge base (the merge commit CI checks out). No git repository or no base: the
check is skipped with a note.

A function is new when its `function name(…)` or `name = function(…)` line is added. Each parameter of it, except
`self`, `...` and names that start with `_`, needs a `---@param <name> <type>` line in the comment block right above
it. Anonymous functions (event handlers, callbacks) are not checked: their types come from the call they are passed
to. Data stage and test code is not checked either: the top-level data*.lua and settings*.lua, prototypes/, and the
top-level tests/, test/ and spec/ folders.

Prints file:line: error: message and exits 1 on any parameter without a type.
"""
import os
import re
import subprocess
import sys

SKIP_DIRS = ("tests", "test", "spec", "prototypes", "node_modules", ".git")
DATA_FILE = re.compile(r"^(data|settings)(-updates|-final-fixes)?\.lua$")
FUNCTION = re.compile(
    r"^\s*(?:local\s+)?(?:function\s+(?P<name>[\w.:]+)\s*\((?P<params>[^)]*)\)"
    r"|(?P<name2>[\w.\[\]\"']+)\s*=\s*function\s*\((?P<params2>[^)]*)\))"
)
PARAM_DOC = re.compile(r"^\s*---\s*@param\s+(?P<name>[\w.]+)\??\s+\S")
HUNK = re.compile(r"^@@ -\d+(?:,\d+)? \+(?P<start>\d+)(?:,(?P<count>\d+))? @@")


def git(mod, *args):
    result = subprocess.run(["git", "-C", mod, *args], capture_output=True, text=True)
    return result.returncode, result.stdout


def base_ref(mod):
    candidates = []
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


def checked(path):
    parts = path.split("/")
    if parts[0] in SKIP_DIRS or not path.endswith(".lua"):
        return False
    return not (len(parts) == 1 and DATA_FILE.match(parts[0]))


def added_lines(mod, base):
    """{path relative to the mod: set of added line numbers, or None for a whole new file}."""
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


def documented(lines, index):
    names, i = set(), index - 1
    while i >= 0 and lines[i].lstrip().startswith("---"):
        doc = PARAM_DOC.match(lines[i])
        if doc:
            names.add(doc.group("name"))
        i -= 1
    return names


def check_file(mod, path, added):
    with open(os.path.join(mod, path), encoding="utf-8", errors="replace") as handle:
        lines = handle.read().split("\n")
    errors = []
    for index, line in enumerate(lines):
        if added is not None and index + 1 not in added:
            continue
        match = FUNCTION.match(line)
        if not match:
            continue
        name = match.group("name") or match.group("name2")
        params = match.group("params") if match.group("name") else match.group("params2")
        doc = documented(lines, index)
        for param in (value.strip() for value in params.split(",")):
            if not param or param in ("self", "...") or param.startswith("_") or param in doc:
                continue
            errors.append(f"{path}:{index + 1}: error: parameter '{param}' of new function {name} has no ---@param type")
    return errors


def main():
    mod = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
    code, _ = git(mod, "rev-parse", "--is-inside-work-tree")
    if code != 0:
        print("param types: not a git repository, skipped")
        return 0
    base = base_ref(mod)
    if base is None:
        print("param types: no base branch (FACTORIO_MOD_CHECK_BASE, origin/$GITHUB_BASE_REF, origin/dev, origin/HEAD), skipped")
        return 0
    changes = added_lines(mod, base)
    if changes is None:
        print(f"param types: git diff against {base} failed, skipped")
        return 0
    errors = []
    for path in sorted(changes):
        errors += check_file(mod, path, changes[path])
    for error in errors:
        print(error)
    print(f"param types: new functions against {base}, {len(changes)} files, {len(errors)} untyped parameters")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
