<p align="center"><img src="icon1024.png" width="128" alt="Papack"></p>

# Papack

**[English](README.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Français](README.fr.md) | [Español](README.es.md) | [हिन्दी](README.hi.md) | [العربية](README.ar.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português](README.pt.md) | [Nederlands](README.nl.md) | [Русский](README.ru.md)**

**Move your Mac apps and their data to an external drive, and clean up the junk. Free and open source.**

Papack is a native macOS app (SwiftUI) for app data moving and cleanup:

- **App moving** — move an app to an external drive (USB SSD or NAS), a symlink stays in place so it keeps working as usual. Move it back any time; any failure rolls the whole group back.
- **Data moving** — move app data as one group (containers, Application Support, caches, logs, WebKit, HTTP storage, saved window state; Preferences stay put). App and data must live on the same drive. Sandbox containers keep their local skeleton, only the contents are linked out.
- **Orphan recognition** — leftover data whose app is gone is identified by container metadata, placeholder packages and a full-disk check (app folders, LaunchServices, Spotlight), shown with its real (localized) name and marked as orphan data.
- **One-click cleanup** — caches, logs, temp files, installers, old versions, trash, build artifacts and more, listed by category with reasons. Confirmed orphans are ticked by default; anything that may hold logins, cookies or chat data is never ticked for you. Account, login and chat records are never listed. Cleanup deletes permanently after a second confirmation, then shows how much was freed.
- **WeChat / QQ cleanup** — dedicated pages clean chat media and caches by age; chat databases, login and config are never touched. Items go to the Trash.
- **Update handling & health check** — if an update reinstalls a moved app on the internal disk, Papack merges it back to the external drive (newer file wins, nothing permanently deleted). Broken links are repaired; running apps are never closed for you.
- **NAS guard** — app bundles that cannot run from SMB/NAS (Electron, hardened-runtime, Intel, extensions, …) are blocked before moving, with the reason shown. Data can still go to a NAS.
- **14 languages** — English, Simplified Chinese, Traditional Chinese, Japanese, Korean, French, Spanish, Hindi, Arabic (RTL), German, Italian, Portuguese, Dutch and Russian. Follows your system language by default; switch any time in the sidebar. WeChat / QQ cleanup pages show only in Chinese.
- **In-app updates** — checks GitHub Releases on launch; one click downloads the DMG, replaces the app and restarts.

## Screenshots

![App moving](docs/screenshots/app-migration.png)

![Data moving](docs/screenshots/data-migration.png)

![Confirm migration](docs/screenshots/migrate-confirm.png)

![One-click cleanup](docs/screenshots/cleanup.png)

![Cleanup list](docs/screenshots/cleanup-list.png)

![WeChat cleanup](docs/screenshots/wechat-clean.png)

![QQ cleanup](docs/screenshots/qq-clean.png)

Requires macOS 14+. Full Disk Access is needed for complete scans (grant once).

## Download

Get the DMG from [Releases](https://github.com/SSStingg/Papack/releases/latest) and drag it into Applications.

## Build

```sh
./build.sh   # build and install to /Applications/Papack.app
```

## Changelog

- **v1.0.3** — Follow-up audit fixes: unreadable container subfolders are never treated as empty shells, empty-journal rollback no longer relinks local data away, system paths under /private are protected, and Dock repair backup works on first use.
- **v1.0.2** — Safety hardening from a full code audit: installers and unfinished downloads are no longer ticked by default, empty containers need manual confirmation, core home folders are protected from deletion, group-container settings stay on the internal disk, guessed data pairings are opt-in, plus 19 more fixes. Verified with real app migration round-trips.
- **v1.0.1** — 14-language UI.
- **v1.0.0** — First release.

## License

GPL-3.0. Copyright © SSStingg.


