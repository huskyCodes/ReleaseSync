# ReleaseSync for Mac

A native SwiftUI app that looks and feels like [ReleaseSync on Windows](../README.md): the same sidebar (Library, Updates, Discover, Try later, Scan, Import & Export, Activity, Settings), the same cards, colours, grid and list views, groups, filters and details drawer, in a real Mac window with the system's sidebar, toolbar, Liquid Glass materials, SF Symbols and Mac shortcuts. The colours, sizes and wording come from the Windows app's theme files.

**What works today.** The app works on its own: there is nothing to set up, and no account or token is needed.
- **Your library** is a file on this Mac, with groups (also automatic ones by type), favorites, hidden apps, notes and tags. Each project's latest release is looked up: version, date, notes, and which file suits this Mac.
- **Add apps** with a link, owner/repo or search words in the top bar, from Discover, from Try later, or from a list. GitHub, GitLab, Codeberg and self-hosted Gitea or Forgejo sites work. A copy you already have is recognised, so it isn't installed twice.
- **Scan Mac** finds the apps you already have and links the ones it is sure of (well-known apps, the address an app updates itself from, and Homebrew's data if it is on the Mac). The rest can be searched for, and nothing uncertain is added by itself.
- **Install, update, roll back, uninstall.** Disk images, zip and tar files are unpacked and checked by ReleaseSync; installer packages are handed to the macOS Installer. You can install any version, reinstall, move an app, or follow a project's source code instead of its releases. The version that is replaced is kept, so it can be put back. Uninstalled apps go to the Trash.
- **Checks before anything is installed:** SHA-256 against what the project published, code signature, notarization, whether the developer is the same as for the copy you have, GitHub's build records, and VirusTotal if you add a key. A checksum mismatch or a broken signature always stops; anything unsigned asks first.
- **Updates** are checked on a schedule, with a notification, a menu bar icon, and automatic updating for the apps you choose. ReleaseSync also tells you when there is a newer ReleaseSync.
- **Backups** of your library and settings on a schedule. Backups made by ReleaseSync on Windows can be restored too, and Obtainium exports and link lists can be imported.
- **Syncing** with your other devices through a private GitHub Gist or a folder is optional, and off until you turn it on. If you set a sync passphrase, the synced copy is always locked with it.

Not done yet: **Find my devices on this network** is designed (see [docs/LAN-PRESENCE.md](../docs/LAN-PRESENCE.md)); the screens exist but nothing listens or announces yet. There is no notarized download yet either, so for now you build it yourself.

**GitHub requests.** Everything is built to use as few as it can: checks are conditional (an unchanged project answers "not modified" and costs nothing), run a few at a time, pause before the hourly allowance is gone, and a counter in the sidebar and on Discover shows what is left. Discover has a Light mode that asks for about a third as much; in Full mode it quietly prepares the other tabs when a token is saved and plenty of allowance is left. What the app learns about your apps' releases is kept in a file encrypted with a key held in your Keychain, because it would otherwise show which projects you follow even if your library is locked.

It uses [ReleaseSyncKit](../ReleaseSyncKit) for the sync file (the same rules as the Windows app) and needs macOS 14 or later. It looks best on macOS 26 and later, where the system's Liquid Glass look is used.

## Build and run

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`):

```
cd ReleaseSyncMac
xcodegen generate
open ReleaseSync.xcodeproj
```

Run the `ReleaseSync` scheme, or from a terminal: `xcodebuild -scheme ReleaseSync -destination 'platform=macOS' test`. One test downloads and installs a real open-source app into a temporary folder; it only runs when asked: `TEST_RUNNER_RELEASESYNC_LIVE_TEST=1 xcodebuild … test -only-testing:ReleaseSyncTests/LiveInstallTests`.

To look around without an account, run a Debug build with the argument `--demo`: it shows a made-up library and fetches nothing and never touches the Keychain. Other Debug-only arguments: `--page library|tryLater|settings|updates|…`, `--drawer` (open the first app), and `--snapshot <folder> --name <file> --appearance dark|light`, which saves a picture of the app's own window and quits (this is how the layout is checked without screen-recording access). None of this is in a Release build.

## Signing

By default the app is signed "ad hoc", for your own Mac only, so you don't need an Apple account to build it. Your own team, signing identity and bundle identifier go in `Config/Local.xcconfig` (copy `Config/Local.xcconfig.example`); that file is not committed.

## Making a real app, and releasing it

**For your own Mac.** `scripts/install.sh` builds the app, puts it in Applications (replacing the copy there) and removes the build files, so there is only ever one ReleaseSync on the Mac. Close ReleaseSync first.

**For everyone else.** `scripts/release.sh` builds it, signs it with a Developer ID, puts it in a disk image, has Apple notarize it and staples the ticket, so it opens on any Mac with no warning. It needs, once:

1. A **Developer ID Application** certificate in your Keychain (Xcode, Settings, Accounts, your team, Manage Certificates, +, Developer ID Application; only the account holder can make it).
2. A notarization login stored in your Keychain (it asks for an app-specific password from appleid.apple.com, and keeps it there; nothing goes in this repository): `xcrun notarytool store-credentials "releasesync-notary" --apple-id "you@example.com" --team-id "YOURTEAMID"`

Then: `DEVELOPER_ID="Developer ID Application: Your Name (YOURTEAMID)" NOTARY_PROFILE="releasesync-notary" scripts/release.sh`. The result is `dist/ReleaseSync-<version>.dmg` and its SHA-256, ready to attach to a GitHub release. Add `SKIP_NOTARIZE=1` (and use any signing identity) to try the steps without sending anything to Apple. The version number comes from `MARKETING_VERSION` in `project.yml`.

## Your token and passphrase

None of these are needed. A GitHub token raises the number of requests you may make each hour, and syncing through a Gist needs one with the "gist" permission; a sync passphrase locks the synced library. You add them in **Settings** (⌘,). They are stored in your Mac's login Keychain under the same names the Windows app uses (`ReleaseSync/GitHubToken`, `ReleaseSync/SyncPassphrase`, `ReleaseSync/VirusTotalKey`) and nowhere else: not in files, logs, backups or preferences. The token is sent only to `api.github.com`. The app collects nothing and has no accounts or analytics.

A copy signed ad hoc is a different "app" to the Keychain each time it is rebuilt, so macOS may ask once whether to allow access. A properly signed copy doesn't.

## Entitlements and hardened runtime

- **Hardened runtime: on**, with no exceptions.
- **App Sandbox: off.** Installing apps means writing to `/Applications` and running macOS's own tools (`hdiutil`, `ditto`, `codesign`, `spctl`), which the sandbox doesn't allow. Those tools are started with an exact list of arguments, never through a shell. The app is meant to be shared as a notarized download from GitHub, not through the App Store.
- **Entitlements: none** in a Release build. (Debug builds carry Xcode's `get-task-allow` so they can be debugged.)
- Keychain access never happens on the main thread, so the app stays responsive while macOS asks for permission. Preferences such as grid or list, sorting and light or dark are ordinary app preferences; no secrets and no library data are kept there. The library is in `~/Library/Application Support/ReleaseSync`.
