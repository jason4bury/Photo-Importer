# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.04] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Phones, Choosing, Importing and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.03] - 2026-12-26

### Fixed
- When Windows (or another program) asks Photo Importer to close, it now closes, as if you'd pressed its X, instead of staying open. Before, the "Where should your photos go?" question on the first start, or any other window that was open, stopped the request from getting through. A close request that comes while a window is open closes that window first (as if you'd pressed its Cancel), then asks "Stop and close?" as usual if an import is running.
- When Windows shuts down or signs you out during an import, Photo Importer stops after the file it's copying (what's been copied is kept) and saves its settings, without asking.

### Changed
- If a folder on a phone can't be listed (for example on a locked iPhone, or one unplugged part-way through), that's now written in the log. Before, the folder just looked empty with nothing said.
- Easier-to-see scrollbars in the light look: the scrollbar handle is darker, so it stands out from the page. The dark look is unchanged.

## [1.02] - 2026-12-26

### Changed
- If the app can't check whether Microsoft's HEIF Image Extensions are installed, it now writes that in its log instead of saying nothing.
- Notes in the code now explain the other places where the app ignores a problem on purpose. Nothing else works differently.

## [1.01] - 2026-12-25

### Changed
- **Help** now names every button: Tick all, Tick none and Remove from list (the photos stay).

## [1.00] - 2026-12-18
First release.

### Added
- Phones plugged in by USB (iPhone and Android) found through Windows' own Portable Devices support, with no extra drivers or apps beyond Apple's own iPhone driver (an iPhone that shows up is taken as having it, as Apple Devices from the Microsoft Store doesn't add the older driver services); their camera folders (DCIM\100APPLE and the like, Camera, and the month folders such as 202509_a that newer iPhones show with no DCIM folder) and Screenshots folders are read in the background. Each phone file is kept by its shell ID, as an iPhone's files can't be found again by name. Memory cards with a DCIM folder are found too, and A folder... reads any folder (and the folders inside it). The last folder used is offered again.
- Plain-words help when a phone doesn't show: an iPhone plugged in without Apple's driver (with Get Apple Devices), a locked iPhone that needs Trust This Computer or Allow, an Android phone that needs File transfer, and no phone at all.
- Photos and videos grouped by the day they were taken: the date inside the file (EXIF in JPEG, TIFF and camera raw files, the Exif item in iPhone HEIC/HEIF files, the movie header in MP4/MOV), or the file's date when it has none.
- Days list with tick boxes, a count for each day, already-imported days greyed with "N done", All new and None, and a search box with Clear (Esc clears it too).
- Thumbnails of the day's photos and videos from Windows (made in the background), with tick boxes, a play mark on videos, Done on ones already imported, and a placeholder (such as HEIC) when Windows can't show one. Phone thumbnails are turned the right way up from the photo's own orientation, as phones don't do that themselves. Phone files are always read to their end (an iPhone left part-way through a file hands out the wrong contents afterwards), so Cancel stops after the file it's copying, and a copy whose size doesn't match what the phone says is never kept. Click a picture to change its tick.
- Import N new... (Ctrl+I) copies the ticked ones into Save into, with a folder for each day: 2026\2026-12-13 (the start setting), 2026-12-13, 13 Dec 2026 or 2026\12 - December. Never copies over a file: a different file with the same name gets (2). Copies go to a hidden temporary folder first and are moved into place when complete, so nothing half-copied is left. Progress bar and Cancel; the window keeps working while it imports.
- Already have: skipped by same name and size, or by checking the contents too. What's in Save into and Photo Importer's own list of what it has imported (imported.txt) both count, so running it again never makes duplicates. Settings has Forget what's been imported.
- After import: Leave on phone. Nothing is ever deleted from a phone.
- Save into starts blank and is never picked for you: the first time, Photo Importer suggests a Phone Photos folder in your Pictures folder, which you can use or change. Type a folder (with Clear), Browse... with the Windows 11 folder picker, or Open folder.
- Imports done list (history.json): when, from where, how many copied and already there, Open folder, Remove from list.
- Status bar in a darker rust: how many are new, what's happening, and the keys (Ctrl+I, F5, F1).
- Rust colour (#B7410E), Light / Dark / Follow Windows look, slim scroll bars, a solid multi-size taskbar icon (a photo with a download arrow), "Photo Importer v1.00" in the title bar, the app's own message boxes, Help (F1), About, Settings that stay open after Save, and a window (1780 x 1180) that remembers its size and place and is kept on screen.
- Settings, the imports done and the list of what's been imported in %APPDATA%\Photo Importer.
