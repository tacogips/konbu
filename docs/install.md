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
4. Open **System Settings → Keyboard → Text Input → Input Sources → Edit… → +**, select **Japanese**, and add **Konbu** (Japanese and Roman modes).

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
