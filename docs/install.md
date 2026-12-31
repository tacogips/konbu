# Installing, updating and removing Konbu

Most people install the signed and notarized release:

```sh
brew install --cask tacogips/tap/konbu
brew upgrade --cask konbu
brew uninstall --cask konbu
```

The cask puts `Konbu.app` into `~/Library/Input Methods`. If macOS does not list the input sources, run
`"$HOME/Library/Input Methods/Konbu.app/Contents/MacOS/konbu" --register`, or log out and in once. Homebrew runs its own
steps in a sandbox that cannot reach the input source service, so the cask cannot do this itself. The [README](../README.md) describes the first setup. Remove Konbu from the input sources before you uninstall it.

The rest of this page is for a build of your own. Uninstall the cask first: both use the same place. No `mise` task or automated test
copies files into `~/Library` or registers an input source.

## Install

1. Build and verify the bundle inside the checkout:

   ```sh
   mise run dict:build
   mise run bundle
   mise run bundle:check
   ```

2. Copy `bin/Konbu.app` into your user Input Methods folder:

   ```sh
   mkdir -p ~/Library/Input\ Methods
   cp -R bin/Konbu.app ~/Library/Input\ Methods/
   ```

3. Run `~/Library/Input\ Methods/Konbu.app/Contents/MacOS/konbu --register`, or log out and in again.
4. Open **System Settings → Keyboard → Text Input → Input Sources → Edit… → +**, select **Japanese**, and add **Konbu romaji** (romaji typing), **Konbu kana** (direct JIS kana typing), and/or **Konbu alphanumeric** (direct Latin typing).
5. Until a model is downloaded, Konbu converts with the dictionary and displays the missing model name in the input menu (`モデル: genmai-90M 未導入（辞書のみ）`). To enable language-model ranking and range correction, open **設定…** from the Konbu input menu, switch to **モデル**, review the size, base model, licence, and source, and download **genmai-90M** (default) or **genmai-310M** (more accurate, more memory). See [docs/settings.md](settings.md) for all `settings.json` options, including `context_range` (`1..=200` characters per side or `"line"`, default `40`, with measured latency costs for `"line"`).
6. After installation, use [docs/manual-check.md](manual-check.md) to verify live application behavior under macOS `IMKServer`, and see [docs/requirements-status.md](requirements-status.md) for the summary of automated vs. owner-confirmed checks.

## Update

1. Build and verify the new bundle:

   ```sh
   mise run dict:build
   mise run bundle
   mise run bundle:check
   ```

2. Replace the installed bundle:

   ```sh
   rm -rf ~/Library/Input\ Methods/Konbu.app
   cp -R bin/Konbu.app ~/Library/Input\ Methods/
   ```

3. Log out and log back in so macOS restarts the input method process with the new binary and dictionary.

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
