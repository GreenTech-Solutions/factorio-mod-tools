# factorio-mod-tools

Check and release tooling shared by the GreenTech-Solutions Factorio mods, so each mod keeps only its own settings. A new mod starts with [Check](#check), then adds the [Release](#release) job next to it.

| What | Where |
| --- | --- |
| Check: Lua 5.2 syntax, luacheck, `emmylua_check` against the Factorio API, `changelog.txt` format, `info.json`, sound and image paths, typed parameters of new functions, portal text, the Russian locale against the English one, release archive contents, on request mutants of the changed lines | `action.yml`, `lua/` |
| Load a mod and its portal dependencies in headless Factorio | `load/action.yml`, `load/` |
| Set a mod portal page from `info.json` and `tools/portal/` | `portal/action.yml`, `portal/details.py` |
| Release: semantic-release with semantic-release-factorio (version, `changelog.txt`, `info.json`, mod portal upload, GitHub release) | `release/action.yml`, `release/config.cjs` |
| The same check locally | `bin/factorio-mod-check` |

## Check

```yaml
# .github/workflows/check.yml
on:
  push:
    branches: [main]
  pull_request:
permissions:
  contents: read
jobs:
  check:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      - uses: GreenTech-Solutions/factorio-mod-tools@v1
        # with:
        #   path: my-mod    # when the mod is not at the repository root
```

What it runs, in order; every step runs, and the job fails if any of them fails:

1. `luac -p` of Lua 5.2 on every `.lua`: catches 5.3+ syntax (`//`, `&`, `|`, `~`, `<<`, `>>`) that the game rejects.
2. luacheck with [`lua/luacheckrc.lua`](lua/luacheckrc.lua). The mod's own `.luacheckrc` runs right after it, in the
   same environment, so it adds to the base tables:

   ```lua
   read_globals[#read_globals + 1] = "PlanetsLib"
   globals[#globals + 1] = "sounds"
   ignore[#ignore + 1] = "542"
   files["weather/paracelsin.lua"] = { ignore = { "211" } }
   ```

3. `emmylua_check --warnings-as-errors` with [`lua/emmyrc.json`](lua/emmyrc.json) merged with the mod's `.emmyrc.json`
   (objects merge, lists add up), against the EmmyLua library of the Factorio API version in
   [`lua/versions.sh`](lua/versions.sh). Catches fields and functions the game does not have.
4. [`lua/check-changelog.py`](lua/check-changelog.py): `changelog.txt` in the format the game parses. A changelog it
   cannot parse is dropped without a word in the log, and the in-game Changelog button stays grey.
5. [`lua/check-info.py`](lua/check-info.py): a fork takes over the saves of the mod it replaces. A mod named
   `<original>-updated` (also `-Updated`, `-fork`, `-legacy`) lists `<original>` in `migrates_from` and declares
   `! <original>`; a mod with `migrates_from` and a `control.lua` takes `storage._migrated`; a copy of
   `migrated_storage.lua` is the same as [`lua/migrated_storage.lua`](lua/migrated_storage.lua).
6. [`lua/check-assets.py`](lua/check-assets.py): every string literal `"__<mod>__/<path>.ogg"` (also `.wav`, `.png`,
   `.jpg`) in the Lua names a file that exists. A headless game never loads sounds and images, so a wrong path passes
   every other check and every headless test, and a game with graphics refuses to start with the mod.
   `__<this mod>__/…` (the `name` in `info.json`) is looked up in the mod folder; `__base__`, `__core__`,
   `__space-age__`, `__quality__`, `__elevated-rails__` and `__recycler__` in the game files; paths into other mods are
   skipped with a note. Case counts, as on Linux. Comments, the top-level `tests/`, `test/` and `spec/` folders (unit
   tests with made-up paths), paths put together with `..` and `string.format` templates are not checked. The game
   files are `$FACTORIO_DATA`, else a game installed in the usual Steam or `/Applications` place, else
   [`lua/game-assets.txt.gz`](lua/game-assets.txt.gz), the list of these images, sounds and menu simulation saves of
   the built-in mods in the version on its first line; CI uses
   the list, since [wube/factorio-data](https://github.com/wube/factorio-data) has no graphics or sounds. Rebuild it
   from a game with graphics after an update that moves files: `lua/check-assets.py --write-game-list [data folder]`.
7. [`lua/check-param-types.py`](lua/check-param-types.py): every new runtime function gives each parameter a
   `---@param <name> <type>`. emmylua_check reports a field the game does not have only when it knows the type: on an
   untyped parameter `section.slots_count` passes, on `---@param section LuaLogisticSection` it fails. Old code is not
   held to it. New means the function's definition line is added on top of the base: `$FACTORIO_MOD_CHECK_BASE`, else
   the branch a pull request goes into (the action fetches it), else `origin/dev`, else `origin/HEAD`; committed,
   uncommitted and untracked files count. `self`, `...`, names that start with `_` and anonymous functions (event
   handlers, callbacks) are not checked, nor data stage and test code: the top-level `data*.lua` and `settings*.lua`,
   `prototypes/`, `tests/`, `test/` and `spec/`. Without git or a base the check is skipped with a note; a push run
   (no pull request) has no base after a shallow checkout.
8. [`lua/check-prototype-fields.py`](lua/check-prototype-fields.py): checks fields in top-level prototype tables with
   `type` and `name` against the Factorio 2.1 API. Removed or moved fields fail the check, and likely misspellings
   produce a warning. It skips products with `amount`, `amount_min` or `amount_max`, hidden folders, `node_modules/`
   and top-level `tests/`, `test/`, `spec/`, `tools/` and `examples/`. Nested tables, tables without `name` and fields
   assigned through a variable are not checked. Mods whose `info.json` declares a Factorio version other than 2.1
   are skipped.
9. [`lua/check-control-state.py`](lua/check-control-state.py): warns about `storage` and `settings.global` at file
   top level and writes to `storage` in inline `on_load` handlers. It reads the Lua 5.2 `luac -l` listing, so local
   variables with those names do not count. It skips hidden folders and `migrations/`, `tests/`, `test/`, `spec/`,
   `tools/`, `examples/`, `node_modules/` and `.git/`. Named `on_load` handlers, handlers with `function` on the next
   line, writes from nested functions or through values obtained by iterating storage (for example, `for _, v in
   pairs(storage.items) do v.x = 1 end`), `table.insert(storage.x, ...)` and conditional event registrations still need
   review. Warnings do not fail the check.
10. [`lua/check-portal-text.py`](lua/check-portal-text.py): when `tools/portal/details.json` exists, checks
   `tools/portal/description.md` and `info.json.description` for semicolons, English em dashes and version numbers.
   Markdown code and link destinations are ignored, while image captions are checked as text. In the portal description,
   versions are allowed in a `## Coming from …` section.
11. [`lua/check-locale.py`](lua/check-locale.py): checks the Russian locale against the English one. Lost parameters,
   control substitutions and tags, extra `__N__` parameters, empty texts, a lost space after a trailing colon and files
   the game cannot load are errors. Names written as plain text instead of `__ENTITY__name__` are warnings, and so are
   missing and extra keys because a mod may translate texts from other mods.
12. [`lua/check-archive.py`](lua/check-archive.py): checks the files `git archive` puts in the release zip, excluding
   `changes/` and `release-notes.txt` as the release action does. It fails on `.py`, `.sh`, `.exe`, `.bat` and `.ps1`
   files, which the mod portal refuses, or when `info.json` is missing from the archive root.

### Mutants: tests that pass broken code

`factorio-mod-check --mutants` (the action: `mutants: warn`) adds [`lua/check-mutants.py`](lua/check-mutants.py). A
test that stays green when the code it covers is broken checks less than it seems to: it compares tables by reference,
takes the value the code sets as the value it started with, or checks a count with `>= 1`. The check makes up to three
changes to each changed line of a Lua module and runs the `tests/lua/test_*.lua` that load the module, directly or
through other modules of the mod. A mutant they all pass is reported:

```text
prototypes/balance/planet-muluna/space_telescope_cost.lua:25: warning: mutant survived: delete "telescope.unit.time = 60" (tests: tests/lua/test_muluna_space_telescope_cost.lua)
mutants: against origin/dev, 9 mutants, 8 killed, 1 survived, 0 invalid, 0 not checked, 0 modules without tests
```

- Changed lines are the added lines on top of the same base as the parameter type check, outside `tests/`, `test/`
  and `spec/`. `--base REF` of the script overrides it.
- Up to three mutants per line, in order: delete a one-line assignment, swap `==` and `~=`, turn `<` into `<=`
  (and `<=` into `<`, the same for `>`), swap `and` and `or`, drop either operand in an unambiguous top-level chain
  of `and` or `or`, add 1 to the first number, swap `true` and `false`, delete a line that is only a function or
  method call (`delete call "…"`), and drop unary `not` (`drop not`). Operand drops preserve either side
  (`drop "and b"`, `drop "a and"`); nested
  logical expressions, mixed `and`/`or` precedence, and comma-separated expressions are skipped when an operand
  boundary is unclear. Comments and strings do not supply operators. Lines that call `log`, `error`, `assert` or
  `print` are left alone. A mutant that does not compile is counted as invalid.
- At most 100 mutants by default and 300 seconds per run (`--max-mutants`, `--max-seconds` of the script), 60 seconds
  per test run. The rest is reported as not checked. A test that fails without mutants is left out with a warning. A
  changed module that no test loads is named on a line of its own.
- The mutants run in a copy of the mod in a temporary folder, and the mod never changes. The interpreter is `$LUA`, else
  Lua 5.2 of the toolchain. The tests run from the root of the copy with the environment of the call, so set what
  the mod's own test runner sets (`LUA_INIT` and the like) on the step. A value that starts with `../` or `@../` is
  made absolute against the mod folder.
- A survivor is a warning and leaves the exit code alone. `--mutants=strict` (the action: `mutants: strict`) makes
  it an error.

`lua/check-mutants.py --python [--base REF] [folder]` applies the same list, up to three mutants per changed line of a
`.py` file (a deleted assignment or call becomes `pass`, `!=` stands for `~=`, and `True` and `False` swap). They run
against the `test_*.py` of the same project that name the module, directly or through a `helpers.py`. Each test runs
as `python3 -m unittest discover` for that one file. It is not part of `factorio-mod-check`: a repository calls the
script itself.

```yaml
      - name: Check the mod
        uses: GreenTech-Solutions/factorio-mod-tools@v1
        with:
          mutants: warn
        env:
          LUA_INIT: "@tests/lua/bootstrap.lua"
```

The toolchain (Lua 5.2, luacheck, emmylua_check, the API library) is cached by the hash of `lua/versions.sh`.

## Forks: taking over the original's saves

Since Factorio 2.1.18 `"migrates_from": ["<original>"]` in `info.json` makes the game hand a fork the state of the mod
it replaces when a save that had the original is loaded with the fork: GUI elements, render objects and script
inventories go to the fork, and the original's `storage` goes to `storage._migrated["<original>"]`, where it stays until
the fork takes it. Copy [`lua/migrated_storage.lua`](lua/migrated_storage.lua) next to `control.lua` and take it first
in `on_init` and in `on_configuration_changed`:

```lua
local migrated_storage = require("migrated_storage")

local function take_original()
  local old = migrated_storage.take({"original-mod"})
  if old then
    migrated_storage.adopt(old) -- or drop it, when it points to things the original took with it
  end
end
```

Whether to adopt is the fork's call: state that refers to the original's own prototypes, surfaces or planets is gone
with the original and is rebuilt instead. A mod without `control.lua` only needs the field.

## Load

[`load/action.yml`](load/action.yml) resolves the required dependencies of a mod from the portal, downloads them with a
Factorio player token, then loads the mod in a headless Linux x64 Factorio build. Optional dependencies are left out;
`extra-mods` can name additional portal mods to load. The action creates a new map and runs the requested number of
ticks, then loads each `.zip` save in the optional `saves` directory and runs the same number of ticks. Mod archives
are cached by their resolved versions. If `factorio-token` is empty, the action emits a notice and skips the load.

After the new map runs, the action dumps the prototypes (`--dump-data`) and [`load/files_check.py`](load/files_check.py)
looks up every file they name (`"__<mod>__/<path>.png"`, `.ogg` and the like) in the loaded mods, ZIPs included.
Headless Factorio loads no images or sounds, so a wrong path passes the load and a game with graphics refuses to start.
Unlike the asset check of `factorio-mod-check`, this sees paths put together in Lua and paths into other mods. Paths
into `__base__`, `__core__`, `__space-age__` and the other built-in mods are looked up using
[`lua/game-assets.txt.gz`](lua/game-assets.txt.gz), which lists their images, sounds and menu simulation saves and
supplements files found on disk. This also checks headless
builds whose `data/base/graphics` directory exists but is almost empty. Each missing file is printed with the prototypes
and fields that name it (`logistic-container/x robot_door.animation.layers[2].filename`)
and fails the job. Paths the game never reads are skipped: `icon` beside `icons`, `filename` beside `stripes` or
`layers`, `filenames` past the frames the sprite needs. A missing file only in `vehicle_impact_sound` or in a field the
prototype does not have (by `prototype-api.json` of the game version) is a warning: the game starts without it. The
built-in file list is from the Factorio version in its header; when it differs from the game version, missing files in
built-in mods are warnings.

[`load/icons_check.py`](load/icons_check.py) checks the `icon_size` of top-level icon fields and icon layers against
the PNG dimensions named by the prototype dump. A size larger than either PNG dimension fails the load; a wider PNG is
allowed for mipmaps. The built-in PNG index is [`lua/game-png-sizes.txt.gz`](lua/game-png-sizes.txt.gz), generated
alongside the built-in file list by `lua/check-assets.py --write-game-list`.

```yaml
# .github/workflows/load.yml
on:
  pull_request:
  push:
    branches: [main]
permissions:
  contents: read
jobs:
  load:
    runs-on: ubuntu-latest
    timeout-minutes: 90
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      - uses: GreenTech-Solutions/factorio-mod-tools/load@v1
        with:
          path: .
          factorio-username: ${{ vars.FACTORIO_USERNAME }}
          factorio-token: ${{ secrets.FACTORIO_PLAYER_TOKEN }}
          game-version: stable
          ticks: 600
          # saves: tests/saves
          # extra-mods: |
          #   some-portal-mod
          #   another-portal-mod
          # settings: '{"my-mod-startup-setting": true}'
          # without-quality: warn
          # log-required: |
          #   my-mod: (\d+) of \1 changes applied
          # log-forbidden: |
          #   my-mod: .*left as it is
```

`log-required` and `log-forbidden` accept Python regular expressions, one per line. Every required expression must
match a line in the log, and no forbidden expression may match. The action checks the log after each successful run:
new-map creation, new-map ticks, and each save.

Set the repository or organization variable `FACTORIO_USERNAME` to the account name that owns the player token, and the
`FACTORIO_PLAYER_TOKEN` secret to that player's token (not the portal API key used to publish releases). A fork pull
request without secrets is skipped with a notice. `settings` is a JSON object from startup-setting names to boolean,
number or string values; it may also wrap those entries in a `startup` object.

`without-quality` accepts `warn` (the default), `error` or `off`. On Factorio 2.1 and newer, the action runs one last
headless load with the built-in `quality` mod disabled, after the regular new-map and save runs and their file checks.
Factorio 2.0 requires `quality` for `space-age`, so that version is skipped. This catches forks whose required
dependencies assume that Space Age's recommended `quality` mod is enabled. A mod that requires `quality` is reported
as skipped, and the game is not started for that check. A failed load warns and keeps the job green with `warn` and
fails the job with `error`. `off` skips this additional load.

## Release

```yaml
# .github/workflows/release.yml, next to the check job above
  release:
    needs: check
    if: github.event_name == 'push' && github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    permissions:
      contents: write
      issues: write
      pull-requests: write
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          fetch-depth: 0
      - uses: GreenTech-Solutions/factorio-mod-tools/release@v1
        with:
          github-token: ${{ secrets.GITHUB_TOKEN }}
          factorio-token: ${{ secrets.FACTORIO_TOKEN }}
```

The mod needs no `package.json` or `.releaserc`: the action installs semantic-release from this repository and runs it
with `--extends release/config.cjs`. It releases from `main` or `master`, whichever exists. Commit types and the
`changelog.txt` sections they go to are in [`release/config.cjs`](release/config.cjs): `feat` is a minor release,
`fix`, `balance`, `compat`, `locale` and the rest are patches, and a breaking change is a major one. The text of a
`BREAKING CHANGE:` footer goes to Major Features; a commit without a type (a merge commit) gets no line. `FACTORIO_TOKEN` is
a mod portal API key with the upload permission.

The tag goes to GitHub before the zip goes to the mod portal, so a rerun cannot repeat a failed upload.
[`release/factorio.cjs`](release/factorio.cjs) therefore wraps semantic-release-factorio: after a network error or a
5xx answer of the portal it uploads again after 15, 30, 60 and 120 s. Before each try it asks the portal whether the
version already arrived. Errors of the API itself, such as a bad token, fail at once.

Before `semantic-release` starts, [`release/action.yml`](release/action.yml) checks the release archive's contents.
This catches scripts the mod portal would reject after the tag has already been pushed.

If a mod has `docs/save-changes.md`, each release adds a `## <version>` section from `changes/*.info` before the older
sections and includes the updated file in the release commit. The file must not have an `## Unreleased` section.

### Hand-written notes and the mod list

The notes of a release come from [`release/notes.cjs`](release/notes.cjs):

- a `release-notes.txt` next to `changelog.txt` replaces the fragments and the commit subjects with its categories and
  entries. An empty file, or one of only `#` comment lines, falls back to them, so a release never goes out without notes.
- categories for the mod list follow in every release: every dependency of `info.json` whose kind changed since the last
  release, one mod a line under its mod portal title, under `Mods required`, `Mods recommended`, `Mods optional`,
  `Mods incompatible` or `Mods removed`, with `(new)` or `(was optional)` and so on. A hidden optional dependency
  `(?)` counts as not listed.

The release commit empties the file back to its comment lines. The file holds what `changelog.txt` holds under a
`Version:` line, and the check tests its format too:

```text
# Notes of the next release; lines that start with # are comments.
  Features:
    - Startup setting Route length: space routes are 75% as long on Easy.
  Bugfixes:
    - Optical fibre can be crafted by hand again.
```

`node release/notes.cjs mods <old info.json> <new info.json>` prints the mod list categories between two versions.

### Changelog fragments

Put one file per release note in `changes/`, named `changes/<name>.<type>`. Use a lowercase name made of letters,
digits and hyphens. Each non-empty line is one entry; leave off the `-` prefix, which the release adds, and do not end an
entry with a period or include a semicolon. `README.md` in the directory is for instructions and is not treated as a
fragment.

| Type | Changelog category |
| --- | --- |
| `info` | `Info` |
| `major` | `Major Features` |
| `feature` | `Features` |
| `balance` | `Balancing` |
| `bugfix` | `Bugfixes` |
| `locale` | `Locale` |

Do not name the mod's own version in a fragment: `3.7.0` is rejected for a mod whose `info.json` version is `3.7.1`,
as are `version 3.7` and `v3.7`. Bare numbers such as `3.5` and versions of Factorio or other mods are allowed.

The release uses the first non-empty source: `release-notes.txt`, then the combined fragments, then commit subjects.
Keep `release-notes.txt` empty or comment-only in regular pull requests. The release commit removes fragment files from
`changes/` and empties `release-notes.txt` back to its comments. A `changes/README.md`, if the mod keeps one, stays. The
GitHub release gets the same notes as `changelog.txt`. The release keeps `changes/` and `release-notes.txt` out of the
zip. After `semantic-release-factorio` prepares the release, the generated `changelog.txt` is checked with
[`lua/check-changelog.py`](lua/check-changelog.py) before the release commit and tag are made.

Call the reusable `notes` workflow in pull requests. It runs two jobs: `check` validates the fragment format and requires
a fragment for a release commit. Label the pull request `no-notes` when a fragment does not apply. `preview` posts or
updates a comment for a pull request into the default branch with the notes for the checked SHA and the runs of
`load-workflow` for it. The comment is informational and does not block the pull request or the release. The mod keeps
only the triggers, the permissions and the concurrency group:

```yaml
# .github/workflows/notes.yml
name: Release notes
on:
  pull_request:
    types: [opened, synchronize, reopened, labeled, unlabeled, ready_for_review]
permissions:
  contents: read
  pull-requests: write # preview posts a pull request comment
  actions: read # preview reads the runs of load-workflow
concurrency:
  group: notes-${{ github.ref }}
  cancel-in-progress: true
jobs:
  notes:
    uses: GreenTech-Solutions/factorio-mod-tools/.github/workflows/notes.yml@v1
    with:
      load-workflow: release.yml # the workflow that loads the mod, load.yml by default
```

The checks show up as `notes / check` and `notes / preview`. `skip-label` changes the label, `no-notes` by default.
Preview comments are skipped for pull requests from forks. A mod with its own jobs can call the `notes` composite action
(`GreenTech-Solutions/factorio-mod-tools/notes@v1`, `mode: check` or `mode: preview` with `github-token` and
`load-workflow`) after a checkout with `fetch-depth: 0`, as the reusable workflow does.
The reusable workflow checks out the tools repository at the same commit as `notes.yml` and runs `notes` from that
checkout. A caller's `@v1` pin therefore fixes both the workflow and the action code.

Preview comments also include an informational digest of changed dependencies, startup settings, migrations, event
handlers and removed Lua files. It warns when storage changes have no migration or `on_configuration_changed` handler.

## Portal page

The portal page uses `info.json` for `title`, `description` (the portal summary) and `homepage`. Add
`tools/portal/description.md` for the page description and `tools/portal/details.json` for the remaining fields:

```json
{
  "category": "content",
  "tags": ["fluids", "manufacturing", "planets"],
  "license": "default_gnugplv3",
  "source_url": "https://github.com/GreenTech-Solutions/example-mod"
}
```

Check the fields without sending a request, then compare with the live page:

```bash
env -u FACTORIO_TOKEN python3 -I portal/details.py . --dry-run
env -u FACTORIO_TOKEN python3 -I portal/details.py . --if-changed
```

Use the composite action on pushes that change the page inputs and after a release:

```yaml
# .github/workflows/portal.yml
name: Portal details
on:
  push:
    branches: [main]
    paths: ['info.json', 'tools/portal/**']
  workflow_dispatch:
    inputs:
      force:
        description: Send the details even when the portal page already matches
        type: boolean
        default: false
permissions:
  contents: read
jobs:
  portal:
    runs-on: ubuntu-latest
    concurrency:
      group: portal
      cancel-in-progress: false
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      - uses: GreenTech-Solutions/factorio-mod-tools/portal@v1
        with:
          mode: ${{ inputs.force && 'force' || 'if-changed' }}
          factorio-token: ${{ secrets.FACTORIO_TOKEN }}
```

In the `release` job, after the release action, update the page only when the release created a tag on `HEAD`:

```yaml
      - name: Find the release tag
        id: tag
        continue-on-error: true
        run: |
          git fetch --tags
          echo "tag=$(git tag --points-at HEAD --list 'v*' | head -n 1)" >> "$GITHUB_OUTPUT"
      - name: Update the portal page after a release
        if: steps.tag.outputs.tag != ''
        continue-on-error: true
        uses: GreenTech-Solutions/factorio-mod-tools/portal@v1
        with:
          factorio-token: ${{ secrets.FACTORIO_TOKEN }}
```

## Locally

```bash
git clone https://github.com/GreenTech-Solutions/factorio-mod-tools.git
ln -s "$PWD/factorio-mod-tools/bin/factorio-mod-check" ~/.local/bin/
factorio-mod-check --setup     # once, and after a bump in lua/versions.sh; needs python3, curl, a C compiler, Node.js 22.7+
factorio-mod-check             # in a mod's directory, or: factorio-mod-check path/to/mod
```

The toolchain goes to `~/.local/share/factorio-lua` (`FACTORIO_LUA_HOME` to change it); `emmylua_check` is pinned for
Linux x64 and macOS arm64.

## Versions

Mods use the `v1` tag, which moves to the latest `v1.x.y`. A change that can make a passing mod fail (a stricter check,
a new API version) goes into a new minor version with a line in the release notes; a change of the inputs or of what the
mod has to provide gets `v2`. `.github/workflows/self-test.yml` runs the check on `test/good-mod` (must pass) and
`test/bad-mod` (must fail), checks that the asset check alone catches the wrong sound path in `test/bad-mod`, runs
`test/portal-test.sh` and `test/files-check-test.sh` (the missing-files check on the fixtures in `test/files-check`),
and loads the release config with all its plugins.

Releases are made by release-please (`.github/workflows/release.yml`): a push to `master` with a `feat`, `fix`, `perf`,
`refactor` or `revert` commit opens a release PR (`!` makes a new major). Merging it tags `vX.Y.Z`, and the workflow moves
`v1` and `v1.Y` onto it; these two tags get no GitHub Release. Tags are not set by hand. A push that changes the tooling
(`action.yml`, `.github/workflows/notes.yml`, `lua/`, `load/`, `notes/`, `portal/`, `release/`, `bin/`, `package.json`) without a releasable commit fails. With a `PAT_TOKEN`
secret the release PR runs the self-test; with the default token it does not.
