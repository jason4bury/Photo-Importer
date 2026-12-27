<p align="center">
  <img src="assets/Photo-Importer.png" alt="Photo Importer icon" width="128">
</p>

# Photo Importer

Bring the photos and videos off your phone into a folder for each day.

![Version](https://img.shields.io/badge/version-v1.04-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Photo-Importer)

## ✨ Features

Photo Importer is a PowerShell/WPF app for Windows. Plug in your phone, tick the days you want, and click Import: your photos and videos are copied into your photos folder, with a folder for each day they were taken. It works with iPhones and Android phones through Windows' own phone support, so there's nothing extra to install (an iPhone needs Apple's driver, which comes with Apple's free Apple Devices app). Nothing is ever deleted from your phone, and everything happens on your PC.

- **iPhone and Android, by USB cable**: phones show in the **Phone** list at the top. Their camera folders (such as the month folders like 202509_a or DCIM\100APPLE on an iPhone, DCIM\Camera on Android) and Screenshots folders are read in the background, so the window never freezes.
- **Memory cards and folders too**: a camera's memory card shows by itself; **A folder...** reads any folder and the folders inside it.
- **Plain-words help when the phone doesn't show**: unlock the iPhone and tap Trust, choose File transfer on an Android phone, or get Apple's driver (with a **Get Apple Devices** button) when an iPhone is plugged in without it.
- **Grouped by the day they were taken**: the date saved inside each photo or video (JPEG, HEIC, camera raw, MP4 and MOV), or the file's date when it has none.
- **Days on the left** with tick boxes and a count for each day. Days already imported are greyed and say how many are done. **All new**, **None**, and a search box with **Clear**.
- **Thumbnails in the middle** for the day you pick, with a tick box on each, a play mark on videos and **Done** on ones already imported. iPhone HEIC photos show as thumbnails when Microsoft's free HEIF Image Extensions is installed, and as a HEIC placeholder when it isn't (they import either way).
- **Import N new...** (Ctrl+I) with a progress bar and **Cancel**. Nothing half-copied is ever left, and a photo is never copied over another file (a different one with the same name gets (2)).
- **Folders the way you like**: 2026\2026-12-13 (the start setting), 2026-12-13, 13 Dec 2026, or 2026\12 - December.
- **Never twice**: what's already in your photos folder, and everything Photo Importer has imported before, is skipped, by same name and size or (slower, but sure) by checking the contents.
- **Leave on phone**: Photo Importer never deletes anything from your phone.
- **Imports done**: every import, with how many were copied and how many you already had, and Open folder.
- **Light, dark or the same as Windows**, slim scroll bars, keyboard keys (Ctrl+I, F5, F1), Help and About. It remembers the window's size and place.

## 🖼️ Screenshots

![Photo Importer with some days already imported and the newest day ticked](docs/screenshots/main-window.png)

![The dark look](docs/screenshots/main-window-dark.png)

![A locked iPhone: what to do, in plain words](docs/screenshots/iphone-trust.png)

*The pictures in the screenshots are drawn by the test script: none are real photos.*

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- For an iPhone: Apple's iPhone driver, which comes with Apple's free [Apple Devices](https://apps.microsoft.com/detail/9NP83LWLPZ9K) app (or iTunes). Android phones need nothing extra.
- Optional: Microsoft's free HEIF Image Extensions, to see iPhone HEIC photos as thumbnails.

## 📦 Installation

1. Download `Photo-Importer-v1.03.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Photo Importer.cmd** in the unzipped folder. It makes a **Photo Importer** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Photo Importer.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Photo Importer v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Photo Importer.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

`tools\Make-Icon.ps1` draws the icon in the app's colour, `tools\New-TestPhotos.ps1` makes a folder of made-up sample photos and videos, and `tools\Test-Start.ps1` is the start test that uses them (see the notes at its top); none of them are part of the release.

## 🚀 Usage

1. Start Photo Importer (the shortcut, the Start menu, or **Photo Importer.cmd**).
2. The first time, it asks where your photos should go. Click **Use this folder** for the Phone Photos folder in your Pictures folder, or **Choose another...**.
3. Plug in your phone and unlock it.
   - **iPhone**: tap **Trust** when it asks "Trust This Computer?" (and **Allow** if it asks about photos and videos).
   - **Android**: swipe down, tap the USB notice and choose **File transfer**.
4. Click **Refresh** if your phone isn't in the **Phone** list yet. Its photos are read and grouped by day.
5. Tick the days (or single pictures) you want. Everything new is ticked to start with.
6. Click **Import N new...**. When it's done, click **Open folder** to see them.

Run it again whenever you like: what you've already imported is greyed and skipped.

## ⚙️ Configuration

At the bottom of the window: **Save into** (type a folder, **Browse...** to pick one, **Clear**, **Open folder**), **Folders** (how each day's folder is named), **Already have** (same name and size, or check the contents) and **After import** (always Leave on phone).

**Settings** has the look (Light, Dark or the same as Windows) and **Forget what's been imported**, which empties Photo Importer's own list of what it has imported (your photos aren't touched). Settings stays open after Save.

Save into starts blank, so a new install asks first and never picks a folder by itself.

**Where settings live:** your settings, the imports done and the list of what's been imported are in `%APPDATA%\Photo Importer\` (`settings.json`, `history.json` and `imported.txt`). They stay on your PC and are never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch them. Photo Importer doesn't use the internet.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

iPhone, Apple Devices and iTunes are trademarks of Apple Inc. Android is a trademark of Google LLC. Photo Importer is not made by or connected with either.

Created by Jason Rhodes, built with Claude (Anthropic).
