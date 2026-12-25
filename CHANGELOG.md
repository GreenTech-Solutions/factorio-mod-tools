# Changelog

## [1.16.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.15.0...v1.16.0) (2026-12-25)


### Features

* **lua:** compare the Russian locale with the English one ([6538fb6](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/6538fb6a6ae64236012c0742470b247cccbd9490))
* **lua:** compare the Russian locale with the English one ([3b1110c](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/3b1110c8a325117b92899967c2f490ce25cc7b4d))
* **lua:** report Russian locale files the game cannot load and empty texts ([b7a26ed](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/b7a26ed3a42c1f63a86d5858247c7ade3e088db9))

## [1.15.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.14.0...v1.15.0) (2026-12-22)


### Features

* **lua:** report prototype fields removed in Factorio 2.1 and likely misspellings ([85fb961](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/85fb961f444a58703c49308471fee817f0536c6d))
* **lua:** report prototype fields removed in Factorio 2.1 and likely misspellings ([9205074](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/9205074fe24db4d6f629fcfd0a418cd925a83a45))

## [1.14.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.13.0...v1.14.0) (2026-12-22)


### Features

* **load:** try the mod without the quality mod ([897e75f](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/897e75ff58ba67b0b439f679c43f6f17a97153bf))
* **lua:** warn about storage and settings.global outside events ([ce47e04](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/ce47e0483a494f9ad61a5538915ccd8e96edcfff))
* warn about control-stage storage mistakes and try the mod without quality ([35118bf](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/35118bf3982443de20d655c4268a68c9f135469d))

## [1.13.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.12.1...v1.13.0) (2026-12-22)


### Features

* **check:** the portal text and in-game description have no semicolons, English dashes or version numbers ([3aa3f41](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/3aa3f41dc1d3dc5ace3fa2514555adbb634a78d9))
* **portal:** set the mod portal page from the repository and check its text ([aba777d](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/aba777d9b594158a0089db9b5b7bdc6b9cf95152))
* **portal:** shared script and action set the mod portal page from info.json and tools/portal ([8b8be4c](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/8b8be4c856a8f5dcaf053fe6a7b84d9544e78144))

## [1.12.1](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.12.0...v1.12.1) (2026-12-22)


### Bug Fixes

* **notes:** recognize every Markdown form of a save-changes heading ([8650a6b](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/8650a6b5362581b576465436ef2f53ba9e28cdf0))
* **notes:** recognize every Markdown form of a save-changes heading and fail digest.py on wrong arguments ([303fa4e](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/303fa4eba2f399078440d2cb38ee081359b658cd))

## [1.12.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.11.3...v1.12.0) (2026-12-18)


### Features

* checks for a release candidate ([93d64e5](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/93d64e53803b837d0c44282400b77d29db2e2231))
* **load:** icon sizes are checked against the PNG files they name, so an icon_size that would stop a game with graphics fails the load ([e3debe8](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/e3debe825807b8b8c944b374c6aa3009eb9e7524))
* **notes:** the release preview lists what a running save notices — dependencies, startup settings, migrations, event handlers — and warns about storage changed without a migration ([83dd2a5](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/83dd2a5e5ea9243e72172a0d7ea5ccb9f1929f98))
* **release:** a release writes the section of its version into docs/save-changes.md from the changes/*.info fragments ([e43a4b8](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/e43a4b8da5413d6d6edac5536b385b4ecbfb148c))

## [1.11.3](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.11.2...v1.11.3) (2026-12-18)


### Bug Fixes

* **load:** files_check review fixes, notes runs the action of its own commit ([52ef270](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/52ef2708b6c9184832340c7542fcd64b9f60701f))
* **load:** files_check skips unread paths on a version mismatch, honours disabled built-in mods, ignores JSON keys and picks the newest mod version, and notes runs the action of its own commit ([6324f38](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/6324f38ea6e493e0145e9aec6dca79894e889983))

## [1.11.2](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.11.1...v1.11.2) (2026-12-17)


### Bug Fixes

* **load:** list the menu simulation saves of the built-in mods ([36de46b](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/36de46bbee4fb6808b91d75a81b10a42f7809f37))
* **load:** the game file list has the menu simulation saves of the built-in mods, which a headless game lacks ([34c074f](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/34c074faff7b89d71fb5c529933654e4cd035749))

## [1.11.1](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.11.0...v1.11.1) (2026-12-17)


### Bug Fixes

* **load:** read the game file list on a headless game ([c3af719](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/c3af719b26ec5d32f3e8f985acd28bd137737de1))
* **load:** the game file list is read whenever it is given, so a headless game with an almost empty data/base/graphics is checked against it ([89cd652](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/89cd6525733350605511aa733ae89288ad9ca0bb))

## [1.11.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.10.0...v1.11.0) (2026-12-17)


### Features

* **check:** mutants try up to three changes per line and drop logical operands, fallbacks, call lines and not ([a298368](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/a298368b4955153b9de42564ecb2b4a0476625e6))
* **check:** mutants try up to three changes per line and drop logical operands, fallbacks, call lines and not ([3034e4e](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/3034e4e471ac24bb6142a36c378cd9591b442c9f))
* **check:** the files of the release zip, with no scripts the mod portal refuses, are checked on every pull request and before a release ([d35b623](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/d35b623cb6b5b34e1a6e546fc8eb5299010bc43d))
* **load:** fail when a prototype names a file that does not exist ([22d91a1](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/22d91a17f2f82f874d1ccd53bdd1c4d03578ca75))
* **load:** game file list from Factorio 2.1.25, a missing built-in file of another game version is a warning ([2112f83](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/2112f83b1e44947acab0be3b3b5de13d133c038a))
* missing files, release zip members and changelog checks ([27c0425](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/27c04252d5acbf91e470d1f610aae25e74767593))
* **release:** a changes/ fragment that names a version of the mod fails, and the release checks the changelog.txt it wrote before the tag ([69c242f](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/69c242fc1083d192f88515dc3a471bb4c22b5a7d))


### Bug Fixes

* **check:** luacheck gets the file list instead of walking symlinks ([2f04ce6](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/2f04ce6e792ef5dd2576a858b087f8d6acc3b191))
* **check:** luacheck gets the file list instead of walking symlinks ([a640e9e](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/a640e9ef128304546289c520bec92da6088b9e81))

## [1.10.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.9.0...v1.10.0) (2026-12-12)


### Features

* **check:** check-mutants.py --python mutates the changed lines of Python tools and runs their test_*.py ([7ccbcd1](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/7ccbcd15d0fad687d31065f2b632070223f64605))
* **check:** check-mutants.py --python mutates the changed lines of Python tools and runs their test_*.py ([28a7c12](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/28a7c1299df4d52f0073c059dec4c6d63b61690a))

## [1.9.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.8.0...v1.9.0) (2026-12-12)


### Features

* **check:** --mutants mutates the changed lines and reports a mutant the tests do not catch ([7455b17](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/7455b17da0892ef6a199f6320bcb33e68c9a1987))
* **check:** --mutants reports a mutant of the changed lines that the tests do not catch ([06515f5](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/06515f5946af3a5d675de6da797c7e8dea03f90b))

## [1.8.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.7.1...v1.8.0) (2026-12-12)


### Features

* **check:** new runtime functions type their parameters ([b3c7f84](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/b3c7f849422a4cb38d59ecab5ed395301dccd2ae))
* **check:** new runtime functions type their parameters, so emmylua_check sees the fields they use ([144483e](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/144483e86b7b9e4c0992cbc9a833cbc0495bc8ab))
* **notes:** fragment entries fail with a trailing period or a semicolon ([bd2992d](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/bd2992d7249b532ea78d1d43c71d551420eafeb7))
* **notes:** fragment entries fail with a trailing period or a semicolon ([3e66b36](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/3e66b36ebcd4f364ee2df87bec67f688b9a54f42))

## [1.7.1](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.7.0...v1.7.1) (2026-12-08)


### Bug Fixes

* **release:** retry the mod portal upload after a network error ([11aac29](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/11aac2919c4005a16fe6ba03a9a9c37a723b2bd7))
* **release:** the upload to the mod portal is retried after a network error, as the tag is already pushed by then ([fa2fef4](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/fa2fef4aabff4e6e1f6db8415827acaa8197a63b))

## [1.7.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.6.0...v1.7.0) (2026-12-08)


### Features

* **notes:** a reusable notes workflow, so a mod keeps only its triggers, and the notes errors link to the fragment rules ([0e5a3a2](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/0e5a3a2984b165a6de72532b2cc663f5fcf656f0))
* **notes:** reusable notes workflow, GitHub release keeps the fragment notes ([c1d753c](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/c1d753cab51a4afe8196b6cbd414da02a85326a2))
* **release:** changes/ and release-notes.txt stay out of the zip without a line in the mod's .gitattributes ([a8e5e44](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/a8e5e4443dca12f2f82299c7f778d152b58ee2f3))


### Bug Fixes

* **release:** the GitHub release keeps the notes of changelog.txt, and every release lists the changes of its mod list ([a2b40dc](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/a2b40dc95124752e3a3b3fc49cfb2354b14ed87b))

## [1.6.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.5.0...v1.6.0) (2026-12-04)


### Features

* changelog fragments, their check and the notes action ([4396c9d](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/4396c9dde0b4e4440248e9f7f70e36276f7c3bbf))

## [1.5.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.4.0...v1.5.0) (2026-12-03)


### Features

* **check:** release-notes.txt, if a mod keeps one, has the changelog format of a release body ([18f652a](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/18f652afd22a64c58d022939be64bc88678e019f))
* **release:** a mod with release-notes.txt releases its hand-written notes and the changes of its mod list under portal titles ([834b833](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/834b833cb7fec8363545d6b2e238607f255a72ba))
* **release:** hand-written release notes and the mod list changes ([ea8f8aa](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/ea8f8aaab583a8bf0c75634457f166604fa615de))

## [1.4.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.3.0...v1.4.0) (2026-11-23)


### Features

* **load:** log-required and log-forbidden inputs check the Factorio log of every run ([e9ddfa2](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/e9ddfa281fb24a68ea9329670527f7e6b25542b0))
* **load:** log-required and log-forbidden inputs check the Factorio log of every run ([491da18](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/491da183fc991824ccd2347745165cc99645b0f8))

## [1.3.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.2.0...v1.3.0) (2026-11-19)


### Features

* **check:** sound and image paths in the Lua must exist in the mod or the game ([908ab26](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/908ab26b44bbe2ed13f34535d2ae5ac02c922218))
* **check:** sound and image paths in the Lua must exist in the mod or the game ([#10](https://github.com/GreenTech-Solutions/factorio-mod-tools/issues/10)) ([5193f30](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/5193f30d4aaeaa256795942d720de858c69523e0))

## [1.2.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.1.0...v1.2.0) (2026-11-13)


### Features

* load action that runs a mod in headless Factorio ([#6](https://github.com/GreenTech-Solutions/factorio-mod-tools/issues/6)) ([e474fcd](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/e474fcdd11b75b9569b9f9ffac690bddc2901ed3))

## [1.1.0](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.0.2...v1.1.0) (2026-11-13)


### Features

* forks take over the saves of the mod they replace ([#7](https://github.com/GreenTech-Solutions/factorio-mod-tools/issues/7)) ([9f3fdd4](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/9f3fdd4e94b4c0fc65d58212a121bf87c3245212))

## [1.0.2](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.0.1...v1.0.2) (2026-11-12)


### Bug Fixes

* a merge commit with a BREAKING CHANGE footer no longer writes a category without a name to changelog.txt ([5c6518a](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/5c6518a402b8ca402fff9c23af514c210ca8e34f))
* no category without a name in changelog.txt from a merge commit with BREAKING CHANGE ([cf5b72a](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/cf5b72a28612d4d97b760f746601b403802b59de))

## [1.0.1](https://github.com/GreenTech-Solutions/factorio-mod-tools/compare/v1.0.0...v1.0.1) (2026-11-10)


### Bug Fixes

* **lua:** fetch Lua from mirrors with a sha256 check when lua.org times out ([0111ec0](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/0111ec0ade0e303274bc7352f345f3f3d1f6ae90))
* **lua:** fetch Lua from mirrors with a sha256 check when lua.org times out ([4a96c85](https://github.com/GreenTech-Solutions/factorio-mod-tools/commit/4a96c85af5a9e101342419e7e37d6c07e066b93c))
