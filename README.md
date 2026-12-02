# Kindle Fix Stuck Local Downloads (`cc.db` Unlocker)

[English](README.md) | [简体中文](README_zh.md)

A lightweight, on-device shell scriptlet for jailbroken Kindles to unlock **already-downloaded local books** that got permanently stuck in **"Queued / Download Failed"** (unopenable) state after batch/re-delivery pushes from Amazon's website.

## Why This Happens

When you select an entire collection or re-push books from Amazon's **Manage Your Content and Devices** page to a Kindle that already has those `.kfx` / local files on disk:

1. Amazon sends fresh `legacy.GET.PDOC` delivery tasks to the Kindle, and `ManifestToDoHandler` / `CDMQ` sets `p_isDownloading = 1` in `/var/local/cc.db` (`Entries` table) before checking whether the file body actually needs replacing.
2. When `tmd` fetches the main book asset (`KINDLE_MAIN_BASE`), Amazon S3 sees the matching `ETag` in `.sdr/AssetDownloadMetadata.meta` and responds with **`HTTP 304 Not Modified`** (`len=0, saved=0`).
3. Meanwhile, personal documents without cloud annotations often return **`HTTP 404`** for their `KINDLE_USER_ANOT` sidecar (`FionaCDEServiceEngine/sidecar`).
4. On `HTTP 304` + `HTTP 404` (especially under concurrent batch pushes), `KindleContentDownloadManagerApplication` logs `FormatTypeHelper:ERROR Required assets were not present into the file transfer response map`, `ReadNowDownloadListener:Error`, `TMDDownloadController:Error`, and `CDMQ - Removing Error`, failing to roll back `p_isDownloading = 1` to `NULL`.
5. Even though the `.kfx` files are completely intact in `/mnt/us/documents/`, `KPPMainApp` treats `p_isDownloading = 1` as an unfinished download: tapping the cover triggers `download_book` instead of opening the local reader, **Remove Download** is unavailable, and rebooting does not reset `/var/local/cc.db`.

## What `FixStuckBooks.sh` Does

`FixStuckBooks.sh` runs directly on the Kindle (no PC required once copied) and **only unlocks books whose local files are verified intact and unmodified**, leaving genuinely missing or updated books for normal download:

1. **Sanity & space check**: Verifies `DBOK = 1` in `/var/local/cc.db` and at least `10 MB` free space on `/mnt/us`.
2. **4-step per-book verification** (for `p_isDownloading = 1 AND p_isArchived = 0 AND length(p_location) > 0`):
   - Skips any entry whose `p_location` is empty or archived (new/undownloaded books are untouched).
   - Confirms the local book file exists and is non-empty (`test -f` and `test -s`).
   - Confirms the actual byte size (`wc -c`) matches `p_diskUsage` in `cc.db` (if `> 0`).
   - If `.sdr/<p_cdeKey>.mf` exists from a recent push, checks that the local byte size also matches `KINDLE_MAIN_BASE`'s `"size"` in `.mf` (if the cloud file size changed, it skips unlocking so the update can download normally).
3. **No-op exit**: If `0` stuck intact local books are found, it logs and exits without stopping services or rebooting.
4. **Safe backup, update, and reboot**:
   - Saves a rolling SQLite online backup to `/mnt/us/cc_db_backup_latest.db`.
   - Detaches cleanly via `nohup` (ignoring `HUP`/`TERM`/`INT`), stops `kppmainapp`, `framework`, `scanner`, `tmd`, and `todo` so in-memory caches cannot overwrite the DB.
   - Resets `p_isDownloading = NULL` **only** for the verified `p_uuid`s, verifies `DBOK = 1`, writes `/mnt/us/fix_stuck_log.txt` (kept in USB root so Kindle does not index it as a `.txt` book), `sync`s, and reboots.

> **Caveat**: If a store book is updated in place under the exact same `p_cdeKey`, has **no** new `.mf` fetched yet (or happens to have the exact same byte size), an offline local check cannot detect the cloud-side change. Documents re-uploaded via Send-to-Kindle receive a brand-new `p_cdeKey`, so they are automatically skipped and downloaded normally.

## Requirements

- A **jailbroken Kindle** capable of running `.sh` scriptlets from `/mnt/us/documents/` (developed and tested on KPP / Muscat firmware `4097470002`, Linux `3.0.35`, with preinstalled `sqlite3`).
- `FixStuckBooks.sh` **must** use Unix `LF` (`\n`) line endings (enforced in this repo via `.gitattributes`).

## Usage

1. Connect your Kindle via USB and copy `FixStuckBooks.sh` into the Kindle `documents/` directory (e.g. `E:\documents\FixStuckBooks.sh` on Windows).
2. **Safely eject** the Kindle from your computer before unplugging the cable.
3. Enable **Airplane Mode** on the Kindle (recommended so pending cloud pushes do not re-lock books right after reboot).
4. In the Kindle Library, tap **`Fix Stuck Local Books`** (sort by Recent if it is not near the top).
5. Wait ~5–10 seconds for the Kindle to update `/var/local/cc.db` and automatically reboot.
6. Test opening your previously stuck books while still in Airplane Mode.
7. *(Optional)* Remove `FixStuckBooks.sh` from `documents/` (or move it into a non-indexed folder such as `koreader/`) if you do not want the scriptlet entry visible in your Library. Execution logs and the latest DB backup are saved in the Kindle USB root at `/mnt/us/fix_stuck_log.txt` and `/mnt/us/cc_db_backup_latest.db`.

## How to Prevent This Issue

- **Avoid Select-All / Batch Re-Delivery** on Amazon's website for collections containing books already on your Kindle. Only deliver missing titles, 1–3 books at a time.
- **Keep plenty of free space** (`>= 300–500 MB`) to avoid `FAT panic` read-only protection and `.bad_file` corruption during indexing/USB transfers.
- **Always use Safe Eject** before unplugging the USB cable.

## Disclaimer

This tool modifies `/var/local/cc.db` on your device (with an automatic backup to `/mnt/us/cc_db_backup_latest.db` prior to modification). Note that Kindle's `Entries` table uses a custom `icu` collation sequence, so standalone CLI `sqlite3` cannot run `PRAGMA integrity_check`; the script validates `DBOK` and row integrity safely without invoking `icu`-dependent indexes. Use at your own risk.
