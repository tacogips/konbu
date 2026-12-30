# Installing, Updating, and Removing Konbu

> Only the owner runs these commands. No `mise` task or automated test copies files into `~/Library` or registers an input source.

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

3. Log out of macOS and log back in (InputMethodKit discovers new bundles on login).
4. Open **System Settings → Keyboard → Text Input → Input Sources → Edit… → +**, select **Japanese**, and add **Konbu Japanese (Romaji)** (romaji typing), **Konbu Japanese (Kana)** (direct JIS kana typing), and/or **Konbu Alphanumeric** (direct Latin typing). On a Japanese macOS system these appear as **Konbu（ローマ字）**, **Konbu（かな）**, and **Konbu（英数）**.
5. Until a model is downloaded, Konbu converts with the dictionary and displays the missing model name in the input menu. To enable language-model ranking and range correction, open **Settings…** from the Konbu input menu, switch to **Models**, review the size, base model, licence, and source, and download **genmai-90M** (default) or **genmai-310M** (more accurate, more memory). See [docs/settings.md](settings.md) for all `settings.json` options, including `context_range` (`1..=200` characters per side or `"line"`, default `40`, with measured latency costs for `"line"`).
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

## Remove

1. Open **System Settings → Keyboard → Text Input → Input Sources → Edit…** and remove **Konbu**.
2. Log out and log back in.
3. Delete the installed bundle and (optionally) any settings or downloaded models:

   ```sh
   rm -rf ~/Library/Input\ Methods/Konbu.app
   rm -rf ~/Library/Application\ Support/konbu
   ```
