# Installing, updating and removing Konbu

Most people install the signed and notarized release and finish setup in one command:

```sh
brew install --cask tacogips/tap/konbu && konbu setup
```

To update or remove it later:

```sh
brew upgrade --cask konbu
brew uninstall --cask konbu
```

The cask puts `Konbu.app` into `~/Library/Input Methods` and links `konbu` into Homebrew's `bin` directory. `konbu setup` resolves the symlink to the real `Konbu.app` bundle, warns if LaunchServices resolves `dev.tacogips.inputmethod.konbu` to another copy, checks that the installed `Konbu.app` is running and starts it with `open` when it is not (naming the macOS first-start dialog *"Konbu is an app downloaded from the internet"*, which can appear hidden behind other windows — never remove the quarantine attribute), registers the bundle with macOS (`--register`), requests enabling **Konbu romaji** and **Konbu kana** via `TISEnableInputSource` without disabling or selecting any input source, downloads the chosen language model (`genmai-90M` by default) in the foreground, and instructs you to add (or remove with `−` and add again with `+` if missing from the menu after a reinstall) Konbu in **System Settings → Keyboard → Text Input → Input Sources** (opening the Keyboard settings pane when run from a terminal, because `TISEnableInputSource` returning `0` does not guarantee that macOS updates `com.apple.inputsources` or the input menu). Pass `--romaji` or `--kana` to target only one input source, or `--no-model` to skip the model download; `konbu setup` is safe to repeat and reports what was already done. If macOS refuses to start, register, list, or enable the source, `konbu setup` prints the manual steps and exits with status `1`.

The same setup can be done in the settings window, on its **セットアップ** page. Run `konbu settings`; this works before Konbu is in the input menu. The page shows whether Konbu is running, the state of **Konbu romaji** and **Konbu kana** as macOS reports it, and whether the chosen model is installed. It shows a button (**起動**, **追加**, **ダウンロード**) only where something is left to do, and nothing starts until you press one. `konbu settings` opens this page if something is missing and the **設定** page otherwise; `konbu settings --setup` always starts on it. If the window is already open, it comes to the front and stays on its current page. macOS can report an input source as enabled although the input menu lacks it: **システム設定を開く** and the steps beside it are for that case.

If you set up Konbu manually (or after a reinstall), run `open "$HOME/Library/Input Methods/Konbu.app"` first (answering the macOS *"downloaded from the internet"* dialog if it appears, checking behind other windows), then add Konbu in **System Settings → Keyboard → Text Input → Input Sources → Edit… → + → Japanese**. If Konbu is already listed there after a reinstall but missing from the input menu, remove it with `−` and add it again with `+`. Any application that was already open during a reinstallation (for example, a terminal) must be restarted if typing or conversion does not work in it.

If you skip `konbu setup` and add Konbu manually in System Settings, Konbu still fetches the chosen model once in the background starting at the first real use (`activateServer:`) unless `model` is `"none"`, `auto_download_model` is `false`, the model was deleted in Settings, the network is expensive/constrained (`NWPathMonitor`), or free disk space is below 2 GB. Typing works immediately with the built-in dictionary meanwhile, progress and wait/error status appear in the Konbu input menu, and the model loads without a restart once installed. Remove Konbu from the input sources before you uninstall it.

The rest of this page is for a build of your own. Uninstall the cask first: both use the same place. No `mise` task or automated test copies files into `~/Library` or registers an input source. Default development builds (`mise run bundle` / `scripts/bundle.py build`) use a separate `.dev` bundle ID (`dev.tacogips.inputmethod.konbu.dev`), `.dev` mode IDs, and `.dev_Connection`, and bundle checks unregister test builds from LaunchServices so they never shadow the installed app. Only `scripts/release_cask.sh` and an explicit install build (`mise run bundle:release` / `scripts/bundle.py build --release`) use the released identity.

## Install

1. Build and verify an installable bundle (with the released identity) inside the checkout:

   ```sh
   mise run dict:build
   mise run bundle:release
   mise run bundle:check-release
   ```

2. Copy `bin/Konbu.app` into your user Input Methods folder:

   ```sh
   mkdir -p ~/Library/Input\ Methods
   cp -R bin/Konbu.app ~/Library/Input\ Methods/
   ```

3. Run `~/Library/Input\ Methods/Konbu.app/Contents/MacOS/konbu setup` (or run `open "$HOME/Library/Input Methods/Konbu.app"` first, then `--register` and add the input sources by hand in **System Settings → Keyboard → Text Input → Input Sources → Edit… → + → Japanese**). Use `--romaji`, `--kana`, or `--no-model` as needed, or `konbu --help` / `konbu --version`.
4. Until a model finishes downloading, Konbu converts with the built-in dictionary and displays the download or missing status in the input menu (e.g. `モデル: genmai-90M ダウンロード中 43%` or `モデル: genmai-90M 未導入（辞書のみ）`). You can also manage, cancel, or delete models and toggle `auto_download_model` from **設定…** (`konbu-ui`). See [docs/settings.md](settings.md) for all `settings.json` options, including `auto_download_model` and `context_range` (`1..=200` characters per side or `"line"`, default `80`, with measured latency costs for `"line"`).
5. After installation, use [docs/manual-check.md](manual-check.md) to verify live application behavior under macOS `IMKServer`, and see [docs/requirements-status.md](requirements-status.md) for the summary of automated vs. owner-confirmed checks.

## Update

1. Build and verify the new installable bundle:

   ```sh
   mise run dict:build
   mise run bundle:release
   mise run bundle:check-release
   ```

2. Replace the installed bundle:

   ```sh
   rm -rf ~/Library/Input\ Methods/Konbu.app
   cp -R bin/Konbu.app ~/Library/Input\ Methods/
   ```

3. Run `open "$HOME/Library/Input Methods/Konbu.app"` (or `konbu setup`), restart any app that was open during the update if typing does not work in it, or log out and log back in so macOS restarts the input method process with the new binary and dictionary.

## Cleaning Unused Model Files

Nothing is deleted automatically. To reclaim disk space from downloaded source files of verified models, stale download leftovers, or retired models (`zenz-v3.5-xsmall`, `nagamochi-v1-stage2`):

- **In Settings**: open **設定… → モデル** and click **未使用ファイルを整理…**. Konbu shows the exact list of paths, sizes, and reasons and deletes nothing until you click **一覧のファイルを削除**.
- **In a terminal**:

  ```sh
  # Preview what could be removed (deletes nothing)
  ~/Library/Input\ Methods/Konbu.app/Contents/MacOS/konbu-model clean

  # Delete exactly that list
  ~/Library/Input\ Methods/Konbu.app/Contents/MacOS/konbu-model clean --delete

  # Delete an installed model that is not currently chosen (only when named explicitly)
  ~/Library/Input\ Methods/Konbu.app/Contents/MacOS/konbu-model clean genmai-310M --delete
  ```

Weights of the chosen model (including its CPU fallback sections), licence and notice texts, `settings.json`, files Konbu did not create, symlinks, running downloads, and currently open models are never removed.

## Remove

1. Open **System Settings → Keyboard → Text Input → Input Sources → Edit…** and remove **Konbu**.
2. Log out and log back in.
3. Delete the installed bundle and (optionally) any settings or downloaded models:

   ```sh
   rm -rf ~/Library/Input\ Methods/Konbu.app
   rm -rf ~/Library/Application\ Support/konbu
   ```

## Publish a release

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `app/bundle/Info.plist`, run `mise run test`, commit and push.
2. Build, sign, notarize and package it from the clean checkout. This publishes nothing:

   ```sh
   kinko exec --env APPLE_SIGNING_IDENTITY,APPLE_ID,APPLE_PASSWORD,APPLE_TEAM_ID -- scripts/release_cask.sh
   ```

3. Tag the commit `v<version>`, create the GitHub release with the DMG, download it again and compare its SHA-256.
4. Set `version` and `sha256` in `Casks/konbu.rb` of `tacogips/homebrew-tap`, install it from there and push the tap.
