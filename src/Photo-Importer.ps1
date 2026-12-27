<#
.SYNOPSIS
    Photo Importer - brings photos and videos off a phone, a memory card or any folder into folders
    named by the day they were taken.

.DESCRIPTION
    Lists the photos and videos on a phone plugged in by USB (iPhone or Android, through Windows' own
    Portable Devices support, so no extra drivers or apps), on a memory card, or in any folder, grouped
    by the day they were taken (the date inside the photo, or the file's date when it has none). Tick the
    days or the pictures you want and Import copies them into your photos folder, one folder per day.
    Things already imported are greyed and skipped, so running it again never makes duplicates.
    Nothing is ever deleted from the phone.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Photo Importer v<version>\" release folders, their zips and
                                        "Photo Importer.lnk", made by Build.cmd (no exe)
    Settings, the imports done and the list of what's been imported: %APPDATA%\Photo Importer

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Photo Importer v<version>".
$script:AppName     = 'Photo Importer'
$script:AppVersion  = '1.04'
$script:Description = 'PowerShell/WPF tool for bringing photos and videos off an iPhone, an Android phone, a memory card or any folder into folders named by the day they were taken'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Photo-Importer'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data
$script:AppId       = 'jason4bury.Photo-Importer'   # taskbar ID; the shortcut made by New-PhotoImporterShortcut.ps1 uses the same one

# The app's one colour, fixed at build time (no colour setting in the app). Change it here only;
# the light and dark shades are worked out from it. tools\Make-Icon.ps1 reads it to draw the icon.
$script:AccentColour = '#B7410E'   # Rust (chosen at build time; no colour setting in the app)
$script:FillColour   = '#B7410E'   # behind white text: 5.6:1, easy to read

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Photo Importer v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Never inside Source\ (keeps personal data out of git) or a
       release folder (each version has its own). PI_DATA_DIR overrides it (for tests). #>
    if ($env:PI_DATA_DIR) { return $env:PI_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:HistoryPath  = Join-Path $script:DataDir 'history.json'
$script:IndexPath    = Join-Path $script:DataDir 'imported.txt'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

# Folder picker: when this tool needs the user to choose a folder, use
#   $dlg = New-Object HomeTools.FolderDialog; $dlg.Description = '...'; if ($dlg.ShowDialog() -eq 'OK') { $dlg.SelectedPath }
# (Windows' own Explorer-style box), never System.Windows.Forms.FolderBrowserDialog.
# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}




# ---------------------------------------------------------------------------
#  The parts that need to be quick or that talk to Windows: the photo and
#  video list, reading the date a photo was taken from inside it, the phone
#  (through the Windows shell, as File Explorer sees it), thumbnails and the
#  import itself. Each job runs on its own thread and sets Done when it's
#  finished; the window's timer looks at them, so the window never freezes.
# ---------------------------------------------------------------------------
if (-not ('PhotoImporter.ImportJob' -as [type])) {
    $refs = @([Windows.Media.ImageSource].Assembly.Location, [Windows.DependencyObject].Assembly.Location, [System.Xaml.XamlReader].Assembly.Location, 'System.Management')
    Add-Type -ReferencedAssemblies $refs -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using ComTypes = System.Runtime.InteropServices.ComTypes;

namespace PhotoImporter {
    public class Bindable : INotifyPropertyChanged {
        public event PropertyChangedEventHandler PropertyChanged;
        protected void Changed(string name) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(name)); }
    }

    // One photo or video, on a phone (Path is the shell's name for it) or in a folder (Path is the file).
    public class MediaItem : Bindable {
        public string Name { get; set; }
        public string Path { get; set; }
        public bool OnPhone { get; set; }
        public int Turn;   // EXIF orientation the phone reports (6 = turn right, 8 = turn left, 3 = upside down)
        public long Size { get; set; }
        public DateTime Taken { get; set; }
        public DateTime FileDate { get; set; }
        public bool IsVideo { get; set; }
        public DateRow Day;
        public string Key { get { return (Name ?? "").ToLowerInvariant() + "|" + Size; } }
        public string VideoVisibility { get { return IsVideo ? "Visible" : "Collapsed"; } }
        public string Ext { get { return System.IO.Path.GetExtension(Name ?? "").TrimStart('.').ToUpperInvariant(); } }
        public string Glyph { get { return IsVideo ? "\uE714" : "\uE91B"; } }
        private bool done;
        public bool Done { get { return done; } set { done = value; Changed("Done"); Changed("DoneVisibility"); Changed("Faded"); Changed("NameOpacity"); Changed("Tip"); } }
        public string DoneVisibility { get { return done ? "Visible" : "Collapsed"; } }
        public double Faded { get { return done ? 0.5 : 1.0; } }
        private bool ticked;
        public bool Ticked {
            get { return ticked; }
            set { if (ticked == value) return; ticked = value; Changed("Ticked"); if (Day != null && !Library.Quiet) Day.Refresh(); Library.Bump(); }
        }
        private ImageSource thumb;
        public ImageSource Thumb { get { return thumb; } set { thumb = value; Changed("Thumb"); Changed("PlaceholderVisibility"); } }
        public string PlaceholderVisibility { get { return thumb == null ? "Visible" : "Collapsed"; } }
        public double NameOpacity { get { return done ? 0.65 : 1.0; } }
        public string Tip {
            get {
                return Name + "\n" + Library.SizeText(Size) + "  \u00B7  " + Taken.ToString("ddd d MMM yyyy  HH:mm") +
                    (done ? "\nAlready imported" : "") + (OnPhone ? "" : "\n" + Path);
            }
        }
    }

    // One day: its photos and videos, with a tick that ticks them all.
    public class DateRow : Bindable {
        public DateTime Day { get; set; }
        public string Label { get; set; }
        public string Key;
        public List<MediaItem> Items = new List<MediaItem>();
        private int newCount, doneCount, tickedCount, photos, videos;
        public int Count { get { return Items.Count; } }
        public int NewCount { get { return newCount; } }
        public int DoneCount { get { return doneCount; } }
        public int TickedCount { get { return tickedCount; } }
        public bool AllDone { get { return newCount == 0; } }
        public double Faded { get { return AllDone ? 0.5 : 1.0; } }
        public string CountText { get { return Count.ToString("N0"); } }
        public string DoneText { get { return doneCount == 0 ? "" : doneCount.ToString("N0") + " done"; } }
        public string Info {
            get {
                List<string> p = new List<string>();
                if (photos > 0) p.Add(photos.ToString("N0") + (photos == 1 ? " photo" : " photos"));
                if (videos > 0) p.Add(videos.ToString("N0") + (videos == 1 ? " video" : " videos"));
                return string.Join(", ", p.ToArray());
            }
        }
        public bool? Ticked {
            get {
                if (tickedCount == 0) return false;
                bool all = true;
                foreach (MediaItem m in Items) { if ((newCount > 0 ? !m.Done : true) && !m.Ticked) { all = false; break; } }
                return all ? (bool?)true : null;
            }
            set {
                bool on = value == true;
                Library.Quiet = true;
                try { foreach (MediaItem m in Items) { m.Ticked = on && (newCount == 0 || !m.Done); } }
                finally { Library.Quiet = false; }
                Refresh();
            }
        }
        public void Refresh() {
            int n = 0, d = 0, t = 0, ph = 0, v = 0;
            foreach (MediaItem m in Items) { if (m.Done) d++; else n++; if (m.Ticked) t++; if (m.IsVideo) v++; else ph++; }
            newCount = n; doneCount = d; tickedCount = t; photos = ph; videos = v;
            foreach (string s in new string[] { "Ticked", "CountText", "DoneText", "Info", "AllDone", "Faded", "NewCount", "TickedCount" }) Changed(s);
        }
    }

    // A place to import from: a phone, a memory card or a folder.
    public class Source {
        public string Kind { get; set; }    // Phone, Card, Folder, Shell (tests), Pick
        public string Name { get; set; }
        public string Path { get; set; }
        public string Label { get; set; }
        public override string ToString() { return Label; }
    }

    public class HistoryRow {
        public object Data { get; set; }
        public string Title { get; set; }
        public string Info { get; set; }
        public string Folder { get; set; }
        public string Tip { get; set; }
    }

    public static class Library {
        static readonly string[] Photos = { ".jpg", ".jpeg", ".jpe", ".heic", ".heif", ".hif", ".avif", ".png", ".gif", ".bmp", ".tif", ".tiff", ".webp",
                                            ".dng", ".cr2", ".cr3", ".nef", ".nrw", ".arw", ".orf", ".rw2", ".raf", ".srw", ".pef" };
        static readonly string[] Videos = { ".mp4", ".mov", ".m4v", ".3gp", ".3g2", ".avi", ".mts", ".m2ts", ".mkv", ".wmv", ".mpg", ".mpeg", ".webm" };
        public static volatile bool Quiet;
        private static int tickVersion;
        public static int TickVersion { get { return tickVersion; } }
        public static void Bump() { Interlocked.Increment(ref tickVersion); }

        static bool In(string[] list, string name) {
            string e = System.IO.Path.GetExtension(name ?? "");
            foreach (string x in list) { if (string.Equals(e, x, StringComparison.OrdinalIgnoreCase)) return true; }
            return false;
        }
        public static bool IsMedia(string name) { return In(Photos, name) || In(Videos, name); }
        public static bool IsVideo(string name) { return In(Videos, name); }

        public static string SizeText(long b) {
            if (b < 1024) return b + " bytes";
            if (b < 1024L * 1024) return (b / 1024.0).ToString("0") + " KB";
            if (b < 1024L * 1024 * 1024) return (b / 1048576.0).ToString("0.0") + " MB";
            return (b / 1073741824.0).ToString("0.00") + " GB";
        }

        public static string SafeName(string name) {
            StringBuilder sb = new StringBuilder();
            foreach (char c in (name ?? "")) { if (Array.IndexOf(System.IO.Path.GetInvalidFileNameChars(), c) < 0) sb.Append(c); }
            string n = sb.ToString().Trim().TrimEnd('.');
            return n.Length == 0 ? "Photo" : n;
        }

        // The folder (under Save into) for a day, in one of the four styles.
        public static string FolderFor(DateTime d, string style) {
            CultureInfo c = CultureInfo.CurrentCulture;
            switch (style) {
                case "YMD": return d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
                case "DMonY": return SafeName(d.ToString("d MMM yyyy", c));
                case "YMonth": return d.ToString("yyyy", CultureInfo.InvariantCulture) + "\\" + d.ToString("MM", CultureInfo.InvariantCulture) + " - " + SafeName(d.ToString("MMMM", c));
                default: return d.ToString("yyyy", CultureInfo.InvariantCulture) + "\\" + d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            }
        }

        public static List<DateRow> Group(List<MediaItem> items) {
            Dictionary<DateTime, DateRow> map = new Dictionary<DateTime, DateRow>();
            CultureInfo c = CultureInfo.CurrentCulture;
            foreach (MediaItem m in items) {
                DateTime d = m.Taken.Date;
                DateRow r;
                if (!map.TryGetValue(d, out r)) {
                    r = new DateRow();
                    r.Day = d;
                    r.Label = d.ToString("ddd d MMM yyyy", c);
                    r.Key = (r.Label + " " + d.ToString("dddd MMMM", c) + " " + d.ToString("yyyy-MM-dd") + " " + d.ToString("d/M/yyyy") + " " + d.ToString("dd/MM/yyyy")).ToLowerInvariant();
                    map[d] = r;
                }
                m.Day = r;
                r.Items.Add(m);
            }
            List<DateRow> rows = new List<DateRow>(map.Values);
            rows.Sort(delegate (DateRow a, DateRow b) { return b.Day.CompareTo(a.Day); });
            foreach (DateRow r in rows) {
                r.Items.Sort(delegate (MediaItem a, MediaItem b) { int x = a.Taken.CompareTo(b.Taken); return x != 0 ? x : string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase); });
                r.Refresh();
            }
            return rows;
        }

        // Marks what's already imported (found in Save into, or in the list of what's been imported) and ticks the rest.
        public static void ApplyDone(List<MediaItem> items, Dictionary<string, List<string>> have, HashSet<string> index, bool tick) {
            Quiet = true;
            try {
                foreach (MediaItem m in items) {
                    string k = m.Key;
                    m.Done = (have != null && have.ContainsKey(k)) || (index != null && index.Contains(k));
                    if (tick) m.Ticked = !m.Done; else if (m.Done) m.Ticked = false;
                }
            } finally { Quiet = false; }
            Bump();
        }

        public static void RefreshAll(List<DateRow> rows) { foreach (DateRow r in rows) r.Refresh(); Bump(); }

        public static List<DateRow> Filter(List<DateRow> all, string query) {
            string[] words = (query ?? "").ToLowerInvariant().Split(new char[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
            if (words.Length == 0) return all;
            List<DateRow> hits = new List<DateRow>();
            foreach (DateRow r in all) {
                bool ok = true;
                foreach (string w in words) { if (r.Key.IndexOf(w, StringComparison.Ordinal) < 0) { ok = false; break; } }
                if (ok) hits.Add(r);
            }
            return hits;
        }

        public static List<MediaItem> Ticked(List<DateRow> rows) {
            List<MediaItem> list = new List<MediaItem>();
            foreach (DateRow r in rows) foreach (MediaItem m in r.Items) if (m.Ticked) list.Add(m);
            return list;
        }
        public static int CountTicked(List<DateRow> rows, out int tickedDone) {
            int n = 0; tickedDone = 0;
            foreach (DateRow r in rows) foreach (MediaItem m in r.Items) if (m.Ticked) { n++; if (m.Done) tickedDone++; }
            return n;
        }
        public static int CountNew(List<MediaItem> items) { int n = 0; foreach (MediaItem m in items) if (!m.Done) n++; return n; }

        public static HashSet<string> LoadKeys(string path) {
            HashSet<string> set = new HashSet<string>(StringComparer.Ordinal);
            try { if (File.Exists(path)) foreach (string l in File.ReadAllLines(path, Encoding.UTF8)) { if (l.Length > 0) set.Add(l); } } catch (Exception) { /* deliberate: no list yet (or it cannot be read), so nothing counts as imported before */ }
            return set;
        }
    }

    // The date a photo or video was taken, read from inside the file: EXIF in JPEG, TIFF and camera
    // raw files, the Exif item in HEIC/HEIF (iPhone), and the movie header in MP4/MOV. Null if it has none.
    public static class DateReader {
        static readonly string[] TiffLike = { ".tif", ".tiff", ".dng", ".cr2", ".nef", ".nrw", ".arw", ".orf", ".rw2", ".srw", ".pef" };
        static readonly string[] Heif = { ".heic", ".heif", ".hif", ".avif" };
        static readonly string[] QuickTime = { ".mp4", ".mov", ".m4v", ".3gp", ".3g2" };

        public static DateTime? Read(string path) {
            try {
                string e = System.IO.Path.GetExtension(path).ToLowerInvariant();
                using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 65536)) {
                    DateTime? d = null;
                    if (e == ".jpg" || e == ".jpeg" || e == ".jpe") d = Jpeg(fs);
                    else if (Array.IndexOf(TiffLike, e) >= 0) d = Tiff(fs, 0);
                    else if (Array.IndexOf(Heif, e) >= 0) d = HeifDate(fs);
                    else if (Array.IndexOf(QuickTime, e) >= 0) d = Movie(fs);
                    return Plausible(d);
                }
            } catch (Exception) { return null; }
        }

        // The EXIF orientation (1 = upright, 3 = upside down, 6 = turn right, 8 = turn left) of a JPEG or HEIC,
        // found on the way to the date. 0 when there's none.
        [ThreadStatic] static int lastTurn;
        public static int Turn(Stream s, string ext) {
            lastTurn = 0;
            try {
                string e = (ext ?? "").ToLowerInvariant();
                if (!e.StartsWith(".")) e = "." + e;
                if (e == ".jpg" || e == ".jpeg" || e == ".jpe") Jpeg(s);
                else if (Array.IndexOf(Heif, e) >= 0) HeifDate(s);
                else if (Array.IndexOf(TiffLike, e) >= 0) Tiff(s, 0);
            } catch (Exception) { /* deliberate: no date or turn in this picture; the file date is used */ }
            return lastTurn;
        }

        public static DateTime? Plausible(DateTime? d) {
            if (d == null) return null;
            if (d.Value.Year < 1990 || d.Value > DateTime.Now.AddDays(2)) return null;
            return d;
        }

        static byte[] Bytes(Stream s, int n) {
            byte[] b = new byte[n]; int got = 0;
            while (got < n) { int r = s.Read(b, got, n - got); if (r <= 0) break; got += r; }
            if (got < n) { byte[] c = new byte[got]; Array.Copy(b, c, got); return c; }
            return b;
        }
        static uint U16(byte[] b, int i, bool le) { return le ? (uint)(b[i] | b[i + 1] << 8) : (uint)(b[i] << 8 | b[i + 1]); }
        static uint U32(byte[] b, int i, bool le) { return le ? (uint)(b[i] | b[i + 1] << 8 | b[i + 2] << 16 | b[i + 3] << 24) : (uint)(b[i] << 24 | b[i + 1] << 16 | b[i + 2] << 8 | b[i + 3]); }
        static ulong BE(Stream s, int n) { ulong v = 0; byte[] b = Bytes(s, n); if (b.Length < n) throw new EndOfStreamException(); foreach (byte x in b) v = (v << 8) | x; return v; }

        static DateTime? Jpeg(Stream s) {
            if (s.ReadByte() != 0xFF || s.ReadByte() != 0xD8) return null;
            for (int guard = 0; guard < 200; guard++) {
                int m1 = s.ReadByte(); if (m1 != 0xFF) return null;
                int m = s.ReadByte(); while (m == 0xFF) m = s.ReadByte();
                if (m < 0 || m == 0xD9 || m == 0xDA) return null;
                if ((m >= 0xD0 && m <= 0xD7) || m == 0x01) continue;
                int hi = s.ReadByte(), lo = s.ReadByte(); if (hi < 0 || lo < 0) return null;
                int len = hi << 8 | lo; if (len < 2) return null;
                long start = s.Position;
                if (m == 0xE1 && len >= 14) {
                    byte[] h = Bytes(s, 6);
                    if (h.Length == 6 && h[0] == 'E' && h[1] == 'x' && h[2] == 'i' && h[3] == 'f' && h[4] == 0 && h[5] == 0) {
                        DateTime? d = Tiff(s, start + 6);
                        if (d != null) return d;
                    }
                }
                s.Position = start + len - 2;
            }
            return null;
        }

        // EXIF lives in a TIFF structure starting at b: DateTimeOriginal (0x9003), then DateTimeDigitized (0x9004)
        // in the Exif section, then DateTime (0x0132) in the first section.
        public static DateTime? Tiff(Stream s, long b) {
            s.Position = b;
            byte[] h = Bytes(s, 8);
            if (h.Length < 8) return null;
            bool le;
            if (h[0] == 'I' && h[1] == 'I') le = true; else if (h[0] == 'M' && h[1] == 'M') le = false; else return null;
            if (U16(h, 2, le) != 42) return null;
            Dictionary<int, byte[]> ifd0 = Ifd(s, b, U32(h, 4, le), le);
            if (ifd0 == null) return null;
            if (ifd0.ContainsKey(0x0112) && U16(ifd0[0x0112], 2, le) == 3) lastTurn = (int)U16(ifd0[0x0112], 8, le);
            DateTime? d = null;
            if (ifd0.ContainsKey(0x8769)) {
                Dictionary<int, byte[]> exif = Ifd(s, b, U32(ifd0[0x8769], 8, le), le);
                if (exif != null) {
                    if (exif.ContainsKey(0x9003)) d = Parse(Ascii(s, b, exif[0x9003], le));
                    if (d == null && exif.ContainsKey(0x9004)) d = Parse(Ascii(s, b, exif[0x9004], le));
                }
            }
            if (d == null && ifd0.ContainsKey(0x0132)) d = Parse(Ascii(s, b, ifd0[0x0132], le));
            return d;
        }

        static Dictionary<int, byte[]> Ifd(Stream s, long b, uint off, bool le) {
            if (off < 8 || b + off + 2 > s.Length) return null;
            s.Position = b + off;
            byte[] c = Bytes(s, 2); if (c.Length < 2) return null;
            int n = (int)U16(c, 0, le);
            if (n <= 0 || n > 1000) return null;
            byte[] all = Bytes(s, n * 12); if (all.Length < n * 12) return null;
            Dictionary<int, byte[]> d = new Dictionary<int, byte[]>();
            for (int i = 0; i < n; i++) {
                byte[] e = new byte[12]; Array.Copy(all, i * 12, e, 0, 12);
                d[(int)U16(e, 0, le)] = e;
            }
            return d;
        }

        static string Ascii(Stream s, long b, byte[] e, bool le) {
            if (U16(e, 2, le) != 2) return null;
            uint n = U32(e, 4, le);
            if (n == 0 || n > 64) return null;
            byte[] v;
            if (n <= 4) { v = new byte[n]; Array.Copy(e, 8, v, 0, (int)n); }
            else { s.Position = b + U32(e, 8, le); v = Bytes(s, (int)n); }
            return Encoding.ASCII.GetString(v).Trim('\0', ' ');
        }

        static readonly string[] Formats = { "yyyy:MM:dd HH:mm:ss", "yyyy:MM:dd HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy:MM:dd HH:mm:ss.fff", "yyyy-MM-ddTHH:mm:ss" };
        public static DateTime? Parse(string t) {
            if (string.IsNullOrEmpty(t) || t.StartsWith("0000")) return null;
            if (t.Length > 19) t = t.Substring(0, 19);
            DateTime d;
            if (DateTime.TryParseExact(t, Formats, CultureInfo.InvariantCulture, DateTimeStyles.None, out d)) return d;
            return null;
        }

        // HEIC/HEIF: the 'meta' box says which item holds the Exif data (iinf) and where it is (iloc).
        static DateTime? HeifDate(Stream s) {
            long pos = 0, len = s.Length;
            for (int guard = 0; guard < 64 && pos + 8 <= len; guard++) {
                s.Position = pos;
                long size = (long)BE(s, 4); string type = Encoding.ASCII.GetString(Bytes(s, 4)); long head = 8;
                if (size == 1) { size = (long)BE(s, 8); head = 16; } else if (size == 0) size = len - pos;
                if (size < head) break;
                if (type == "meta") {
                    DateTime? d = null;
                    try { d = HeifMeta(s, pos + head + 4, pos + size); } catch (Exception) { /* deliberate: no date in this box; the search goes on */ }
                    if (d != null) return d;
                    break;
                }
                pos += size;
            }
            return Hunt(s, 0, Math.Min(len, 8L << 20));
        }

        static DateTime? HeifMeta(Stream s, long start, long end) {
            List<uint> exifIds = new List<uint>();
            Dictionary<uint, long> where = new Dictionary<uint, long>();
            long pos = start;
            while (pos + 8 <= end) {
                s.Position = pos;
                long size = (long)BE(s, 4); string type = Encoding.ASCII.GetString(Bytes(s, 4)); long head = 8;
                if (size == 1) { size = (long)BE(s, 8); head = 16; } else if (size == 0) size = end - pos;
                if (size < head) break;
                long c = pos + head;
                if (type == "iinf") {
                    s.Position = c; int ver = s.ReadByte(); Bytes(s, 3);
                    long count = ver == 0 ? (long)BE(s, 2) : (long)BE(s, 4);
                    long p = s.Position;
                    for (long i = 0; i < count && p + 8 <= pos + size; i++) {
                        s.Position = p;
                        long isz = (long)BE(s, 4); string it = Encoding.ASCII.GetString(Bytes(s, 4));
                        if (isz < 8) break;
                        if (it == "infe") {
                            int iv = s.ReadByte(); Bytes(s, 3);
                            if (iv >= 2) {
                                uint id = iv == 2 ? (uint)BE(s, 2) : (uint)BE(s, 4);
                                BE(s, 2);
                                string itype = Encoding.ASCII.GetString(Bytes(s, 4));
                                if (itype == "Exif") exifIds.Add(id);
                            }
                        }
                        p += isz;
                    }
                } else if (type == "iloc") {
                    s.Position = c; int ver = s.ReadByte(); Bytes(s, 3);
                    int a = s.ReadByte(), b2 = s.ReadByte();
                    int offSize = a >> 4, lenSize = a & 15, baseSize = b2 >> 4, idxSize = (ver == 1 || ver == 2) ? b2 & 15 : 0;
                    long count = ver < 2 ? (long)BE(s, 2) : (long)BE(s, 4);
                    for (long i = 0; i < count; i++) {
                        uint id = ver < 2 ? (uint)BE(s, 2) : (uint)BE(s, 4);
                        int method = 0;
                        if (ver == 1 || ver == 2) method = (int)(BE(s, 2) & 15);
                        BE(s, 2);
                        long baseOff = baseSize > 0 ? (long)BE(s, baseSize) : 0;
                        int extents = (int)BE(s, 2);
                        for (int x = 0; x < extents; x++) {
                            if (idxSize > 0) BE(s, idxSize);
                            long off = offSize > 0 ? (long)BE(s, offSize) : 0;
                            if (lenSize > 0) BE(s, lenSize);
                            if (x == 0 && method == 0 && !where.ContainsKey(id)) where[id] = baseOff + off;
                        }
                    }
                }
                pos += size;
            }
            foreach (uint id in exifIds) {
                long at;
                if (!where.TryGetValue(id, out at) || at + 8 > s.Length) continue;
                s.Position = at;
                long skip = (long)BE(s, 4);
                DateTime? d = Tiff(s, at + 4 + skip);
                if (d == null) d = Hunt(s, at, Math.Min(s.Length, at + 256));
                if (d != null) return d;
            }
            return null;
        }

        // Looks for "Exif\0\0" followed by a TIFF header in part of a file.
        static DateTime? Hunt(Stream s, long from, long to) {
            if (to <= from) return null;
            s.Position = from;
            byte[] b = Bytes(s, (int)Math.Min(to - from, 16L << 20));
            for (int i = 0; i + 10 < b.Length; i++) {
                if (b[i] == 'E' && b[i + 1] == 'x' && b[i + 2] == 'i' && b[i + 3] == 'f' && b[i + 4] == 0 && b[i + 5] == 0 &&
                    ((b[i + 6] == 'I' && b[i + 7] == 'I') || (b[i + 6] == 'M' && b[i + 7] == 'M'))) {
                    DateTime? d = Tiff(s, from + i + 6);
                    if (d != null) return d;
                }
            }
            return null;
        }

        // MP4/MOV: the creation time in the movie header (moov/mvhd), seconds since 1904 in UTC.
        static DateTime? Movie(Stream s) {
            long pos = 0, len = s.Length;
            for (int guard = 0; guard < 256 && pos + 8 <= len; guard++) {
                s.Position = pos;
                long size = (long)BE(s, 4); string type = Encoding.ASCII.GetString(Bytes(s, 4)); long head = 8;
                if (size == 1) { size = (long)BE(s, 8); head = 16; } else if (size == 0) size = len - pos;
                if (size < head) break;
                if (type == "moov") {
                    long p = pos + head, end = pos + size;
                    while (p + 8 <= end) {
                        s.Position = p;
                        long sz = (long)BE(s, 4); string t = Encoding.ASCII.GetString(Bytes(s, 4));
                        if (sz < 8) break;
                        if (t == "mvhd") {
                            int ver = s.ReadByte(); Bytes(s, 3);
                            ulong secs = ver == 1 ? BE(s, 8) : BE(s, 4);
                            if (secs == 0) return null;
                            return new DateTime(1904, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(secs).ToLocalTime();
                        }
                        p += sz;
                    }
                    return null;
                }
                pos += size;
            }
            return null;
        }
    }

    // ---------------------------------------------------------------------------------------------
    // The Windows shell, as File Explorer sees it: phones (Windows Portable Devices), their folders
    // and files, reading a file off the phone, and thumbnails. No extra drivers or apps needed.
    // ---------------------------------------------------------------------------------------------
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    public struct PropKey {
        public Guid Fmt; public uint Pid;
        public PropKey(string g, uint p) { Fmt = new Guid(g); Pid = p; }
    }

    [ComImport, Guid("7e9fb0d3-919f-4307-ab2e-9b1860310c93"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellItem2 {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IntPtr ppsi);
        void GetDisplayName(uint sigdn, [MarshalAs(UnmanagedType.LPWStr)] out string name);
        void GetAttributes(uint mask, out uint attribs);
        void Compare(IntPtr psi, uint hint, out int order);
        void GetPropertyStore(int flags, ref Guid riid, out IntPtr ppv);
        void GetPropertyStoreWithCreateObject(int flags, IntPtr punk, ref Guid riid, out IntPtr ppv);
        void GetPropertyStoreForKeys(IntPtr keys, uint count, int flags, ref Guid riid, out IntPtr ppv);
        void GetPropertyDescriptionList(ref PropKey key, ref Guid riid, out IntPtr ppv);
        void Update(IntPtr pbc);
        void GetProperty(ref PropKey key, IntPtr pv);
        void GetCLSID(ref PropKey key, out Guid clsid);
        [PreserveSig] int GetFileTime(ref PropKey key, out ComTypes.FILETIME ft);
        [PreserveSig] int GetInt32(ref PropKey key, out int v);
        [PreserveSig] int GetString(ref PropKey key, [MarshalAs(UnmanagedType.LPWStr)] out string v);
        [PreserveSig] int GetUInt32(ref PropKey key, out uint v);
        [PreserveSig] int GetUInt64(ref PropKey key, out ulong v);
        [PreserveSig] int GetBool(ref PropKey key, out int v);
    }

    [ComImport, Guid("70629033-e363-4a28-a567-0db78006e6d7"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IEnumShellItems {
        [PreserveSig] int Next(uint celt, [MarshalAs(UnmanagedType.IUnknown)] out object item, out uint fetched);
        void Skip(uint celt);
        void Reset();
        void Clone(out IntPtr e);
    }

    [StructLayout(LayoutKind.Sequential)] struct SIZE { public int cx, cy; }

    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellItemImageFactory { [PreserveSig] int GetImage(SIZE size, int flags, out IntPtr hbm); }

    [ComImport, Guid("947aab5f-0a5c-4c13-b4d6-4bf7836fc9f8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IFileOperation {
        void Advise(IntPtr sink, out uint cookie);
        void Unadvise(uint cookie);
        void SetOperationFlags(uint flags);
        void SetProgressMessage([MarshalAs(UnmanagedType.LPWStr)] string msg);
        void SetProgressDialog(IntPtr dlg);
        void SetProperties(IntPtr props);
        void SetOwnerWindow(IntPtr hwnd);
        void ApplyPropertiesToItem(IntPtr item);
        void ApplyPropertiesToItems(IntPtr items);
        void RenameItem(IntPtr item, [MarshalAs(UnmanagedType.LPWStr)] string name, IntPtr sink);
        void RenameItems(IntPtr items, [MarshalAs(UnmanagedType.LPWStr)] string name);
        void MoveItem(IntPtr item, IntPtr dest, [MarshalAs(UnmanagedType.LPWStr)] string name, IntPtr sink);
        void MoveItems(IntPtr items, IntPtr dest);
        void CopyItem(IntPtr item, IntPtr dest, [MarshalAs(UnmanagedType.LPWStr)] string name, IntPtr sink);
        void CopyItems(IntPtr items, IntPtr dest);
        void DeleteItem(IntPtr item, IntPtr sink);
        void DeleteItems(IntPtr items);
        void NewItem(IntPtr dest, uint attr, [MarshalAs(UnmanagedType.LPWStr)] string name, [MarshalAs(UnmanagedType.LPWStr)] string template, IntPtr sink);
        void PerformOperations();
        [return: MarshalAs(UnmanagedType.Bool)] bool GetAnyOperationsAborted();
    }
    [ComImport, Guid("3ad05575-8857-4850-9277-11b85bdb8e09")] class FileOperationCom { }

    public static class Shell {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHCreateItemFromParsingName(string path, IntPtr pbc, ref Guid riid, out IntPtr ppv);
        [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr h);
        [DllImport("gdi32.dll")] static extern int GetObject(IntPtr h, int size, ref BITMAP bm);
        [DllImport("gdi32.dll")] static extern int GetDIBits(IntPtr hdc, IntPtr hbm, uint start, uint lines, byte[] bits, ref BITMAPINFOHEADER bi, uint usage);
        [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr hdc);
        [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr hdc);
        [StructLayout(LayoutKind.Sequential)] struct BITMAP { public int bmType, bmWidth, bmHeight, bmWidthBytes; public ushort bmPlanes, bmBitsPixel; public IntPtr bmBits; }
        [StructLayout(LayoutKind.Sequential)] struct BITMAPINFOHEADER {
            public uint biSize; public int biWidth, biHeight; public ushort biPlanes, biBitCount;
            public uint biCompression, biSizeImage; public int biXPelsPerMeter, biYPelsPerMeter; public uint biClrUsed, biClrImportant;
        }

        public const string ThisPC = "::{20D04FE0-3AEA-1069-A2D8-08002B30309D}";
        static readonly Guid IID_IShellItem2 = new Guid("7e9fb0d3-919f-4307-ab2e-9b1860310c93");
        static readonly Guid IID_ImageFactory = new Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b");
        static readonly Guid BHID_EnumItems = new Guid("94f60519-2850-4924-aa5a-d15e84868039");
        static readonly Guid IID_IEnumShellItems = new Guid("70629033-e363-4a28-a567-0db78006e6d7");
        static readonly Guid BHID_Stream = new Guid("1CEBB3AB-7C10-499a-A417-92CA16C4CB83");
        static readonly Guid IID_IStream = new Guid("0000000c-0000-0000-C000-000000000046");
        static PropKey FileName = new PropKey("41CF5AE0-F75A-4806-BD87-59C7D9248EB9", 100);
        static PropKey SizeKey = new PropKey("B725F130-47EF-101A-A5F1-02608C9EEBAC", 12);
        static PropKey Modified = new PropKey("B725F130-47EF-101A-A5F1-02608C9EEBAC", 14);
        static PropKey Created = new PropKey("B725F130-47EF-101A-A5F1-02608C9EEBAC", 15);
        static PropKey DateTaken = new PropKey("14B81DA1-0135-4D31-96D9-6CBFC9671A99", 36867);
        static PropKey Encoded = new PropKey("2E4B640D-5019-46D8-8881-55414CC5CAA0", 100);
        static PropKey Orientation = new PropKey("14B81DA1-0135-4D31-96D9-6CBFC9671A99", 274);
        const uint SFGAO_FOLDER = 0x20000000, SFGAO_STREAM = 0x00400000;

        [DllImport("shell32.dll")] static extern int SHGetIDListFromObject([MarshalAs(UnmanagedType.IUnknown)] object punk, out IntPtr ppidl);
        [DllImport("shell32.dll")] static extern int SHCreateItemFromIDList(IntPtr pidl, ref Guid riid, out IntPtr ppv);
        [DllImport("shell32.dll")] static extern uint ILGetSize(IntPtr pidl);
        [DllImport("ole32.dll")] static extern void CoTaskMemFree(IntPtr p);
        const string IdPrefix = "id:";

        // Phone files (an iPhone at least) can't be found again from their parsing name, so a phone item is
        // kept as its shell ID list instead ("id:" + base 64), which opens again on any thread.
        static string IdOf(IShellItem2 i) {
            IntPtr p;
            try { if (SHGetIDListFromObject(i, out p) != 0 || p == IntPtr.Zero) return null; } catch (Exception) { return null; }
            try { int n = (int)ILGetSize(p); byte[] b = new byte[n]; Marshal.Copy(p, b, 0, n); return IdPrefix + Convert.ToBase64String(b); }
            finally { CoTaskMemFree(p); }
        }

        static object Create(string path, Guid iid) {
            IntPtr p;
            int hr;
            if (path.StartsWith(IdPrefix, StringComparison.Ordinal)) {
                byte[] b;
                try { b = Convert.FromBase64String(path.Substring(IdPrefix.Length)); } catch (FormatException) { return null; }
                IntPtr pidl = Marshal.AllocCoTaskMem(b.Length);
                try { Marshal.Copy(b, 0, pidl, b.Length); hr = SHCreateItemFromIDList(pidl, ref iid, out p); }
                finally { Marshal.FreeCoTaskMem(pidl); }
            } else hr = SHCreateItemFromParsingName(path, IntPtr.Zero, ref iid, out p);
            if (hr != 0 || p == IntPtr.Zero) return null;
            try { return Marshal.GetObjectForIUnknown(p); } finally { Marshal.Release(p); }
        }
        static IShellItem2 Item(string path) { return Create(path, IID_IShellItem2) as IShellItem2; }

        // The last folder that couldn't be listed (a locked phone, one unplugged mid-read): the window
        // writes it to the log after a search or a read (TakeError), as the background thread can't.
        static string lastError;
        public static string TakeError() { return System.Threading.Interlocked.Exchange(ref lastError, null); }

        static List<IShellItem2> Children(IShellItem2 parent) {
            List<IShellItem2> list = new List<IShellItem2>();
            IntPtr p = IntPtr.Zero;
            try {
                Guid bh = BHID_EnumItems, iid = IID_IEnumShellItems;
                parent.BindToHandler(IntPtr.Zero, ref bh, ref iid, out p);
                IEnumShellItems e = (IEnumShellItems)Marshal.GetObjectForIUnknown(p);
                object o; uint got;
                while (e.Next(1, out o, out got) == 0 && got == 1) { IShellItem2 c = o as IShellItem2; if (c != null) list.Add(c); }
                Marshal.ReleaseComObject(e);
            } catch (Exception ex) {
                lastError = "Couldn't list the folder " + (Sigdn(parent, 0) ?? "?") + ": " + ex.Message;   // (the folder counts as empty)
            } finally { if (p != IntPtr.Zero) Marshal.Release(p); }
            return list;
        }

        static string Sigdn(IShellItem2 i, uint s) { try { string n; i.GetDisplayName(s, out n); return n; } catch (Exception) { return null; } }
        static string Display(IShellItem2 i) { return Sigdn(i, 0); }
        static string Parsing(IShellItem2 i) { return Sigdn(i, 0x80028000); }

        // A file's name with its extension. Phones don't always give it the same way, so try a few.
        static string NameOf(IShellItem2 i) {
            List<string> tries = new List<string>();
            try { string n; if (i.GetString(ref FileName, out n) == 0) tries.Add(n); } catch (Exception) { /* deliberate: the next ways of asking for the name are tried */ }
            tries.Add(Sigdn(i, 0x80031001));   // SIGDN_PARENTRELATIVEEDITING
            tries.Add(Sigdn(i, 0x8007c001));   // SIGDN_PARENTRELATIVEFORADDRESSBAR
            tries.Add(Sigdn(i, 0));            // SIGDN_NORMALDISPLAY
            foreach (string t in tries) { if (!string.IsNullOrEmpty(t) && Library.IsMedia(t)) return t; }
            foreach (string t in tries) { if (!string.IsNullOrEmpty(t)) return t; }
            return "";
        }

        static bool IsFolder(IShellItem2 i) {
            try { uint a; i.GetAttributes(SFGAO_FOLDER | SFGAO_STREAM, out a); return (a & SFGAO_FOLDER) != 0 && (a & SFGAO_STREAM) == 0; }
            catch (Exception) { return false; }
        }

        static DateTime? Date(IShellItem2 i, PropKey k) {
            try {
                ComTypes.FILETIME ft;
                if (i.GetFileTime(ref k, out ft) != 0) return null;
                long t = ((long)(uint)ft.dwHighDateTime << 32) | (uint)ft.dwLowDateTime;
                if (t <= 0) return null;
                return DateReader.Plausible(DateTime.FromFileTimeUtc(t).ToLocalTime());
            } catch (Exception) { return null; }
        }

        // Phones and cameras plugged in by USB (they show under This PC with a \\?\ device path), and
        // memory cards (removable drives with a DCIM folder).
        public static List<Source> FindDevices() {
            List<Source> list = new List<Source>();
            IShellItem2 pc = Item(ThisPC);
            if (pc != null) {
                foreach (IShellItem2 c in Children(pc)) {
                    string parse = Parsing(c);
                    if (parse == null || parse.IndexOf("\\\\?\\", StringComparison.Ordinal) < 0) continue;
                    string name = Display(c) ?? "Phone";
                    Source s = new Source(); s.Kind = "Phone"; s.Name = name; s.Path = parse; s.Label = name;
                    list.Add(s);
                }
            }
            foreach (DriveInfo d in DriveInfo.GetDrives()) {
                try {
                    if (d.DriveType != DriveType.Removable || !d.IsReady) continue;
                    string dcim = System.IO.Path.Combine(d.RootDirectory.FullName, "DCIM");
                    if (!Directory.Exists(dcim)) continue;
                    string letter = d.Name.TrimEnd('\\');
                    Source s = new Source(); s.Kind = "Card"; s.Path = dcim;
                    s.Name = string.IsNullOrEmpty(d.VolumeLabel) ? "Memory card (" + letter + ")" : d.VolumeLabel + " (" + letter + ")";
                    s.Label = "Memory card: " + s.Name;
                    list.Add(s);
                } catch (Exception) { /* deliberate: a drive that cannot be asked is not offered */ }
            }
            return list;
        }

        // Every photo and video on a phone (its DCIM camera folders and Pictures\Screenshots, or the whole storage when there's no DCIM), or, with
        // phone false, under any shell folder.
        public static List<MediaItem> Scan(string root, bool phone, Job job) {
            List<MediaItem> items = new List<MediaItem>();
            IShellItem2 r = Item(root);
            if (r == null) throw new IOException("It isn't there any more. Is it still plugged in?");
            List<IShellItem2> starts = new List<IShellItem2>();
            if (phone) {
                foreach (IShellItem2 storage in Children(r)) {
                    if (!IsFolder(storage)) continue;
                    job.Storages++;
                    List<IShellItem2> kids = Children(storage);
                    if (kids.Count == 0) { job.EmptyStorages++; continue; }
                    bool hasDcim = false;
                    foreach (IShellItem2 k in kids) {
                        string n = NameOf(k);
                        if (string.Equals(n, "DCIM", StringComparison.OrdinalIgnoreCase)) { starts.Add(k); hasDcim = true; }
                        else if (string.Equals(n, "Pictures", StringComparison.OrdinalIgnoreCase)) {
                            foreach (IShellItem2 p in Children(k)) { if (string.Equals(NameOf(p), "Screenshots", StringComparison.OrdinalIgnoreCase)) starts.Add(p); }
                        }
                    }
                    // Newer iPhones (with Apple Devices) show their photos in month folders such as 202509_a
                    // straight under Internal Storage, with no DCIM folder: then the whole storage is the camera roll.
                    if (!hasDcim) starts.Add(storage);
                }
            } else starts.Add(r);
            job.StartFolders = starts.Count;
            Stack<IShellItem2> todo = new Stack<IShellItem2>(starts);
            while (todo.Count > 0) {
                if (job.Cancelled) break;
                IShellItem2 dir = todo.Pop();
                foreach (IShellItem2 c in Children(dir)) {
                    if (job.Cancelled) break;
                    string name = NameOf(c);
                    if (IsFolder(c) && !Library.IsMedia(name)) { if (!name.StartsWith(".")) todo.Push(c); continue; }
                    if (!Library.IsMedia(name)) continue;
                    MediaItem m = new MediaItem();
                    m.Name = Library.SafeName(name); m.Path = IdOf(c) ?? Parsing(c); m.OnPhone = true; m.IsVideo = Library.IsVideo(name);
                    ulong size = 0;
                    try { if (c.GetUInt64(ref SizeKey, out size) != 0) size = 0; } catch (Exception) { /* deliberate: the phone did not give a size */ }
                    m.Size = (long)size;
                    uint turn = 0;
                    try { if (c.GetUInt32(ref Orientation, out turn) == 0) m.Turn = (int)turn; } catch (Exception) { /* deliberate: the phone did not say which way up */ }
                    DateTime? mod = Date(c, Modified), made = Date(c, Created), taken = Date(c, DateTaken);
                    if (taken == null) taken = Date(c, Encoded);
                    DateTime? early = mod;
                    if (made != null && (early == null || made < early)) early = made;
                    m.FileDate = mod ?? made ?? DateTime.Now;
                    m.Taken = taken ?? early ?? DateTime.Now;
                    items.Add(m);
                    job.Found++;
                }
            }
            return items;
        }

        // Copies one file off the phone, by reading it as a stream; if the phone won't give a stream, Windows
        // copies it instead (the same way File Explorer would). A file is always read to its end, even after
        // Cancel: an iPhone that's left part-way through a file hands out the wrong file's contents afterwards.
        public static void Copy(string parsing, string dest, ImportJob job) {
            IShellItem2 it = Item(parsing);
            if (it == null) throw new IOException("It can't be found on the phone any more. Is the phone still plugged in and unlocked?");
            IntPtr p = IntPtr.Zero;
            try { Guid bh = BHID_Stream, iid = IID_IStream; it.BindToHandler(IntPtr.Zero, ref bh, ref iid, out p); }
            catch (Exception) { p = IntPtr.Zero; }
            if (p == IntPtr.Zero) { CopyByWindows(it, dest); return; }
            ComTypes.IStream st = (ComTypes.IStream)Marshal.GetObjectForIUnknown(p);
            Marshal.Release(p);
            byte[] buf = new byte[1 << 20];
            IntPtr read = Marshal.AllocCoTaskMem(4);
            try {
                using (FileStream fs = new FileStream(dest, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16)) {
                    while (true) {
                        Marshal.WriteInt32(read, 0);
                        st.Read(buf, buf.Length, read);
                        int n = Marshal.ReadInt32(read);
                        if (n <= 0) break;
                        fs.Write(buf, 0, n);
                        job.AddBytes(n);
                    }
                }
            } finally { Marshal.FreeCoTaskMem(read); Marshal.ReleaseComObject(st); }
        }

        // A whole file off the phone, in memory (read to its end: see Copy), or null.
        public static MemoryStream ReadAll(string path) {
            IShellItem2 it = Item(path);
            if (it == null) return null;
            IntPtr p = IntPtr.Zero;
            try { Guid bh = BHID_Stream, iid = IID_IStream; it.BindToHandler(IntPtr.Zero, ref bh, ref iid, out p); }
            catch (Exception) { return null; }
            if (p == IntPtr.Zero) return null;
            ComTypes.IStream st = (ComTypes.IStream)Marshal.GetObjectForIUnknown(p);
            Marshal.Release(p);
            MemoryStream ms = new MemoryStream();
            byte[] buf = new byte[1 << 20];
            IntPtr read = Marshal.AllocCoTaskMem(4);
            try {
                while (true) {
                    Marshal.WriteInt32(read, 0);
                    st.Read(buf, buf.Length, read);
                    int n = Marshal.ReadInt32(read);
                    if (n <= 0) break;
                    ms.Write(buf, 0, n);
                }
            } finally { Marshal.FreeCoTaskMem(read); Marshal.ReleaseComObject(st); }
            ms.Position = 0;
            return ms;
        }
        static void CopyByWindows(IShellItem2 it, string dest) {
            string dir = System.IO.Path.GetDirectoryName(dest);
            string tmp = System.IO.Path.Combine(dir, Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(tmp);
            try {
                IShellItem2 folder = Item(tmp);
                if (folder == null) throw new IOException("Couldn't open " + tmp);
                IFileOperation op = (IFileOperation)new FileOperationCom();
                IntPtr a = Marshal.GetComInterfaceForObject(it, typeof(IShellItem2));
                IntPtr b = Marshal.GetComInterfaceForObject(folder, typeof(IShellItem2));
                try {
                    op.SetOperationFlags(0x0614);   // no windows, no questions, no error boxes
                    op.CopyItem(a, b, "copy.bin", IntPtr.Zero);
                    op.PerformOperations();
                } finally { Marshal.Release(a); Marshal.Release(b); Marshal.ReleaseComObject(op); }
                string got = System.IO.Path.Combine(tmp, "copy.bin");
                if (!File.Exists(got)) throw new IOException("Windows couldn't copy it off the phone.");
                if (File.Exists(dest)) File.Delete(dest);
                File.Move(got, dest);
            } finally { try { Directory.Delete(tmp, true); } catch (Exception) { /* best effort: the temp folder may already be gone */ } }
        }

        // A thumbnail from Windows (the same ones File Explorer shows), for a file or a phone item.
        public static BitmapSource Thumb(string path, int size) {
            object o = Create(path, IID_ImageFactory);
            IShellItemImageFactory f = o as IShellItemImageFactory;
            if (f == null) return null;
            IntPtr hbm = IntPtr.Zero;
            try {
                SIZE sz; sz.cx = size; sz.cy = size;
                if (f.GetImage(sz, 8, out hbm) != 0 || hbm == IntPtr.Zero) return null;
                BITMAP bm = new BITMAP();
                if (GetObject(hbm, Marshal.SizeOf(typeof(BITMAP)), ref bm) == 0) return null;
                int w = bm.bmWidth, h = bm.bmHeight;
                if (w <= 0 || h <= 0) return null;
                BITMAPINFOHEADER bi = new BITMAPINFOHEADER();
                bi.biSize = (uint)Marshal.SizeOf(typeof(BITMAPINFOHEADER)); bi.biWidth = w; bi.biHeight = -h; bi.biPlanes = 1; bi.biBitCount = 32;
                byte[] bits = new byte[w * h * 4];
                IntPtr dc = CreateCompatibleDC(IntPtr.Zero);
                try { if (GetDIBits(dc, hbm, 0, (uint)h, bits, ref bi, 0) == 0) return null; } finally { DeleteDC(dc); }
                bool alpha = false;
                for (int i = 3; i < bits.Length; i += 4) { if (bits[i] != 0) { alpha = true; break; } }
                BitmapSource src = BitmapSource.Create(w, h, 96, 96, alpha ? PixelFormats.Pbgra32 : PixelFormats.Bgr32, null, bits, w * 4);
                src.Freeze();
                return src;
            } catch (Exception) {
                return null;
            } finally {
                if (hbm != IntPtr.Zero) DeleteObject(hbm);
                Marshal.ReleaseComObject(o);
            }
        }
    }

    public static class Scanner {
        // Every photo and video in a folder and the folders inside it, with the date read from inside each one.
        public static List<MediaItem> Folder(string root, Job job) {
            List<MediaItem> items = new List<MediaItem>();
            if (!Directory.Exists(root)) throw new IOException("The folder " + root + " can't be found. Is the card or drive still plugged in?");
            foreach (string f in Files(root, job)) {
                if (job.Cancelled) break;
                if (!Library.IsMedia(f)) continue;
                try {
                    FileInfo fi = new FileInfo(f);
                    MediaItem m = new MediaItem();
                    m.Name = fi.Name; m.Path = fi.FullName; m.Size = fi.Length; m.IsVideo = Library.IsVideo(f);
                    m.FileDate = fi.LastWriteTime;
                    m.Taken = DateReader.Read(f) ?? fi.LastWriteTime;
                    items.Add(m);
                    job.Found++;
                } catch (Exception) { /* deliberate: a file that cannot be read is left out */ }
            }
            return items;
        }

        // What's already in Save into: name and size of every photo and video there, and where each is.
        public static Dictionary<string, List<string>> Existing(string root, Job job) {
            Dictionary<string, List<string>> map = new Dictionary<string, List<string>>(StringComparer.Ordinal);
            if (string.IsNullOrEmpty(root) || !Directory.Exists(root)) return map;
            foreach (string f in Files(root, job)) {
                if (job != null && job.Cancelled) break;
                if (!Library.IsMedia(f)) continue;
                try {
                    FileInfo fi = new FileInfo(f);
                    string k = fi.Name.ToLowerInvariant() + "|" + fi.Length;
                    List<string> l;
                    if (!map.TryGetValue(k, out l)) { l = new List<string>(); map[k] = l; }
                    l.Add(fi.FullName);
                    if (job != null) job.Have++;
                } catch (Exception) { /* deliberate: a file that cannot be read is left out */ }
            }
            return map;
        }

        public static IEnumerable<string> Files(string root, Job job) {
            Stack<string> todo = new Stack<string>();
            todo.Push(root);
            while (todo.Count > 0) {
                if (job != null && job.Cancelled) yield break;
                string d = todo.Pop();
                string[] files = new string[0], dirs = new string[0];
                try { files = Directory.GetFiles(d); } catch (Exception) { /* deliberate: a folder we may not open is skipped */ }
                try { dirs = Directory.GetDirectories(d); } catch (Exception) { /* deliberate: a folder we may not open is skipped */ }
                foreach (string f in files) yield return f;
                foreach (string s in dirs) {
                    try {
                        if (string.Equals(System.IO.Path.GetFileName(s), ImportJob.TempName, StringComparison.OrdinalIgnoreCase)) continue;
                        FileAttributes a = File.GetAttributes(s);
                        if ((a & FileAttributes.System) != 0 && (a & FileAttributes.Hidden) != 0) continue;   // such as $RECYCLE.BIN
                        if ((a & FileAttributes.ReparsePoint) != 0) continue;                                 // links that could loop
                    } catch (Exception) { continue; }
                    todo.Push(s);
                }
            }
        }
    }

    // A background job: finding phones, reading a phone or folder, or reading what's already in Save into.
    public class Job {
        public volatile bool Done, Cancelled;
        public string Error;
        public volatile int Found, Have;
        public volatile string Phase = "";
        public int Storages, EmptyStorages, StartFolders;
        public string Kind, Root, SaveInto;
        public List<MediaItem> Items;
        public List<Source> Sources;
        public Dictionary<string, List<string>> Existing;
        public bool AppleConnected, AppleDriver;

        void Go(ThreadStart work) {
            Thread t = new Thread(delegate () {
                try { work(); } catch (Exception e) { Error = e.Message; }
                Done = true;
            });
            t.SetApartmentState(ApartmentState.STA);   // the shell wants it
            t.IsBackground = true;
            t.Start();
        }

        public static Job Devices() {
            Job j = new Job();
            j.Go(delegate () {
                j.Sources = Shell.FindDevices();
                // An iPhone or iPad plugged in (Apple's USB id 05AC, product 12xx), and whether Apple's
                // phone driver is on this PC (it comes with Apple Devices or iTunes, or Windows Update).
                try {
                    using (System.Management.ManagementObjectSearcher q = new System.Management.ManagementObjectSearcher(
                        "SELECT DeviceID FROM Win32_PnPEntity WHERE DeviceID LIKE 'USB\\\\VID_05AC&PID_12%'")) {
                        foreach (System.Management.ManagementBaseObject o in q.Get()) { j.AppleConnected = true; o.Dispose(); }
                    }
                } catch (Exception) { /* deliberate: no Windows device list, so the drivers are checked below */ }
                foreach (string svc in new string[] { "USBAAPL64", "USBAAPL", "Apple Mobile Device Service" }) {
                    try { using (Microsoft.Win32.RegistryKey k = Microsoft.Win32.Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\" + svc)) { if (k != null) j.AppleDriver = true; } } catch (Exception) { /* deliberate: probing for the Apple driver */ }
                }
                // An iPhone that shows up as a phone already has a working driver (Apple Devices from the
                // Microsoft Store doesn't add the old driver services above).
                foreach (Source s in j.Sources) {
                    if (s.Path != null && s.Path.IndexOf("vid_05ac", StringComparison.OrdinalIgnoreCase) >= 0) j.AppleDriver = true;
                }
            });
            return j;
        }

        // kind: Phone (a phone's camera folders), Shell (any shell folder, for tests), or Card/Folder (a folder on disk).
        public static Job Scan(string kind, string root, string saveInto) {
            Job j = new Job();
            j.Kind = kind; j.Root = root; j.SaveInto = saveInto;
            j.Go(delegate () {
                j.Phase = "source";
                if (kind == "Phone") j.Items = Shell.Scan(root, true, j);
                else if (kind == "Shell") j.Items = Shell.Scan(root, false, j);
                else j.Items = Scanner.Folder(root, j);
                j.Phase = "have";
                j.Existing = Scanner.Existing(saveInto, j);
            });
            return j;
        }

        public static Job ReadHave(string saveInto) {
            Job j = new Job();
            j.SaveInto = saveInto;
            j.Go(delegate () { j.Phase = "have"; j.Existing = Scanner.Existing(saveInto, j); });
            return j;
        }
    }

    // The import: copies the ticked photos and videos into Save into, one folder per day, never over a
    // file that's already there, and skipping what it already has.
    public class ImportJob {
        public const string TempName = ".photo-importer-temp";
        public volatile bool Done, Cancelled;
        public string Error;
        public volatile int Index, Copied, Skipped, Failed;
        public int Total;
        public long TotalBytes;
        private long bytes;
        public long Bytes { get { return Interlocked.Read(ref bytes); } }
        public volatile string Current = "";
        public List<MediaItem> Finished = new List<MediaItem>();
        public List<string> Keys = new List<string>();
        public List<string> Folders = new List<string>();
        public List<string> Problems = new List<string>();
        public string FirstFile;
        public string TempDir;

        public void AddBytes(long n) { Interlocked.Add(ref bytes, n); }
        public void Cancel() { Cancelled = true; }

        public void Start(List<MediaItem> items, string root, string style, bool checkContents, Dictionary<string, List<string>> have) {
            Total = items.Count;
            foreach (MediaItem m in items) TotalBytes += m.Size;
            Thread t = new Thread(delegate () {
                try { Run(items, root, style, checkContents, have); } catch (Exception e) { Error = e.Message; }
                Done = true;
            });
            t.SetApartmentState(ApartmentState.STA);
            t.IsBackground = true;
            t.Start();
        }

        void Run(List<MediaItem> items, string root, string style, bool checkContents, Dictionary<string, List<string>> have) {
            Directory.CreateDirectory(root);
            TempDir = System.IO.Path.Combine(root, TempName);
            Directory.CreateDirectory(TempDir);
            try { File.SetAttributes(TempDir, FileAttributes.Directory | FileAttributes.Hidden); } catch (Exception) { /* best effort: the temp folder just stays visible */ }
            int failedInARow = 0;
            try {
                foreach (MediaItem m in items) {
                    if (Cancelled) break;
                    Index++;
                    Current = m.Name;
                    string key = m.Key;
                    List<string> already;
                    bool known = have.TryGetValue(key, out already);
                    if (known && !checkContents) { Skipped++; AddBytes(m.Size); Finish(m, key); continue; }
                    string temp = System.IO.Path.Combine(TempDir, Guid.NewGuid().ToString("N") + ".part");
                    try {
                        long before = Bytes;
                        if (m.OnPhone) Shell.Copy(m.Path, temp, this);
                        else CopyFile(m.Path, temp);
                        long got = new FileInfo(temp).Length;
                        if (m.Size <= 0) {
                            // The phone didn't say how big it was: now it's known, check again for one already there.
                            m.Size = got; key = m.Key;
                            known = have.TryGetValue(key, out already);
                            if (known && !checkContents) { File.Delete(temp); Skipped++; Finish(m, key); failedInARow = 0; continue; }
                        }
                        if (m.Size > 0 && got != m.Size) throw new IOException(got < m.Size ? "Only part of it was copied (" + Library.SizeText(got) + " of " + Library.SizeText(m.Size) + ")." : "The phone sent a file of the wrong size (" + Library.SizeText(got) + ", not " + Library.SizeText(m.Size) + "), so it wasn't kept. Unplug the phone, plug it in again and import again.");
                        if (Bytes == before) AddBytes(got);
                        if (known && checkContents && SameAsAny(temp, already)) { File.Delete(temp); Skipped++; Finish(m, key); failedInARow = 0; continue; }
                        DateTime when = DateReader.Read(temp) ?? m.Taken;
                        if (!m.OnPhone) { DateTime? d = DateReader.Read(m.Path); if (d != null) when = d.Value; }
                        string folder = System.IO.Path.Combine(root, Library.FolderFor(when, style));
                        Directory.CreateDirectory(folder);
                        string dest = System.IO.Path.Combine(folder, Library.SafeName(m.Name));
                        if (File.Exists(dest)) {
                            FileInfo fi = new FileInfo(dest);
                            if (fi.Length == got && (!checkContents || Hash(dest) == Hash(temp))) { File.Delete(temp); Skipped++; Finish(m, key); failedInARow = 0; continue; }
                            dest = Unique(dest);
                        }
                        File.Move(temp, dest);
                        try {
                            if (m.OnPhone) { File.SetLastWriteTime(dest, m.FileDate); File.SetCreationTime(dest, m.FileDate); }
                            else File.SetLastWriteTime(dest, File.GetLastWriteTime(m.Path));
                        } catch (Exception) { /* best effort: the copy is fine, only its date is left as now */ }
                        Copied++;
                        if (FirstFile == null) FirstFile = dest;
                        lock (Folders) { if (!Folders.Contains(folder)) Folders.Add(folder); }
                        List<string> l;
                        if (!have.TryGetValue(key, out l)) { l = new List<string>(); have[key] = l; }
                        l.Add(dest);
                        Finish(m, key);
                        failedInARow = 0;
                    } catch (OperationCanceledException) {
                        TryDelete(temp);
                        break;
                    } catch (Exception e) {
                        TryDelete(temp);
                        if (Cancelled) break;
                        Failed++;
                        lock (Problems) Problems.Add(m.Name + ": " + e.Message);
                        if ((e.HResult & 0xFFFF) == 0x70 || (e.HResult & 0xFFFF) == 0x27) { Error = "The drive Save into is on is full."; break; }
                        if (m.OnPhone && ++failedInARow >= 5) { Error = "The phone stopped answering. Is it still plugged in and unlocked?"; break; }
                    }
                }
            } finally {
                try { if (Directory.Exists(TempDir) && Directory.GetFileSystemEntries(TempDir).Length == 0) Directory.Delete(TempDir); } catch (Exception) { /* best effort: the temp folder may be in use */ }
                Current = "";
            }
        }

        void Finish(MediaItem m, string key) { lock (Finished) { Finished.Add(m); Keys.Add(key); } }

        void CopyFile(string from, string to) {
            byte[] buf = new byte[1 << 20];
            using (FileStream a = new FileStream(from, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 1 << 16))
            using (FileStream b = new FileStream(to, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16)) {
                int n;
                while ((n = a.Read(buf, 0, buf.Length)) > 0) {
                    if (Cancelled) throw new OperationCanceledException();
                    b.Write(buf, 0, n);
                    AddBytes(n);
                }
            }
        }

        static bool SameAsAny(string file, List<string> others) {
            string h = Hash(file);
            foreach (string o in others) { try { if (File.Exists(o) && Hash(o) == h) return true; } catch (Exception) { /* deliberate: a file that cannot be read is not a match */ } }
            return false;
        }

        public static string Hash(string file) {
            using (SHA256 sha = SHA256.Create())
            using (FileStream fs = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 1 << 16)) {
                return BitConverter.ToString(sha.ComputeHash(fs));
            }
        }

        public static string Unique(string path) {
            string dir = System.IO.Path.GetDirectoryName(path), stem = System.IO.Path.GetFileNameWithoutExtension(path), ext = System.IO.Path.GetExtension(path);
            for (int i = 2; ; i++) {
                string p = System.IO.Path.Combine(dir, stem + " (" + i + ")" + ext);
                if (!File.Exists(p)) return p;
            }
        }

        static void TryDelete(string f) { try { if (File.Exists(f)) File.Delete(f); } catch (Exception) { /* best effort: the file may already be gone */ } }
    }

    // Thumbnails for the day on show, made one at a time on a thread of their own.
    public class ThumbJob {
        readonly Queue<MediaItem> queue = new Queue<MediaItem>();
        readonly AutoResetEvent wake = new AutoResetEvent(false);
        public int Size = 200;
        public volatile int Made;

        public ThumbJob() {
            Thread t = new Thread(Loop);
            t.SetApartmentState(ApartmentState.STA);
            t.IsBackground = true;
            t.Priority = ThreadPriority.BelowNormal;
            t.Start();
        }

        public void Show(IList<MediaItem> items) {
            lock (queue) { queue.Clear(); foreach (MediaItem m in items) if (m.Thumb == null) queue.Enqueue(m); }
            wake.Set();
        }
        public void Clear() { lock (queue) queue.Clear(); }

        // Phones don't say which way up a photo is, so read it from the start of the file (JPEG and HEIC).
        static int PhoneTurn(MediaItem m) {
            if (m.Turn != 0 || m.IsVideo) return m.Turn;
            string e = (m.Ext ?? "").ToLowerInvariant().TrimStart('.');
            if (e != "jpg" && e != "jpeg" && e != "heic" && e != "heif") return 0;
            if (m.Size <= 0 || m.Size > (40L << 20)) return 0;   // read whole files only, and not huge ones
            try { using (Stream s = Shell.ReadAll(m.Path)) { if (s != null) m.Turn = DateReader.Turn(s, e); } } catch (Exception) { /* deliberate: no turn found, so the picture shows as it is */ }
            return m.Turn;
        }

        // A phone's own thumbnails aren't turned by the photo's orientation (files on the PC are), so turn them here.
        static BitmapSource Upright(BitmapSource b, int turn) {
            int angle = turn == 6 ? 90 : turn == 8 ? 270 : turn == 3 ? 180 : 0;
            if (angle == 0) return b;
            TransformedBitmap t = new TransformedBitmap(b, new RotateTransform(angle));
            t.Freeze();
            return t;
        }

        void Loop() {
            while (true) {
                wake.WaitOne();
                while (true) {
                    MediaItem m = null;
                    lock (queue) { if (queue.Count > 0) m = queue.Dequeue(); }
                    if (m == null) break;
                    if (m.Thumb != null) continue;
                    try { BitmapSource b = Shell.Thumb(m.Path, Size); if (b != null) { m.Thumb = m.OnPhone ? Upright(b, PhoneTurn(m)) : b; Made++; } } catch (Exception) { /* deliberate: no thumbnail, so the placeholder stays */ }
                }
            }
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:Dot = [string][char]0x00B7

function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look        = 'System'          # Light, Dark or System (the same as Windows)
        SaveInto    = ''                # where photos go; blank until you choose it (never picked for you)
        FolderStyle = 'YearYMD'         # YearYMD (2026\2026-12-13), YMD, DMonY (13 Dec 2026) or YMonth (2026\12 - December)
        AlreadyHave = 'NameSize'        # NameSize (same name and size) or Contents (same name, size and contents)
        LastFolder  = ''                # the last folder imported from (offered again in the Phone list)
        FirstRunDone = $false           # the "where should your photos go?" question has been asked
        Window      = ''                # where the window was last: left,top,width,height,maximised
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                if ($p.Name -eq 'FirstRunDone') { $s[$p.Name] = [bool]$p.Value } else { $s[$p.Name] = [string]$p.Value }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    if ($s.FolderStyle -notin 'YearYMD', 'YMD', 'DMonY', 'YMonth') { $s.FolderStyle = 'YearYMD' }
    if ($s.AlreadyHave -notin 'NameSize', 'Contents') { $s.AlreadyHave = 'NameSize' }
    if ($s.Look -notin 'Light', 'Dark', 'System') { $s.Look = 'System' }
    return $s
}

function Save-AppSetting {
    try {
        ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
    } catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

function Get-SaveInto {
    $f = [string]$script:Settings.SaveInto
    if ($f.Trim()) { return [Environment]::ExpandEnvironmentVariables($f.Trim()) }
    return ''
}

function Get-SuggestedFolder {
    <# The first-run suggestion: a "Phone Photos" folder in your own Pictures folder (worked out on this PC). #>
    $pics = [Environment]::GetFolderPath('MyPictures')
    if (-not $pics) { $pics = Join-Path $env:USERPROFILE 'Pictures' }
    return (Join-Path $pics 'Phone Photos')
}

function Format-Plural([int]$N, [string]$One, [string]$Many) {
    if (-not $Many) { $Many = "$($One)s" }
    return ('{0:N0} {1}' -f $N, $(if ($N -eq 1) { $One } else { $Many }))
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows, the default), used from the next start.
#  The colour is $script:AccentColour at the top; there is no colour setting.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
$script:StartLook = $script:Settings.Look
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'Light' { return $false }
        default {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # deliberate: the Windows light/dark setting cannot be read, so the light look
        }
    }
}
$script:Dark = Test-DarkLook
if ($env:PI_LOOK -eq 'Dark') { $script:Dark = $true } elseif ($env:PI_LOOK -eq 'Light') { $script:Dark = $false }   # only for screenshots
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.62); Select = (Get-Mix $script:AccentColour '#1A1513' 0.42); Hover = (Get-Mix $script:AccentColour '#1A1513' 0.2); Band = (Get-Mix $script:AccentColour '#1A1513' 0.22) }
} else {
    @{ Accent = $script:FillColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.18); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.08); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.12) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#1A1513'; Card = '#231D1A'; Line = '#3A302B'; ScrollThumb = '#3A302B'; Ink = '#F1E9E4'; Soft = '#AA9A91'; AccentInk = '#FFFFFF'
       Field = '#15110F'; Good = '#5CC79A'; Warn = '#E8A93E'; Bad = '#F07178'; Shade = '#2C2522' }
} else {
    @{ Page = '#F6F1EE'; Card = '#FFFFFF'; Line = '#E2D5CD'; ScrollThumb = '#95857C'; Ink = '#2A1D16'; Soft = '#6B5A50'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1F7A4D'; Warn = '#9A5B00'; Bad = '#B3261E'; Shade = '#EFE6E1' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:Palette['Fill'] = $script:FillColour                              # buttons and ticks: white text on it stays readable in both looks
$script:Palette['Bar'] = Get-Mix $script:AccentColour '#000000' 0.68       # the status bar: a darker rust
$script:Palette['BarHover'] = Get-Mix $script:AccentColour '#000000' 0.85
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('PiDwm' -as [type])) { Add-Type -Namespace '' -Name 'PiDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][PiDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Photo-Importer.ico'


# Shared styles: rounded buttons (normal, accent and round), slim scroll bars (as the Home Launcher's),
# text boxes, tick boxes, round choice buttons, drop-down lists, list rows, menus, sliders and progress bars.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Fill}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Fill}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="10,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="SmallAccent" TargetType="Button" BasedOn="{StaticResource Accent}">
      <Setter Property="Padding" Value="10,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Round" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Width" Value="40"/><Setter Property="Height" Value="40"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="15"/><Setter Property="Margin" Value="3,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="20" RenderTransformOrigin="0.5,0.5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.92" ScaleY="0.92"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BigRound" TargetType="Button" BasedOn="{StaticResource Round}">
      <Setter Property="Width" Value="52"/><Setter Property="Height" Value="52"/><Setter Property="FontSize" Value="20"/><Setter Property="Foreground" Value="{AccentInk}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{Fill}" CornerRadius="26" RenderTransformOrigin="0.5,0.5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.94" ScaleY="0.94"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style x:Key="SlFill" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Height="4" CornerRadius="2" Background="{Accent}"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="SlThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Ellipse x:Name="E" Width="14" Height="14" Fill="{Accent}" Stroke="{Card}" StrokeThickness="2"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="E" Property="Width" Value="16"/><Setter TargetName="E" Property="Height" Value="16"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Slider">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="IsMoveToPointEnabled" Value="True"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Slider">
        <Grid Height="20" Background="Transparent">
          <Border Height="4" CornerRadius="2" Background="{Line}" VerticalAlignment="Center"/>
          <Track x:Name="PART_Track">
            <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource SlFill}" Command="Slider.DecreaseLarge"/></Track.DecreaseRepeatButton>
            <Track.Thumb><Thumb Style="{StaticResource SlThumb}"/></Track.Thumb>
            <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="Slider.IncreaseLarge"/></Track.IncreaseRepeatButton>
          </Track>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="4"/><Setter Property="Minimum" Value="0"/><Setter Property="Maximum" Value="100"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Grid>
          <Border x:Name="PART_Track" CornerRadius="2" Background="{Line}"/>
          <Border x:Name="PART_Indicator" CornerRadius="2" Background="{Accent}" HorizontalAlignment="Left"/>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,28,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="420" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
        <ControlTemplate.Triggers><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Fill}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Fill}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsChecked" Value="{x:Null}">
            <Setter TargetName="Box" Property="Background" Value="{Fill}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Tick" Property="Text" Value="&#xE738;"/><Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="Bd" Background="Transparent" CornerRadius="4" Padding="12,6"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="Bd" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Bd" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Separator">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Separator"><Border Height="1" Background="{Line}" Margin="6,4"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
    </Style>
'@


#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="620" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgOther" MinWidth="84" Visibility="Collapsed"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). With -OtherText a third
       button sets $script:MsgOther and returns $false. #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText, [string]$OtherText,
          [Windows.Window]$Owner = $script:Window, [switch]$OverWindow)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo'); $other = $w.FindName('MsgOther')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    if ($OtherText) { $other.Content = $OtherText; $other.Visibility = 'Visible' }
    $script:MsgAnswer = $false; $script:MsgOther = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; [Windows.Window]::GetWindow($this).Close() })
    $other.Add_Click({ $script:MsgOther = $true; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    if ($OverWindow) { Show-OverWindow $w } else { [void]$w.ShowDialog() }   # (-OverWindow: the app can still be closed while it's open)
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="24" MaxWidth="580">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <TextBlock x:Name="AboutCredit" Margin="0,4,0,0" Foreground="{Soft}" TextWrapping="Wrap"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Photo-Importer.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = "$script:Description."
    $into = Get-SaveInto
    $w.FindName('AboutData').Text         = "Your settings, the imports done and the list of what's been imported: $script:DataDir`nPhotos are saved in: $(if ($into) { $into } else { 'not chosen yet' })"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  $script:Dot  MIT licence"
    $w.FindName('AboutCredit').Text       = 'Uses Windows'' own phone support (Windows Portable Devices) and thumbnails. Nothing is ever deleted from your phone, and nothing goes on the internet.'
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Photo Importer copies the photos and videos off your phone (an iPhone or an Android phone, plugged in with its USB cable), a memory card or any folder, into your photos folder on this PC, with a folder for each day they were taken. Nothing is ever deleted from the phone, and things you've already imported are skipped, so you can run it as often as you like without making copies twice.
## The first time
Photo Importer asks where your photos should go. It suggests a Phone Photos folder in your Pictures folder; click Use this folder, or Choose another... to pick a different one. You can change it any time under Save into at the bottom.
## Memory cards and folders
A memory card from a camera, plugged into the PC, shows in the Phone list by itself when it has a DCIM folder. For anything else, choose A folder... in the list and pick the folder: every photo and video in it, and in the folders inside it, is listed.

=== Phones
## Plugging in an iPhone
1. Plug the iPhone into the PC with its cable and unlock it (enter your passcode).
2. The first time, the iPhone asks "Trust This Computer?": tap Trust and enter your passcode. It may also ask "Allow this device to access photos and videos?": tap Allow.
3. Click Refresh. Your iPhone shows in the Phone list at the top (as "Apple iPhone" or its own name).
## iPhone good to know
- Windows needs Apple's iPhone driver to see the photos. It comes with Apple's free Apple Devices app (from the Microsoft Store) or iTunes. If your iPhone is plugged in but the driver isn't on this PC, Photo Importer says so and Get Apple Devices opens its page in the Microsoft Store.
- If the iPhone locks while you're importing, the import may stop: unlock it and click Import again. What was already copied is skipped.
- iPhone photos are HEIC files and videos are MOV files. They are copied just as they are. To see HEIC pictures as thumbnails (here and in File Explorer), get Microsoft's free HEIF Image Extensions from the Microsoft Store; without it you see a HEIC placeholder instead, and they still import.
- If your iPhone's Settings, Photos, Transfer to Mac or PC is set to Automatic, the iPhone changes photos to JPEG as it sends them; Keep Originals sends the HEIC files themselves.
## Plugging in an Android phone
1. Plug it in and unlock it.
2. Swipe down from the top of the screen, tap the USB notice (it may say "Charging this device via USB") and choose File transfer (sometimes "Transferring files" or "MTP").
3. Click Refresh.
## Where it looks
Photo Importer looks in the phone's camera folders (DCIM, or the month folders such as 202509_a that newer iPhones show) and its Screenshots folder, on the phone and on a memory card inside it.

=== Choosing
## The days on the left
Your photos and videos are grouped by the day they were taken: the date saved inside the photo when it has one, or the file's date when it doesn't. Each day shows how many there are. Days already imported are greyed and say how many are done.
- Tick a day to import all its new photos and videos; untick it to leave them.
- All new ticks every day with new photos, and None unticks everything.
- Type in the box above the list to find a day, such as "dec 2026" or "saturday"; Clear (or Esc) empties the box.
## The pictures in the middle
Click a day to see its photos and videos. Videos have a play mark.
- Tick or untick each one, or click a picture to change its tick.
- Ones already imported are faded and say Done; tick one if you want to import it again.
- Tick all and Tick none above the pictures tick or untick all that day's new photos and videos.

=== Importing
## Importing
Click Import at the top right (or press Ctrl+I). It shows how many are ticked. A bar shows how far it has got, and Cancel stops it after the file it's copying (nothing half-copied is left behind). The window keeps working while it imports.
## Folders
Each photo goes into a folder for its day inside Save into. Folders sets how those folders are named: 2026\2026-12-13 (a folder for each year, then each day, the start setting), 2026-12-13, 13 Dec 2026, or 2026\12 - December (a folder for each month).
A photo is never copied over another file: if a different file has the same name in that day's folder, the new one gets (2) on the end of its name.
## Already have
Photo Importer knows what you already have in two ways: the photos in your Save into folder, and its own list of everything it has imported before (so photos you've moved or deleted since aren't brought back).
- Already have: Skip them (same name and size) is quick.
- Skip them (check the contents) also compares the photos themselves, which is slower but sure; a photo that only has the same name and size as one you have, but is different, is then copied with (2) on its name.
- After import: Leave on phone. Photo Importer never deletes anything from your phone. When you're sure your photos are safe on this PC, you can delete them on the phone itself.
## Imports done
Every import is listed at the bottom right: when, from where, how many were copied and how many you already had.
- Double-click one, or click Open folder, to see its photos in File Explorer.
- Right-click one and choose Remove from list (the photos stay) to take it off the list; the photos stay where they are.

=== More
## Keyboard
- Ctrl+I: import.
- F5: look for phones again and read the list again (Refresh).
- F1: this Help.
- Esc: empty the search box.
## Settings
Settings has the look (Light, Dark or the same as Windows, used from the next start) and Forget what's been imported, which empties Photo Importer's own list of what it has imported before (your photos aren't touched). Settings stays open after Save; Close shuts it.
## Where your settings are kept
Your settings, the imports done and the list of what's been imported are kept on this PC in %APPDATA%\Photo Importer (settings.json, history.json and imported.txt). About shows the full path. Photo Importer doesn't use the internet: everything happens on your PC.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}


#region FORMS
# ---------------------------------------------------------------------------
#  Settings: stays open after Save (house rule); Cancel becomes Close.
# ---------------------------------------------------------------------------
$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="720" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock Text="Look" Style="{StaticResource Section}"/>
    <StackPanel Orientation="Horizontal">
      <RadioButton x:Name="StLight" Content="Light" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StDark" Content="Dark" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StSystem" Content="The same as Windows" GroupName="Look" Margin="0,4,0,0"/>
    </StackPanel>
    <TextBlock Text="The look is used the next time the app starts." Foreground="{Soft}" FontSize="12" Margin="0,10,0,0"/>
    <TextBlock Text="What's been imported" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="StForget" DockPanel.Dock="Right" Content="Forget what's been imported..." Style="{StaticResource Small}" Margin="12,0,0,0" VerticalAlignment="Center"/>
      <TextBlock x:Name="StIndexInfo" TextWrapping="Wrap" VerticalAlignment="Center" FontSize="12.5" Foreground="{Soft}"/>
    </DockPanel>
    <TextBlock Text="Where your settings are kept" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="StDataOpen" DockPanel.Dock="Right" Content="Open" Style="{StaticResource Small}" Margin="12,0,0,0" VerticalAlignment="Center"/>
      <TextBlock x:Name="StDataInfo" TextWrapping="Wrap" VerticalAlignment="Center" FontSize="12.5" Foreground="{Soft}"/>
    </DockPanel>
    <DockPanel Margin="0,22,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="BtnCancel" Content="Cancel" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="StMessage" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-Settings {
    $w = New-XamlWindow $script:SettingsXaml $script:Window
    $w.Title = 'Settings'
    $f = @{}
    foreach ($n in 'StLight', 'StDark', 'StSystem', 'StForget', 'StIndexInfo', 'StDataOpen', 'StDataInfo', 'StMessage', 'BtnSave', 'BtnCancel') { $f[$n] = $w.FindName($n) }
    switch ($script:Settings.Look) { 'Dark' { $f.StDark.IsChecked = $true } 'Light' { $f.StLight.IsChecked = $true } default { $f.StSystem.IsChecked = $true } }
    $f.StDataInfo.Text = $script:DataDir
    $indexInfo = {
        $n = $script:Index.Count
        $f.StIndexInfo.Text = if ($n) { "Photo Importer remembers $(Format-Plural $n 'photo or video' 'photos and videos') it has imported, so they aren't brought in again even if you move them out of Save into." } else { "Nothing imported yet." }
        $f.StForget.IsEnabled = $n -gt 0 -and -not $script:ImportJob
    }
    & $indexInfo
    $say = { param([string]$Text, [string]$Tone = 'Good') $f.StMessage.Foreground = Get-Brush $Tone; $f.StMessage.Text = $Text }
    $f.StForget.Add_Click({
            Invoke-Safely {
                $ok = Show-AppMessage ("Forget the list of what's been imported?`n`nYour photos aren't touched. Photo Importer still skips the ones it finds in your Save into folder, but photos you've moved out of it, or deleted, would be offered again.") -Title 'Forget what''s been imported' -YesText 'Forget it' -NoText 'Keep it' -Owner $w
                if (-not $ok) { return }
                $script:Index.Clear()
                try { if (Test-Path -LiteralPath $script:IndexPath) { Remove-Item -LiteralPath $script:IndexPath -Force } } catch { Write-AppLog "imported.txt couldn't be removed: $($_.Exception.Message)" }
                Update-DoneMarks
                & $indexInfo
                & $say 'Forgotten.'
            }
        })
    $f.StDataOpen.Add_Click({ Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$script:DataDir`"" })
    foreach ($c in $f.StLight, $f.StDark, $f.StSystem) { $c.Add_Click({ $f.StMessage.Text = '' }) }
    $f.BtnCancel.Add_Click({ $w.Close() })
    $f.BtnSave.Add_Click({
            Invoke-Safely {
                $script:Settings.Look = if ($f.StDark.IsChecked) { 'Dark' } elseif ($f.StLight.IsChecked) { 'Light' } else { 'System' }
                Save-AppSetting
                $msg = 'Saved.'
                if ($script:Settings.Look -ne $script:StartLook) { $msg += ' The new look is used the next time the app starts.' }
                & $say $msg
                $f.BtnCancel.Content = 'Close'
            }
        })
    [void]$w.ShowDialog()
}
#endregion FORMS


#region SCREEN
# ---------------------------------------------------------------------------
#  Main window: the phone and Import at the top, the days on the left, the
#  day's pictures in the middle, where they go and the imports done below.
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1780" Height="1180" MinWidth="1200" MinHeight="840" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
    <Style x:Key="DayItem" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" CornerRadius="6" Padding="10,7" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="TileItem" TargetType="ListBoxItem">
      <Setter Property="Focusable" Value="False"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem"><ContentPresenter/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="HistItem" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="8,6"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BarButton" TargetType="Button">
      <Setter Property="Foreground" Value="#FFFFFF"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Padding" Value="12,4"/><Setter Property="Margin" Value="4,0,0,0"/><Setter Property="FontSize" Value="13"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" BorderBrush="#66FFFFFF" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{BarHover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="B" Property="Background" Value="#33FFFFFF"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="VerticalAlignment" Value="Center"/><Setter Property="Margin" Value="0,0,12,0"/>
    </Style>
  </Window.Resources>
  <DockPanel x:Name="Root">
    <!-- Top: the phone, Refresh and Import -->
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <TextBlock Text="Phone:" Style="{StaticResource Label}" FontSize="15" Margin="0,0,10,0"/>
          <ComboBox x:Name="CmbSource" Width="360" Height="38" Margin="0,0,8,0" FontSize="14.5" ToolTip="Your phone, a memory card, or A folder... to pick any folder"/>
          <Button x:Name="BtnRefresh" Height="38" Margin="0,0,16,0" ToolTip="Look for phones again and read the list again (F5)">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE72C;" FontFamily="Segoe MDL2 Assets" FontSize="13" VerticalAlignment="Center" Margin="0,1,8,0"/><TextBlock Text="Refresh"/></StackPanel>
          </Button>
          <Button x:Name="BtnImport" Style="{StaticResource Accent}" Margin="0" Padding="24,10" FontSize="16" MinWidth="230" IsEnabled="False" ToolTip="Copy the ticked photos and videos into Save into (Ctrl+I)">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE896;" FontFamily="Segoe MDL2 Assets" FontSize="15" VerticalAlignment="Center" Margin="0,1,10,0"/><TextBlock x:Name="TxtImport" Text="Import..."/></StackPanel>
          </Button>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="38" Height="38" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Photo Importer" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12" Text="Photos and videos off your phone, into a folder for each day"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Bottom: the status bar, a darker rust -->
    <Border DockPanel.Dock="Bottom" Background="{Bar}" Padding="18,7">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <TextBlock Text="Ctrl+I  import     F5  refresh     F1  help" Foreground="#DDFFFFFF" FontSize="12.5" VerticalAlignment="Center" Margin="0,0,14,0"/>
          <Button x:Name="BtnSettings" Content="Settings" Style="{StaticResource BarButton}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource BarButton}" ToolTip="F1"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource BarButton}"/>
        </StackPanel>
        <TextBlock x:Name="TxtCounts" Foreground="#FFFFFF" FontWeight="SemiBold" VerticalAlignment="Center" Margin="0,0,10,0"/>
        <TextBlock x:Name="TxtStatusDot" Text="&#x00B7;" Foreground="#DDFFFFFF" VerticalAlignment="Center" Margin="0,0,10,0"/>
        <TextBlock x:Name="TxtStatus" Text="Ready" Foreground="#FFFFFF" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>

    <!-- Importing: how far it has got, and Cancel -->
    <Border x:Name="PanelProgress" DockPanel.Dock="Top" Background="{Band}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,10" Visibility="Collapsed">
      <DockPanel>
        <Button x:Name="BtnCancel" DockPanel.Dock="Right" Content="Cancel" Margin="16,0,0,0" MinWidth="96" VerticalAlignment="Center" ToolTip="Stop after the file it's copying; nothing half-copied is left"/>
        <StackPanel VerticalAlignment="Center">
          <TextBlock x:Name="TxtProgress" TextTrimming="CharacterEllipsis" Margin="0,0,0,6"/>
          <ProgressBar x:Name="PrgImport" Height="6"/>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Below the lists: where they go, and the imports done -->
    <Border x:Name="PanelBelow" DockPanel.Dock="Bottom" Style="{StaticResource Card}" Margin="16,0,16,16" Padding="18,14" Height="232">
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="1.15*"/><ColumnDefinition Width="24"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <Grid x:Name="PanelOptions" Grid.Column="0">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="12"/><RowDefinition Height="Auto"/><RowDefinition Height="12"/><RowDefinition Height="Auto"/><RowDefinition Height="12"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <TextBlock Grid.Row="0" Grid.Column="0" Text="Save into" Style="{StaticResource Label}"/>
          <DockPanel Grid.Row="0" Grid.Column="1">
            <Button x:Name="BtnOpenFolder" DockPanel.Dock="Right" Content="Open folder" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Show Save into in File Explorer"/>
            <Button x:Name="BtnBrowse" DockPanel.Dock="Right" Content="Browse..." Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Pick the folder your photos go into"/>
            <Button x:Name="BtnClearInto" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box"/>
            <Grid>
              <TextBox x:Name="TxtSaveInto" Height="34" ToolTip="Type a folder and press Enter, or click Browse..."/>
              <TextBlock x:Name="TxtSaveHint" Text="Not chosen yet: click Browse... to pick where your photos go" Foreground="{Soft}" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
            </Grid>
          </DockPanel>
          <TextBlock x:Name="TxtSaveInfo" Grid.Row="1" Grid.Column="1" Foreground="{Soft}" FontSize="12.5" Margin="2,5,0,0" TextTrimming="CharacterEllipsis"/>
          <TextBlock Grid.Row="3" Grid.Column="0" Text="Folders" Style="{StaticResource Label}"/>
          <ComboBox x:Name="CmbStyle" Grid.Row="3" Grid.Column="1" Width="360" HorizontalAlignment="Left" ToolTip="How the folder for each day is named"/>
          <TextBlock Grid.Row="5" Grid.Column="0" Text="Already have" Style="{StaticResource Label}"/>
          <ComboBox x:Name="CmbHave" Grid.Row="5" Grid.Column="1" Width="360" HorizontalAlignment="Left">
            <ComboBoxItem Tag="NameSize" Content="Skip them (same name and size)" ToolTip="Quick: a photo with the same name and size as one you have is skipped"/>
            <ComboBoxItem Tag="Contents" Content="Skip them (check the contents, slower)" ToolTip="Sure: compares the photos themselves too"/>
          </ComboBox>
          <TextBlock Grid.Row="7" Grid.Column="0" Text="After import" Style="{StaticResource Label}"/>
          <ComboBox x:Name="CmbAfter" Grid.Row="7" Grid.Column="1" Width="360" HorizontalAlignment="Left" ToolTip="Photo Importer never deletes anything from your phone">
            <ComboBoxItem Content="Leave on phone" IsSelected="True"/>
          </ComboBox>
        </Grid>
        <DockPanel Grid.Column="2">
          <DockPanel DockPanel.Dock="Top" Margin="0,0,0,6">
            <Button x:Name="BtnHistOpen" DockPanel.Dock="Right" Content="Open folder" Style="{StaticResource Small}" Margin="0" IsEnabled="False" ToolTip="Show the photos from the picked import in File Explorer"/>
            <TextBlock Text="Imports done" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
          </DockPanel>
          <Grid>
            <ListBox x:Name="LstHistory" Background="Transparent" BorderThickness="0" ItemContainerStyle="{StaticResource HistItem}" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
              <ListBox.ContextMenu>
                <ContextMenu>
                  <MenuItem x:Name="MnuHistOpen" Header="Open folder"/>
                  <Separator/>
                  <MenuItem x:Name="MnuHistRemove" Header="Remove from list (the photos stay)"/>
                </ContextMenu>
              </ListBox.ContextMenu>
              <ListBox.ItemTemplate><DataTemplate>
                <StackPanel ToolTip="{Binding Tip}">
                  <TextBlock Text="{Binding Title}" TextTrimming="CharacterEllipsis"/>
                  <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
            <TextBlock x:Name="TxtNoHistory" Text="Your imports are listed here." Foreground="{Soft}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Grid>
        </DockPanel>
      </Grid>
    </Border>

    <Grid Margin="16">
      <Grid.ColumnDefinitions><ColumnDefinition Width="360"/><ColumnDefinition Width="16"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>

      <!-- Left: the days -->
      <Border Grid.Column="0" Style="{StaticResource Card}" Padding="12">
        <DockPanel>
          <DockPanel DockPanel.Dock="Top" Margin="2,0,0,8">
            <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
              <Button x:Name="BtnAllNew" Content="All new" Style="{StaticResource Small}" ToolTip="Tick every photo and video not imported yet"/>
              <Button x:Name="BtnNone" Content="None" Style="{StaticResource Small}" Margin="0" ToolTip="Untick everything"/>
            </StackPanel>
            <TextBlock Text="Days" FontSize="16" FontWeight="SemiBold" VerticalAlignment="Center"/>
          </DockPanel>
          <DockPanel DockPanel.Dock="Top" Margin="0,0,0,8">
            <Button x:Name="BtnClearSearch" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" IsEnabled="False" ToolTip="Empty the search box (Esc)"/>
            <Grid>
              <TextBox x:Name="TxtSearch" Height="34"/>
              <TextBlock x:Name="TxtSearchHint" Text="Find a day, such as dec 2026" Foreground="{Soft}" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
            </Grid>
          </DockPanel>
          <TextBlock x:Name="TxtDayCount" DockPanel.Dock="Bottom" Foreground="{Soft}" FontSize="12.5" Margin="2,8,0,0" TextWrapping="Wrap"/>
          <ListBox x:Name="LstDays" Background="Transparent" BorderThickness="0" ItemContainerStyle="{StaticResource DayItem}"
                   ScrollViewer.HorizontalScrollBarVisibility="Disabled" VirtualizingPanel.IsVirtualizing="True">
            <ListBox.ItemTemplate><DataTemplate>
              <DockPanel Opacity="{Binding Faded}">
                <CheckBox DockPanel.Dock="Left" IsChecked="{Binding Ticked, Mode=TwoWay}" VerticalAlignment="Center" Margin="0,0,12,0" ToolTip="Tick to import this day's new photos and videos"/>
                <StackPanel DockPanel.Dock="Right" VerticalAlignment="Center" Margin="8,0,0,0">
                  <TextBlock Text="{Binding CountText}" FontWeight="SemiBold" HorizontalAlignment="Right"/>
                  <TextBlock Text="{Binding DoneText}" Foreground="{Soft}" FontSize="12" HorizontalAlignment="Right"/>
                </StackPanel>
                <StackPanel VerticalAlignment="Center">
                  <TextBlock Text="{Binding Label}" TextTrimming="CharacterEllipsis"/>
                  <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
              </DockPanel>
            </DataTemplate></ListBox.ItemTemplate>
          </ListBox>
        </DockPanel>
      </Border>

      <!-- Middle: the day's photos and videos -->
      <Border Grid.Column="2" Style="{StaticResource Card}" Padding="16,12">
        <Grid>
          <DockPanel x:Name="PanelDay" Visibility="Collapsed">
            <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
              <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                <Button x:Name="BtnDayAll" Content="Tick all" Style="{StaticResource Small}" ToolTip="Tick this day's new photos and videos"/>
                <Button x:Name="BtnDayNone" Content="Tick none" Style="{StaticResource Small}" Margin="0" ToolTip="Untick this day"/>
              </StackPanel>
              <StackPanel>
                <TextBlock x:Name="TxtDayTitle" FontSize="20" FontWeight="SemiBold"/>
                <TextBlock x:Name="TxtDayInfo" Foreground="{Soft}"/>
              </StackPanel>
            </DockPanel>
            <ListBox x:Name="LstThumbs" Background="Transparent" BorderThickness="0" ItemContainerStyle="{StaticResource TileItem}"
                     ScrollViewer.HorizontalScrollBarVisibility="Disabled">
              <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
              <ListBox.ItemTemplate><DataTemplate>
                <Border Width="186" Margin="0,0,12,12" CornerRadius="8" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" ToolTip="{Binding Tip}">
                  <Grid>
                    <Grid.RowDefinitions><RowDefinition Height="140"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                    <Border CornerRadius="7,7,0,0" Background="{Shade}" ClipToBounds="True">
                      <Grid>
                        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" Opacity="0.75" Visibility="{Binding PlaceholderVisibility}">
                          <TextBlock Text="{Binding Glyph}" FontFamily="Segoe MDL2 Assets" FontSize="34" Foreground="{Soft}" HorizontalAlignment="Center"/>
                          <TextBlock Text="{Binding Ext}" Foreground="{Soft}" FontSize="12" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,6,0,0"/>
                        </StackPanel>
                        <Image Source="{Binding Thumb}" Stretch="UniformToFill" Opacity="{Binding Faded}" RenderOptions.BitmapScalingMode="HighQuality"/>
                      </Grid>
                    </Border>
                    <Border Width="46" Height="46" CornerRadius="23" Background="#99000000" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="{Binding VideoVisibility}" IsHitTestVisible="False">
                      <TextBlock Text="&#xE768;" FontFamily="Segoe MDL2 Assets" FontSize="18" Foreground="#FFFFFF" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="3,0,0,0"/>
                    </Border>
                    <Border Background="{Card}" CornerRadius="6" Padding="4" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="7">
                      <CheckBox IsChecked="{Binding Ticked, Mode=TwoWay}" ToolTip="Import this one"/>
                    </Border>
                    <Border Background="{Good}" CornerRadius="4" Padding="7,2" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="8" Visibility="{Binding DoneVisibility}" IsHitTestVisible="False">
                      <TextBlock Text="Done" Foreground="#FFFFFF" FontSize="11.5" FontWeight="SemiBold"/>
                    </Border>
                    <TextBlock Grid.Row="1" Text="{Binding Name}" Foreground="{Ink}" Margin="9,6,9,7" FontSize="12.5" TextTrimming="CharacterEllipsis" Opacity="{Binding NameOpacity}"/>
                  </Grid>
                </Border>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </DockPanel>
          <StackPanel x:Name="PanelMessage" VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="640" Margin="24,0">
            <TextBlock x:Name="TxtMsgGlyph" Text="&#xE8EA;" FontFamily="Segoe MDL2 Assets" FontSize="44" Foreground="{Accent}" HorizontalAlignment="Center"/>
            <TextBlock x:Name="TxtMsgTitle" FontSize="19" FontWeight="SemiBold" TextWrapping="Wrap" TextAlignment="Center" Margin="0,14,0,0"/>
            <TextBlock x:Name="TxtMsgBody" TextWrapping="Wrap" TextAlignment="Left" LineHeight="22" Margin="0,10,0,0" Foreground="{Soft}"/>
            <ProgressBar x:Name="PrgReading" IsIndeterminate="True" Height="4" Width="260" Margin="0,16,0,0" Visibility="Collapsed"/>
            <StackPanel x:Name="PanelMsgButtons" Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,18,0,0">
              <Button x:Name="BtnMsgRefresh" Content="Refresh" Style="{StaticResource Accent}"/>
              <Button x:Name="BtnMsgApple" Content="Get Apple Devices" Visibility="Collapsed" ToolTip="Opens Apple's free Apple Devices app in the Microsoft Store"/>
              <Button x:Name="BtnMsgFolder" Content="A folder..." Margin="0"/>
            </StackPanel>
          </StackPanel>
        </Grid>
      </Border>
    </Grid>
  </DockPanel>
</Window>
'@


function Set-Status([string]$Text, [string]$Tone = 'Normal') {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.Foreground = if ($Tone -eq 'Normal' -or $Tone -eq 'Soft' -or $Tone -eq 'Good') { [Windows.Media.Brushes]::White } else { $script:BrushConv.ConvertFromString('#FFE3A3') }
    $ui.TxtStatus.ToolTip = $Text
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

function Get-SourceWhere {
    <# "on phone", "on the card" or "in the folder", for the status bar. #>
    $s = $script:Source
    if (-not $s) { return '' }
    switch ($s.Kind) { 'Phone' { 'on phone' } 'Card' { 'on the card' } default { 'in the folder' } }
}

function Update-Counts {
    $ui = $script:UI
    if (-not $script:Items -or -not $script:Items.Count) { $ui.TxtCounts.Text = ''; $ui.TxtStatusDot.Visibility = 'Collapsed'; return }
    $new = [PhotoImporter.Library]::CountNew($script:Items)
    $ui.TxtCounts.Text = ('{0:N0} new of {1:N0} {2}' -f $new, $script:Items.Count, (Get-SourceWhere))
    $ui.TxtStatusDot.Visibility = 'Visible'
}

function Set-Busy([bool]$On) {
    $ui = $script:UI
    foreach ($c in $ui.CmbSource, $ui.BtnRefresh, $ui.TxtSaveInto, $ui.BtnBrowse, $ui.BtnClearInto, $ui.CmbStyle, $ui.CmbHave, $ui.BtnMsgRefresh, $ui.BtnMsgFolder) { $c.IsEnabled = -not $On }
    Update-ImportButton
}

function Show-Message {
    <# The middle panel's message: what to do when there's no phone, a locked iPhone, and so on. #>
    param([string]$Title, [string]$Body, [string]$Glyph = [string][char]0xE8EA, [switch]$Reading, [switch]$Buttons, [switch]$Apple)
    $ui = $script:UI
    $ui.PanelDay.Visibility = 'Collapsed'
    $ui.PanelMessage.Visibility = 'Visible'
    $ui.TxtMsgGlyph.Text = $Glyph
    $ui.TxtMsgTitle.Text = $Title
    $ui.TxtMsgBody.Text = $Body
    $ui.TxtMsgBody.Visibility = if ($Body) { 'Visible' } else { 'Collapsed' }
    $ui.TxtMsgBody.TextAlignment = if ($Body -match "`n") { 'Left' } else { 'Center' }
    $ui.PrgReading.Visibility = if ($Reading) { 'Visible' } else { 'Collapsed' }
    $ui.PanelMsgButtons.Visibility = if ($Buttons) { 'Visible' } else { 'Collapsed' }
    $ui.BtnMsgApple.Visibility = if ($Apple) { 'Visible' } else { 'Collapsed' }
}

#region CLOSE-REQUESTS
# ---------------------------------------------------------------------------
#  Close requests from outside the window: Windows shutting down or signing
#  out, or a program or script asking the app to close. A dialog that's open
#  disables the main window, so a close request that comes then closes the
#  dialogs first (as Cancel) and then the window, the way its X does. The
#  first-start dialog leaves the main window enabled (Show-OverWindow), so
#  Windows' "close this window" reaches it even then.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.CloseRequest' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace HomeTools {
    public class CloseRequest {
        public event EventHandler CloseWhileBusy;   // WM_CLOSE came while a dialog has the window disabled
        public event EventHandler SessionEnding;    // Windows is shutting down or signing out
        public bool Ending;                         // Windows has asked whether the session may end

        // Hooked into the main window's messages (HwndSource.AddHook).
        public IntPtr Hook(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled) {
            if (msg == 0x0010 && !IsWindowEnabled(hwnd)) {            // WM_CLOSE while a dialog is open
                handled = true;
                if (CloseWhileBusy != null) CloseWhileBusy(this, EventArgs.Empty);
            } else if (msg == 0x0011) {                               // WM_QUERYENDSESSION: Windows' own answer (yes) stands
                Ending = true;
            } else if (msg == 0x0016) {                               // WM_ENDSESSION
                if (wParam == IntPtr.Zero) Ending = false;             // the shut-down was called off
                else if (SessionEnding != null) SessionEnding(this, EventArgs.Empty);
            }
            return IntPtr.Zero;
        }

        public static bool IsEnabled(IntPtr hwnd) { return IsWindowEnabled(hwnd); }

        // Asks Windows' own dialogs on this thread (a folder picker, a message box) to close, as Cancel.
        public static int CloseNativeDialogs() {
            List<IntPtr> found = new List<IntPtr>();
            EnumThreadWindows(GetCurrentThreadId(), delegate (IntPtr h, IntPtr l) {
                StringBuilder c = new StringBuilder(64);
                GetClassName(h, c, c.Capacity);
                if (IsWindowVisible(h) && c.ToString() == "#32770") found.Add(h);
                return true;
            }, IntPtr.Zero);
            foreach (IntPtr h in found) PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero);
            return found.Count;
        }

        delegate bool EnumProc(IntPtr hwnd, IntPtr lParam);
        [DllImport("user32.dll")] static extern bool EnumThreadWindows(uint threadId, EnumProc proc, IntPtr lParam);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, StringBuilder name, int size);
        [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll")] static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
        [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    }
}
'@
}

function Show-OverWindow([Windows.Window]$Dialog) {
    <# Shows a first-start dialog over the main window and waits for it, like ShowDialog, but without
       disabling the main window, so Windows (or a script) can still close the app while it's open. The
       main window takes no clicks or keys meanwhile. #>
    $content = $script:Window.Content
    $content.IsEnabled = $false
    $script:OverFrame = New-Object Windows.Threading.DispatcherFrame
    $Dialog.Add_Closed({ $script:OverFrame.Continue = $false })
    $Dialog.Show()
    [Windows.Threading.Dispatcher]::PushFrame($script:OverFrame)
    $content.IsEnabled = $true
}

function Get-OpenDialog([Windows.Window]$Owner) {
    <# The app's own windows open over $Owner, innermost first. #>
    foreach ($o in @($Owner.OwnedWindows)) {
        Get-OpenDialog $o
        if ($o.IsVisible) { $o }
    }
}

function Request-AppClose([switch]$Force) {
    <# A close request that came while a dialog was open (or Windows shutting down): close the dialogs
       (as Cancel), then the main window the way its X does. Tried a few times a second for up to 6 s. #>
    if ($script:AskingToClose -and -not $Force) { return }   # the "close anyway?" question is already showing (-Force: Windows is shutting down)
    $script:CloseTries = 0
    if (-not $script:CloseTimer) {
        $script:CloseTimer = New-Object Windows.Threading.DispatcherTimer
        $script:CloseTimer.Interval = [TimeSpan]::FromMilliseconds(150)
        $script:CloseTimer.Add_Tick({
                try {
                    $script:CloseTries++
                    $hwnd = (New-Object Windows.Interop.WindowInteropHelper $script:Window).Handle
                    if (-not $script:Window.IsVisible) { $script:CloseTimer.Stop() }
                    elseif ([HomeTools.CloseRequest]::IsEnabled($hwnd) -and -not @(Get-OpenDialog $script:Window).Count) { $script:CloseTimer.Stop(); $script:Window.Close() }
                    elseif ($script:CloseTries -gt 40) { $script:CloseTimer.Stop(); Write-AppLog 'A close request came, but a dialog would not close.' }
                    else {
                        foreach ($d in @(Get-OpenDialog $script:Window)) { $d.Close() }
                        [void][HomeTools.CloseRequest]::CloseNativeDialogs()
                    }
                } catch { $script:CloseTimer.Stop(); Write-AppLog "Closing on request: $($_.Exception.Message)" }
            })
    }
    $script:CloseTimer.Start()
}

function Register-CloseRequest([Windows.Window]$Window) {
    <# Hooks the main window's messages once it has a handle (call before it shows). #>
    $script:CloseRequest = New-Object HomeTools.CloseRequest
    $script:CloseRequest.add_CloseWhileBusy({ try { Write-AppLog 'Asked to close while a dialog was open.'; Request-AppClose } catch { Write-AppLog "Close request: $($_.Exception.Message)" } })
    $script:CloseRequest.add_SessionEnding({
            try {
                Write-AppLog 'Windows is shutting down or signing out: stopping and saving.'
                Close-AppWork
                Request-AppClose -Force
            } catch { Write-AppLog "Shutting down: $($_.Exception.Message)" }
        })
    $script:CloseHook = [Delegate]::CreateDelegate([Windows.Interop.HwndSourceHook], $script:CloseRequest, 'Hook')   # (kept: the window holds hooks weakly)
    $Window.Add_SourceInitialized({ [Windows.Interop.HwndSource]::FromHwnd((New-Object Windows.Interop.WindowInteropHelper $this).Handle).AddHook($script:CloseHook) })
}
#endregion CLOSE-REQUESTS

#region SOURCES
# ---------------------------------------------------------------------------
#  Where photos come from: phones and memory cards found by a background job,
#  the last folder used, and "A folder..." to pick one.
# ---------------------------------------------------------------------------
function Start-DeviceSearch {
    if ($script:DeviceJob -and -not $script:DeviceJob.Done) { return }
    if ($script:ImportJob) { return }
    $script:DeviceJob = [PhotoImporter.Job]::Devices()
    Set-Status 'Looking for phones...'
    if (-not $script:Items -or -not $script:Items.Count) { Show-Message 'Looking for phones...' '' -Reading }
}

function New-Source([string]$Kind, [string]$Name, [string]$Path, [string]$Label) {
    $s = New-Object PhotoImporter.Source
    $s.Kind = $Kind; $s.Name = $Name; $s.Path = $Path; $s.Label = $Label
    return $s
}

function Complete-DeviceSearch {
    $job = $script:DeviceJob
    $script:DeviceJob = $null
    $script:AppleConnected = $job.AppleConnected
    $script:AppleDriver = $job.AppleDriver
    $list = New-Object 'Collections.Generic.List[PhotoImporter.Source]'
    if ($job.Error) { Write-AppLog "Looking for phones: $($job.Error)" }
    $listErr = [PhotoImporter.Shell]::TakeError(); if ($listErr) { Write-AppLog "Looking for phones: $listErr" }
    $phones = @(if ($job.Sources) { $job.Sources })
    foreach ($s in $phones) { $list.Add($s) }
    if (-not $phones.Count) { $list.Add((New-Source 'None' '' '' 'No phone found')) }
    $last = [string]$script:Settings.LastFolder
    $cur = $script:Source
    if ($cur -and $cur.Kind -in 'Folder', 'Shell' -and $cur.Path -ne $last) { $list.Add((New-Source $cur.Kind $cur.Path $cur.Path "Folder: $($cur.Path)")) }
    if ($last -and (Test-Path -LiteralPath $last -PathType Container)) { $list.Add((New-Source 'Folder' $last $last "Folder: $last")) }
    $list.Add((New-Source 'Pick' '' '' 'A folder...'))
    Write-AppLog ("Found {0}; iPhone plugged in: {1}; Apple driver: {2}" -f $(if ($phones.Count) { ($phones | ForEach-Object { "$($_.Kind) '$($_.Name)'" }) -join ', ' } else { 'no phones or cards' }), $job.AppleConnected, $job.AppleDriver)

    # Keep what was picked if it's still there; otherwise the first phone, then the last folder.
    $pick = $null
    if ($cur) { $pick = $list | Where-Object { $_.Kind -eq $cur.Kind -and $_.Path -eq $cur.Path } | Select-Object -First 1 }
    if (-not $pick) { $pick = $list | Where-Object { $_.Kind -in 'Phone', 'Card' } | Select-Object -First 1 }
    if (-not $pick -and $last) { $pick = $list | Where-Object { $_.Kind -eq 'Folder' -and $_.Path -eq $last } | Select-Object -First 1 }
    if (-not $pick) { $pick = $list[0] }
    $script:SourceLoading = $true
    try {
        $script:UI.CmbSource.ItemsSource = $list
        $script:UI.CmbSource.SelectedItem = $pick
    } finally { $script:SourceLoading = $false }
    Select-Source $pick -Force
}

function Select-Source {
    param($Source, [switch]$Force)
    if (-not $Source) { return }
    if ($Source.Kind -eq 'Pick') { Select-FolderSource; return }
    $same = $script:Source -and $script:Source.Kind -eq $Source.Kind -and $script:Source.Path -eq $Source.Path
    $script:Source = $Source
    $script:PrevSourceItem = $Source
    if ($Source.Kind -eq 'None') { Clear-Lists; Show-NoPhone; Set-Status 'Ready'; return }
    if ($same -and -not $Force -and $script:Items) { return }
    if ($Source.Kind -eq 'Folder') { $script:Settings.LastFolder = $Source.Path; Save-AppSetting }
    Start-Scan
}

function Select-FolderSource {
    <# "A folder...": pick any folder (a memory card, a camera's card reader, a backup) to import from. #>
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = 'Pick the folder to bring photos and videos in from'
    $start = [string]$script:Settings.LastFolder
    $dlg.SelectedPath = if ($start) { $start } else { [Environment]::GetFolderPath('MyPictures') }
    $ok = $dlg.ShowDialog($script:Window) -eq 'OK' -and $dlg.SelectedPath
    if (-not $ok) {
        $script:SourceLoading = $true
        try { $script:UI.CmbSource.SelectedItem = $script:PrevSourceItem } finally { $script:SourceLoading = $false }
        return
    }
    $path = $dlg.SelectedPath
    $list = $script:UI.CmbSource.ItemsSource
    $item = $list | Where-Object { $_.Kind -eq 'Folder' -and $_.Path -eq $path } | Select-Object -First 1
    if (-not $item) {
        $item = New-Source 'Folder' $path $path "Folder: $path"
        $list.Insert([Math]::Max(0, $list.Count - 1), $item)
        $script:UI.CmbSource.ItemsSource = $null; $script:UI.CmbSource.ItemsSource = $list
    }
    $script:SourceLoading = $true
    try { $script:UI.CmbSource.SelectedItem = $item } finally { $script:SourceLoading = $false }
    Select-Source $item -Force
}

function Show-NoPhone {
    <# No phone showing: say why in plain words (Apple's driver missing, the iPhone locked, an Android phone charging only). #>
    $body = $null
    if ($script:AppleConnected -and -not $script:AppleDriver) {
        Show-Message 'Your iPhone is plugged in, but Windows can''t see its photos yet' ("Windows needs Apple's iPhone driver for that. It comes with Apple's free Apple Devices app.`n`n" +
            "1. Click Get Apple Devices below and install it from the Microsoft Store (iTunes works too).`n" +
            "2. Unplug the iPhone and plug it in again, with the iPhone unlocked.`n" +
            "3. If the iPhone asks 'Trust This Computer?', tap Trust and enter your passcode.`n" +
            "4. Click Refresh.") ([string][char]0xE8EA) -Buttons -Apple
        Set-Status 'iPhone plugged in: Apple''s driver is needed' 'Warn'
        return
    }
    if ($script:AppleConnected) {
        $body = "Your iPhone is plugged in, but it isn't sharing its photos with this PC yet.`n`n" +
            "1. Unlock your iPhone (enter your passcode).`n" +
            "2. If it asks 'Trust This Computer?', tap Trust and enter your passcode. If it asks 'Allow this device to access photos and videos?', tap Allow.`n" +
            "3. Click Refresh.`n`nStill nothing? Unplug the cable and plug it in again with the iPhone unlocked."
        Show-Message 'Unlock your iPhone and tap Trust' $body ([string][char]0xE72E) -Buttons
        Set-Status 'iPhone plugged in: unlock it and tap Trust' 'Warn'
        return
    }
    $body = "Plug your phone in with its USB cable and unlock it, then click Refresh.`n`n" +
        "iPhone: the first time, tap Trust when it asks 'Trust This Computer?'.`n" +
        "Android: swipe down from the top of the phone, tap the USB notice and choose 'File transfer'.`n`n" +
        "To bring photos in from a memory card or any other folder, click A folder..."
    Show-Message 'No phone found' $body ([string][char]0xE8EA) -Buttons
}

function Show-PhoneLocked {
    $s = $script:Source
    if ($s.Name -match 'iPhone|iPad|Apple') {
        Show-Message "Your $($s.Name) isn't sharing its photos yet" ("Windows can see your iPhone, but not its photos.`n`n" +
            "1. Unlock your iPhone (enter your passcode).`n" +
            "2. If it asks 'Trust This Computer?', tap Trust and enter your passcode. If it asks 'Allow this device to access photos and videos?', tap Allow.`n" +
            "3. Click Refresh.`n`nIf it never asks, unplug the cable and plug it in again with the iPhone unlocked.") ([string][char]0xE72E) -Buttons
        Set-Status 'Unlock your iPhone and tap Trust, then click Refresh' 'Warn'
    } else {
        Show-Message "Your $($s.Name) isn't sharing its files" ("Windows can see your phone, but not its photos.`n`n" +
            "1. Unlock the phone.`n" +
            "2. Swipe down from the top of the screen and tap the USB notice (it may say 'Charging this device via USB').`n" +
            "3. Choose 'File transfer' (or 'Transferring files').`n" +
            "4. Click Refresh.") ([string][char]0xE72E) -Buttons
        Set-Status 'Choose File transfer on the phone, then click Refresh' 'Warn'
    }
}
#endregion SOURCES

#region LIST
# ---------------------------------------------------------------------------
#  Reading the phone or folder (in the background), then the days and pictures.
# ---------------------------------------------------------------------------
function Clear-Lists {
    $ui = $script:UI
    $script:ThumbJob.Clear()
    $script:Items = New-Object 'Collections.Generic.List[PhotoImporter.MediaItem]'
    $script:Dates = New-Object 'Collections.Generic.List[PhotoImporter.DateRow]'
    $script:Day = $null
    $ui.LstDays.ItemsSource = $null
    $ui.LstThumbs.ItemsSource = $null
    $ui.TxtDayCount.Text = ''
    Update-Counts
    Update-ImportButton
}

function Start-Scan {
    $s = $script:Source
    if (-not $s -or $s.Kind -in 'None', 'Pick') { return }
    if ($script:ScanJob) { $script:ScanJob.Cancelled = $true; $script:ScanJob = $null }
    if ($script:HaveJob) { $script:HaveJob.Cancelled = $true; $script:HaveJob = $null }
    Clear-Lists
    $script:ScanJob = [PhotoImporter.Job]::Scan($s.Kind, $s.Path, (Get-SaveInto))
    $what = switch ($s.Kind) { 'Phone' { "Reading your $($s.Name)..." } 'Card' { 'Reading the memory card...' } default { 'Reading the folder...' } }
    Show-Message $what '' ([string][char]0xE895) -Reading
    Set-Status $what
}

function Complete-Scan {
    $job = $script:ScanJob
    $script:ScanJob = $null
    $listErr = [PhotoImporter.Shell]::TakeError(); if ($listErr) { Write-AppLog "Reading: $listErr" }
    $s = $script:Source
    if (-not $s -or $job.Root -ne $s.Path) { return }
    if ($job.Error) {
        Write-AppLog "Reading $($s.Label): $($job.Error)"
        Show-Message "Couldn't read your $(if ($s.Kind -eq 'Phone') { $s.Name } else { 'folder' })" "$($job.Error)`n`nCheck it's plugged in (and unlocked, for a phone), then click Refresh." ([string][char]0xE783) -Buttons
        Set-Status 'Couldn''t read it' 'Warn'
        return
    }
    $script:Existing = $job.Existing
    $script:ExistingFor = $job.SaveInto
    $script:Items = $job.Items
    $script:Dates = [PhotoImporter.Library]::Group($script:Items)
    [PhotoImporter.Library]::ApplyDone($script:Items, $script:Existing, $script:Index, $true)
    [PhotoImporter.Library]::RefreshAll($script:Dates)
    Update-SaveInfo
    Write-AppLog ("Read {0}: {1} items on {2} days (storages {3}, empty {4}, camera folders {5}); {6} already in Save into" -f $s.Label, $script:Items.Count, $script:Dates.Count, $job.Storages, $job.EmptyStorages, $job.StartFolders, $job.Have)
    if ($s.Kind -eq 'Phone' -and ($job.Storages -eq 0 -or $job.EmptyStorages -eq $job.Storages)) { Show-PhoneLocked; Update-Counts; return }
    if (-not $script:Items.Count) {
        $where = if ($s.Kind -eq 'Phone') { "on your $($s.Name)" } elseif ($s.Kind -eq 'Card') { 'on the memory card' } else { "in $($s.Path)" }
        $body = if ($s.Kind -eq 'Phone') { 'Photo Importer looks in the phone''s camera folders and its Screenshots folder. If you took photos with the phone, unlock it and click Refresh.' } else { 'It looks for photos and videos in the folder and every folder inside it.' }
        Show-Message "No photos or videos $where" $body ([string][char]0xE91B) -Buttons
        Set-Status 'Ready'
        Update-Counts
        return
    }
    Update-DayList
    $first = $null
    foreach ($r in $script:Dates) { if ($r.NewCount -gt 0) { $first = $r; break } }
    if (-not $first) { $first = $script:Dates[0] }
    $script:UI.LstDays.SelectedItem = $first
    $script:UI.LstDays.ScrollIntoView($first)
    Update-Counts
    Update-ImportButton
    $new = [PhotoImporter.Library]::CountNew($script:Items)
    Set-Status $(if ($new) { 'Ready' } else { 'Ready: everything here is already imported' })
}

function Update-DayList {
    $ui = $script:UI
    $q = $ui.TxtSearch.Text
    $rows = [PhotoImporter.Library]::Filter($script:Dates, $q)
    $sel = $ui.LstDays.SelectedItem
    $ui.LstDays.ItemsSource = $rows
    if ($sel -and $rows.Contains($sel)) { $ui.LstDays.SelectedItem = $sel }
    $total = $script:Dates.Count
    $ui.TxtDayCount.Text = if ($q.Trim()) { '{0:N0} of {1} match' -f $rows.Count, (Format-Plural $total 'day') } elseif ($total) { Format-Plural $total 'day' } else { '' }
}

function Show-Day($Row) {
    $ui = $script:UI
    if (-not $Row) { return }
    # Let the last day's thumbnails go, to keep memory down on a phone with thousands of photos.
    if ($script:Day -and $script:Day -ne $Row) { foreach ($m in $script:Day.Items) { $m.Thumb = $null } }
    $script:Day = $Row
    $ui.PanelMessage.Visibility = 'Collapsed'
    $ui.PanelDay.Visibility = 'Visible'
    $ui.TxtDayTitle.Text = $Row.Day.ToString('dddd d MMMM yyyy')
    $ui.LstThumbs.ItemsSource = $Row.Items
    $ui.LstThumbs.ScrollIntoView($Row.Items[0])
    Update-DayInfo
    $script:ThumbJob.Show($Row.Items)
    if (-not $script:HeifChecked -and ($Row.Items | Where-Object { $_.Ext -in 'HEIC', 'HEIF' } | Select-Object -First 1)) {
        $script:HeifChecked = $true
        if (-not (Test-HeifCodec)) { Set-Status 'HEIC pictures show as placeholders: Microsoft''s free HEIF Image Extensions shows them (they import either way)' }
    }
}

function Update-DayInfo {
    $r = $script:Day
    if (-not $r) { return }
    $parts = @($r.Info)
    if ($r.DoneCount) { $parts += "$($r.DoneCount) already imported" }
    $parts += "$($r.TickedCount) ticked"
    $script:UI.TxtDayInfo.Text = $parts -join "  $script:Dot  "
}

function Test-HeifCodec {
    <# Is Microsoft's HEIF Image Extensions installed (so Windows can show HEIC pictures)? #>
    try {
        $k = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages'
        return [bool](Get-ChildItem -LiteralPath $k -ErrorAction Stop | Where-Object { $_.PSChildName -like 'Microsoft.HEIFImageExtension_*' } | Select-Object -First 1)
    } catch { Write-AppLog "Couldn't check for the HEIF Image Extensions: $($_.Exception.Message)"; return $true }
}

function Update-ImportButton {
    $ui = $script:UI
    if (-not $ui) { return }
    $doneTicked = 0
    $n = if ($script:Dates) { [PhotoImporter.Library]::CountTicked($script:Dates, [ref]$doneTicked) } else { 0 }
    $ui.TxtImport.Text = if ($n -eq 0) { 'Import...' } elseif ($doneTicked -eq 0) { 'Import {0:N0} new...' -f $n } else { 'Import {0:N0}...' -f $n }
    $ui.BtnImport.IsEnabled = $n -gt 0 -and -not $script:ImportJob -and -not $script:ScanJob
    Update-DayInfo
}

function Set-AllTicks([bool]$On) {
    if (-not $script:Dates) { return }
    foreach ($r in $script:Dates) { $r.Ticked = if ($On) { $r.NewCount -gt 0 } else { $false } }
    [PhotoImporter.Library]::Bump()
}

function Switch-TileTick($Source) {
    <# A click on a picture (not on its tick box) changes its tick. #>
    $o = $Source
    while ($o -and -not ($o -is [Windows.Controls.ListBox])) {
        if ($o -is [Windows.Controls.CheckBox]) { return }
        if ($o -is [Windows.FrameworkElement] -and $o.DataContext -is [PhotoImporter.MediaItem]) { $o.DataContext.Ticked = -not $o.DataContext.Ticked; return }
        $o = if ($o -is [Windows.Media.Visual]) { [Windows.Media.VisualTreeHelper]::GetParent($o) } else { $null }
    }
}

function Update-DoneMarks {
    <# After Save into changes or the imported list is forgotten: work out again what's already imported. #>
    if (-not $script:Items -or -not $script:Items.Count) { return }
    [PhotoImporter.Library]::ApplyDone($script:Items, $script:Existing, $script:Index, $true)
    [PhotoImporter.Library]::RefreshAll($script:Dates)
    Update-Counts
    Update-ImportButton
}
#endregion LIST

#region SAVEINTO
# ---------------------------------------------------------------------------
#  Save into: blank on a new install. The first time, Photo Importer suggests
#  a Phone Photos folder in your Pictures folder; it never picks one by itself.
# ---------------------------------------------------------------------------
function Update-SaveInfo {
    $ui = $script:UI
    $p = Get-SaveInto
    $ui.TxtSaveHint.Visibility = if ($ui.TxtSaveInto.Text) { 'Collapsed' } else { 'Visible' }
    $ui.BtnClearInto.IsEnabled = [bool]$ui.TxtSaveInto.Text -and -not $script:ImportJob
    $ui.BtnOpenFolder.IsEnabled = [bool]$p
    $ui.TxtSaveInfo.Foreground = Get-Brush 'Soft'
    if (-not $p) { $ui.TxtSaveInfo.Text = 'Choose where your photos go before you import.'; return }
    $example = Join-Path $p ([PhotoImporter.Library]::FolderFor([DateTime]::Today, $script:Settings.FolderStyle))
    if (Test-Path -LiteralPath $p -PathType Container) {
        $have = if ($script:Existing -and $script:ExistingFor -eq $p) { "  $script:Dot  $(Format-Plural $script:Existing.Count 'photo or video' 'photos and videos') there already" } else { '' }
        $ui.TxtSaveInfo.Text = "Today's photos would go in $example$have"
    } else {
        $ui.TxtSaveInfo.Text = "That folder isn't there yet: it's made when you import. Today's photos would go in $example"
    }
}

function Set-SaveInto([string]$Path) {
    $Path = ([string]$Path).Trim().Trim('"')
    if ($Path) {
        $full = [Environment]::ExpandEnvironmentVariables($Path)
        if (-not [IO.Path]::IsPathRooted($full)) { Set-Status 'Save into needs a whole path, such as D:\Photos.' 'Warn'; $script:UI.TxtSaveInto.Text = [string]$script:Settings.SaveInto; return }
        $Path = $Path.TrimEnd('\'); if ($Path -match '^[A-Za-z]:$') { $Path += '\' }
    }
    if ($Path -eq [string]$script:Settings.SaveInto) { Update-SaveInfo; return }
    $script:Settings.SaveInto = $Path
    $script:Settings.FirstRunDone = $true
    Save-AppSetting
    $script:UI.TxtSaveInto.Text = $Path
    Write-AppLog "Save into: $(if ($Path) { $Path } else { '(none)' })"
    Start-HaveScan
    Update-SaveInfo
}

function Start-HaveScan {
    $script:Existing = $null
    if ($script:HaveJob) { $script:HaveJob.Cancelled = $true }
    $script:HaveJob = [PhotoImporter.Job]::ReadHave((Get-SaveInto))
}

function Complete-HaveScan {
    $job = $script:HaveJob
    $script:HaveJob = $null
    if ($job.SaveInto -ne (Get-SaveInto)) { return }
    $script:Existing = $job.Existing
    $script:ExistingFor = $job.SaveInto
    Update-DoneMarks
    Update-SaveInfo
}

function Select-SaveInto {
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = 'Pick the folder your photos and videos go into'
    $cur = Get-SaveInto
    $dlg.SelectedPath = if ($cur) { $cur } else { [Environment]::GetFolderPath('MyPictures') }
    if ($dlg.ShowDialog($script:Window) -eq 'OK' -and $dlg.SelectedPath) { Set-SaveInto $dlg.SelectedPath; return $true }
    return $false
}

function Confirm-SaveInto {
    <# The first-run question: where should your photos go? Suggests Pictures\Phone Photos; the user
       accepts it or picks another folder. Returns $true once Save into is set. #>
    $suggest = Get-SuggestedFolder
    $script:Settings.FirstRunDone = $true
    Save-AppSetting
    $ok = Show-AppMessage ("Where should your photos go?`n`n" +
        "Photo Importer copies your photos and videos into a folder on this PC, with a folder for each day inside it (such as 2026\2026-12-13). Nothing is deleted from your phone.`n`n" +
        "We suggest a Phone Photos folder in your Pictures folder:`n$suggest`n`n" +
        "You can change it any time under Save into at the bottom.") -Title 'Where your photos go' -YesText 'Use this folder' -OtherText 'Choose another...' -NoText 'Not now' -OverWindow
    if (-not $script:Window.IsVisible) { return $false }   # (the app was closed meanwhile)
    if ($ok) { Set-SaveInto $suggest; return $true }
    if ($script:MsgOther) { return (Select-SaveInto) }
    return $false
}
#endregion SAVEINTO

#region IMPORT
# ---------------------------------------------------------------------------
#  The import, in the background: a progress bar and Cancel, then a line in
#  Imports done and the list of what's been imported.
# ---------------------------------------------------------------------------
function Start-Import {
    if ($script:ImportJob -or $script:ScanJob) { return }
    $items = [PhotoImporter.Library]::Ticked($script:Dates)
    if (-not $items.Count) { Set-Status 'Tick the days or pictures to import first.' 'Warn'; return }
    if (-not (Get-SaveInto)) { if (-not (Confirm-SaveInto)) { Set-Status 'Choose where your photos go (Save into) to import.' 'Warn'; return } }
    $root = Get-SaveInto
    try { if (-not (Test-Path -LiteralPath $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null } }
    catch { [void](Show-AppMessage "Photo Importer can't make the folder $root.`n`n$($_.Exception.Message)`n`nIs the drive plugged in? Pick another folder under Save into."); return }
    if (-not $script:Existing -or $script:ExistingFor -ne $root) {
        # Save into was changed a moment ago and is still being read: read it now, so nothing is copied twice.
        $j = New-Object PhotoImporter.Job
        $script:Existing = [PhotoImporter.Scanner]::Existing($root, $j)
        $script:ExistingFor = $root
        if ($script:HaveJob) { $script:HaveJob.Cancelled = $true; $script:HaveJob = $null }
    }
    $script:ThumbJob.Clear()   # one thing at a time down the phone's cable while it copies
    $job = New-Object PhotoImporter.ImportJob
    $script:ImportJob = $job
    $script:ImportSource = $script:Source
    $script:ImportStarted = Get-Date
    $ui = $script:UI
    $ui.PanelProgress.Visibility = 'Visible'
    $ui.PrgImport.Value = 0
    $ui.BtnCancel.IsEnabled = $true
    $ui.TxtProgress.Text = "Starting the import of $(Format-Plural $items.Count 'photo or video' 'photos and videos')..."
    Set-Busy $true
    Set-Status 'Importing...'
    Write-AppLog ("Import of {0} from {1} into {2} ({3}, {4})" -f $items.Count, $script:Source.Label, $root, $script:Settings.FolderStyle, $script:Settings.AlreadyHave)
    $job.Start($items, $root, $script:Settings.FolderStyle, ($script:Settings.AlreadyHave -eq 'Contents'), $script:Existing)
}

function Update-ImportProgress {
    $job = $script:ImportJob
    $ui = $script:UI
    $pct = if ($job.TotalBytes -gt 0) { [Math]::Min(100, 100.0 * $job.Bytes / $job.TotalBytes) } elseif ($job.Total) { 100.0 * $job.Index / $job.Total } else { 0 }
    $ui.PrgImport.Value = $pct
    $sizes = if ($job.TotalBytes -gt 0) { "  $script:Dot  $([PhotoImporter.Library]::SizeText($job.Bytes)) of $([PhotoImporter.Library]::SizeText($job.TotalBytes))" } else { '' }
    $what = if ($job.Cancelled) { 'Stopping after this file...' } elseif ($job.Current) { "Copying $($job.Index) of $($job.Total): $($job.Current)" } else { 'Finishing...' }
    $ui.TxtProgress.Text = "$what$sizes  $script:Dot  $($job.Copied) copied, $($job.Skipped) already there$(if ($job.Failed) { ", $($job.Failed) couldn't be copied" })"
}

function Complete-Import {
    $job = $script:ImportJob
    $script:ImportJob = $null
    $ui = $script:UI
    $ui.PanelProgress.Visibility = 'Collapsed'
    # Mark what was copied or skipped as done, and remember it.
    $keys = @($job.Keys)
    foreach ($k in $keys) { [void]$script:Index.Add($k) }
    if ($keys.Count) {
        try { [IO.File]::AppendAllLines($script:IndexPath, [string[]]$keys, (New-Object Text.UTF8Encoding $false)) }
        catch { Write-AppLog "imported.txt couldn't be saved: $($_.Exception.Message)" }
    }
    foreach ($m in $job.Finished) { $m.Done = $true; $m.Ticked = $false }
    [PhotoImporter.Library]::RefreshAll($script:Dates)
    $rec = [ordered]@{
        When      = $script:ImportStarted.ToString('s')
        Source    = if ($script:ImportSource) { $script:ImportSource.Label } else { '' }
        Copied    = $job.Copied
        Skipped   = $job.Skipped
        Failed    = $job.Failed
        Cancelled = [bool]$job.Cancelled
        Into      = Get-SaveInto
        Folders   = @($job.Folders)
    }
    if ($job.Copied -or $job.Skipped -or $job.Failed) { Add-ImportRecord $rec }
    Set-Busy $false
    Update-Counts
    Update-SaveInfo
    $secs = [int]((Get-Date) - $script:ImportStarted).TotalSeconds
    Write-AppLog ("Import done in {0}s: {1} copied, {2} skipped, {3} failed{4}{5}" -f $secs, $job.Copied, $job.Skipped, $job.Failed, $(if ($job.Cancelled) { ', cancelled' }), $(if ($job.Error) { ", error: $($job.Error)" }))
    foreach ($p in @($job.Problems | Select-Object -First 20)) { Write-AppLog "  couldn't copy $p" }
    $summary = "$(Format-Plural $job.Copied 'photo or video' 'photos and videos') copied"
    if ($job.Skipped) { $summary += ", $($job.Skipped) already there" }
    if ($job.Failed) { $summary += ", $($job.Failed) couldn't be copied" }
    if ($job.Cancelled) { Set-Status "Cancelled: $summary." 'Warn' }
    elseif ($job.Error -or $job.Failed) { Set-Status "Finished with problems: $summary." 'Warn' }
    else { Set-Status "Done: $summary." }
    if ($job.Error -or $job.Failed) {
        $list = @($job.Problems | Select-Object -First 8) -join "`n"
        $more = if ($job.Problems.Count -gt 8) { "`n...and $($job.Problems.Count - 8) more (see the log in $script:DataDir)." } else { '' }
        $head = if ($job.Error) { "The import stopped: $($job.Error)`n`n" } else { '' }
        [void](Show-AppMessage "$head$summary.$(if ($list) { "`n`nThese couldn't be copied:`n$list$more" })`n`nClick Import again to try the rest: what was copied is skipped." -Title 'Import finished with problems')
    }
}

function Stop-Import {
    if ($script:ImportJob) { $script:ImportJob.Cancel(); $script:UI.BtnCancel.IsEnabled = $false; Update-ImportProgress }
}
#endregion IMPORT

#region HISTORY
# ---------------------------------------------------------------------------
#  Imports done: history.json, newest first.
# ---------------------------------------------------------------------------
function New-HistoryRow($Rec) {
    $row = New-Object PhotoImporter.HistoryRow
    $row.Data = $Rec
    $when = [datetime]::MinValue
    [void][datetime]::TryParse([string]$Rec.When, $script:Inv, [Globalization.DateTimeStyles]::None, [ref]$when)
    $row.Title = '{0}  {1}  {2}' -f $when.ToString('ddd d MMM yyyy, HH:mm'), $script:Dot, $Rec.Source
    $folders = @($Rec.Folders | Where-Object { $_ })
    $bits = @("$([int]$Rec.Copied) copied")
    if ([int]$Rec.Skipped) { $bits += "$([int]$Rec.Skipped) already there" }
    if ([int]$Rec.Failed) { $bits += "$([int]$Rec.Failed) not copied" }
    if ($Rec.Cancelled) { $bits += 'cancelled' }
    $bits += if ($folders.Count -eq 1) { 'into ' + $folders[0] } elseif ($folders.Count) { "into $($folders.Count) folders in $($Rec.Into)" } else { "Save into: $($Rec.Into)" }
    $row.Info = $bits -join ", "
    $row.Folder = if ($folders.Count -eq 1) { $folders[0] } else { [string]$Rec.Into }
    $row.Tip = if ($folders.Count) { ($folders | Select-Object -First 25) -join "`n" } else { [string]$Rec.Into }
    return $row
}

function Import-History {
    $script:HistoryRows = New-Object 'Collections.ObjectModel.ObservableCollection[PhotoImporter.HistoryRow]'
    if (-not (Test-Path -LiteralPath $script:HistoryPath)) { return }
    try {
        $recs = @(Get-Content -LiteralPath $script:HistoryPath -Raw -Encoding UTF8 | ConvertFrom-Json)
        foreach ($r in $recs) { if ($r) { $script:HistoryRows.Add((New-HistoryRow $r)) } }
    } catch { Write-AppLog "history.json couldn't be read: $($_.Exception.Message)" }
}

function Save-History {
    try {
        $recs = @($script:HistoryRows | ForEach-Object { $_.Data })
        ConvertTo-Json -InputObject $recs -Depth 4 | Set-Content -LiteralPath $script:HistoryPath -Encoding UTF8
    } catch { Write-AppLog "history.json couldn't be saved: $($_.Exception.Message)" }
}

function Add-ImportRecord($Rec) {
    $script:HistoryRows.Insert(0, (New-HistoryRow ([pscustomobject]$Rec)))
    while ($script:HistoryRows.Count -gt 200) { $script:HistoryRows.RemoveAt($script:HistoryRows.Count - 1) }
    Save-History
    Update-HistoryEmpty
}

function Update-HistoryEmpty {
    $ui = $script:UI
    $ui.TxtNoHistory.Visibility = if ($script:HistoryRows.Count) { 'Collapsed' } else { 'Visible' }
    $ui.BtnHistOpen.IsEnabled = [bool]$ui.LstHistory.SelectedItem
}

function Open-Folder([string]$Path) {
    if ($Path -and (Test-Path -LiteralPath $Path -PathType Container)) { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$Path`"" }
    elseif ($Path) { Set-Status "That folder isn't there any more: $Path" 'Warn' }
}
#endregion HISTORY

function Invoke-Tick {
    <# The window's timer: looks at the background jobs and the ticks. #>
    if ($script:DeviceJob -and $script:DeviceJob.Done) { Complete-DeviceSearch }
    $sj = $script:ScanJob
    if ($sj) {
        if ($sj.Done) { Complete-Scan }
        elseif ($sj.Phase -eq 'have') { $script:UI.TxtMsgBody.Text = "Found $(Format-Plural $sj.Found 'photo or video' 'photos and videos'). Checking which you already have in Save into ($('{0:N0}' -f $sj.Have) so far)..."; $script:UI.TxtMsgBody.Visibility = 'Visible' }
        elseif ($sj.Found) { $script:UI.TxtMsgBody.Text = "$(Format-Plural $sj.Found 'photo or video' 'photos and videos') found so far..."; $script:UI.TxtMsgBody.Visibility = 'Visible'; $script:UI.TxtMsgBody.TextAlignment = 'Center' }
    }
    if ($script:HaveJob -and $script:HaveJob.Done) { Complete-HaveScan }
    if ($script:ImportJob) { if ($script:ImportJob.Done) { Complete-Import } else { Update-ImportProgress } }
    $v = [PhotoImporter.Library]::TickVersion
    if ($v -ne $script:LastTick) { $script:LastTick = $v; Update-ImportButton }
}
#endregion SCREEN


# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"   # name and version, so the title bar always shows which build is running
    $area = [Windows.SystemParameters]::WorkArea
    $window.MinWidth  = [Math]::Min($window.MinWidth, $area.Width)    # small screens: the window may get smaller than usual
    $window.MinHeight = [Math]::Min($window.MinHeight, $area.Height)
    $window.Width  = [Math]::Min($area.Width, 1780)
    $window.Height = [Math]::Min($area.Height, 1180)
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4 -and -not ($saved[2] -eq '1620' -and $saved[3] -eq '1080')) {   # 1620 x 1080 was the first size: open at the new, bigger size instead
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge $window.MinWidth -and $ht -ge $window.MinHeight -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            # Never wider or taller than the screens, and never hanging off the right or bottom.
            $wd = [Math]::Min($wd, $vs); $ht = [Math]::Min($ht, $vh)
            if ($l + $wd -gt $vl + $vs) { $l = $vl + $vs - $wd }
            if ($tp + $ht -gt $vt + $vh) { $tp = $vt + $vh - $ht }
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    if ($script:AppIcon) { $window.Icon = $script:AppIcon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'CmbSource', 'BtnRefresh', 'BtnImport', 'TxtImport', 'BtnSettings', 'BtnHelp', 'BtnAbout', 'TxtCounts', 'TxtStatusDot', 'TxtStatus',
                   'PanelProgress', 'BtnCancel', 'TxtProgress', 'PrgImport', 'PanelBelow', 'PanelOptions', 'TxtSaveInto', 'TxtSaveHint', 'BtnOpenFolder', 'BtnBrowse', 'BtnClearInto', 'TxtSaveInfo',
                   'CmbStyle', 'CmbHave', 'CmbAfter', 'BtnHistOpen', 'LstHistory', 'MnuHistOpen', 'MnuHistRemove', 'TxtNoHistory',
                   'BtnAllNew', 'BtnNone', 'BtnClearSearch', 'TxtSearch', 'TxtSearchHint', 'TxtDayCount', 'LstDays',
                   'PanelDay', 'BtnDayAll', 'BtnDayNone', 'TxtDayTitle', 'TxtDayInfo', 'LstThumbs',
                   'PanelMessage', 'TxtMsgGlyph', 'TxtMsgTitle', 'TxtMsgBody', 'PrgReading', 'PanelMsgButtons', 'BtnMsgRefresh', 'BtnMsgApple', 'BtnMsgFolder') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Photo-Importer.png'

    # What's kept between runs.
    $script:Index = [PhotoImporter.Library]::LoadKeys($script:IndexPath)
    $script:ThumbJob = New-Object PhotoImporter.ThumbJob
    $script:Source = $null
    $script:Existing = $null
    $script:LastTick = -1
    Clear-Lists
    Import-History
    $ui.LstHistory.ItemsSource = $script:HistoryRows

    # Folders: four ways of naming the folder for each day, shown with today's date.
    $today = [DateTime]::Today
    foreach ($st in @(@('YearYMD', 'A folder for each year, then each day'), @('YMD', 'A folder for each day'), @('DMonY', 'A folder for each day'), @('YMonth', 'A folder for each year, then each month'))) {
        $ci = New-Object Windows.Controls.ComboBoxItem
        $ci.Tag = $st[0]
        $ci.Content = [PhotoImporter.Library]::FolderFor($today, $st[0]).Replace('\', '  \  ')
        $ci.ToolTip = $st[1]
        [void]$ui.CmbStyle.Items.Add($ci)
    }
    $script:Loading = $true
    foreach ($ci in $ui.CmbStyle.Items) { if ($ci.Tag -eq $script:Settings.FolderStyle) { $ui.CmbStyle.SelectedItem = $ci } }
    foreach ($ci in $ui.CmbHave.Items) { if ($ci.Tag -eq $script:Settings.AlreadyHave) { $ui.CmbHave.SelectedItem = $ci } }
    $ui.TxtSaveInto.Text = [string]$script:Settings.SaveInto
    $script:Loading = $false
    Update-SaveInfo

    # Top and bottom buttons.
    $ui.BtnRefresh.Add_Click({ Invoke-Safely { Start-DeviceSearch } })
    $ui.BtnMsgRefresh.Add_Click({ Invoke-Safely { Start-DeviceSearch } })
    $ui.BtnMsgFolder.Add_Click({ Invoke-Safely { Select-FolderSource } })
    $ui.BtnMsgApple.Add_Click({ Start-Process 'https://apps.microsoft.com/detail/9NP83LWLPZ9K' })
    $ui.BtnImport.Add_Click({ Invoke-Safely { Start-Import } })
    $ui.BtnCancel.Add_Click({ Stop-Import })
    $ui.BtnSettings.Add_Click({ Invoke-Safely { Show-Settings } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })
    $ui.CmbSource.Add_SelectionChanged({
            if ($script:SourceLoading -or -not $ui.CmbSource.SelectedItem) { return }
            Invoke-Safely { Select-Source $ui.CmbSource.SelectedItem }
        })

    # The days: search, ticks and picking one.
    $ui.TxtSearch.Add_TextChanged({
            $ui.BtnClearSearch.IsEnabled = [bool]$ui.TxtSearch.Text
            $ui.TxtSearchHint.Visibility = if ($ui.TxtSearch.Text) { 'Collapsed' } else { 'Visible' }
            Invoke-Safely { Update-DayList }
        })
    $ui.TxtSearch.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Escape' -and $ui.TxtSearch.Text) { $e.Handled = $true; $ui.TxtSearch.Clear() } })
    $ui.BtnClearSearch.Add_Click({ $ui.TxtSearch.Clear(); [void]$ui.TxtSearch.Focus() })
    $ui.LstDays.Add_SelectionChanged({ if ($ui.LstDays.SelectedItem) { Invoke-Safely { Show-Day $ui.LstDays.SelectedItem } } })
    $ui.BtnAllNew.Add_Click({ Set-AllTicks $true })
    $ui.BtnNone.Add_Click({ Set-AllTicks $false })
    $ui.BtnDayAll.Add_Click({ if ($script:Day) { $script:Day.Ticked = $true } })
    $ui.BtnDayNone.Add_Click({ if ($script:Day) { $script:Day.Ticked = $false } })
    $ui.LstThumbs.AddHandler([Windows.UIElement]::MouseLeftButtonUpEvent, [Windows.Input.MouseButtonEventHandler] { param($s, $e) Switch-TileTick $e.OriginalSource }, $true)

    # Save into, Folders, Already have.
    $ui.TxtSaveInto.Add_TextChanged({ $ui.TxtSaveHint.Visibility = if ($ui.TxtSaveInto.Text) { 'Collapsed' } else { 'Visible' }; $ui.BtnClearInto.IsEnabled = [bool]$ui.TxtSaveInto.Text })
    $ui.TxtSaveInto.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Enter') { $e.Handled = $true; Invoke-Safely { Set-SaveInto $ui.TxtSaveInto.Text } } elseif ($e.Key -eq 'Escape') { $e.Handled = $true; $ui.TxtSaveInto.Text = [string]$script:Settings.SaveInto } })
    $ui.TxtSaveInto.Add_LostKeyboardFocus({ if ($ui.TxtSaveInto.Text -ne [string]$script:Settings.SaveInto) { Invoke-Safely { Set-SaveInto $ui.TxtSaveInto.Text } } })
    $ui.BtnClearInto.Add_Click({ $ui.TxtSaveInto.Clear(); Invoke-Safely { Set-SaveInto '' }; [void]$ui.TxtSaveInto.Focus() })
    $ui.BtnBrowse.Add_Click({ Invoke-Safely { [void](Select-SaveInto) } })
    $ui.BtnOpenFolder.Add_Click({ $p = Get-SaveInto; if ($p -and -not (Test-Path -LiteralPath $p)) { Set-Status "The folder $p is made when you import." } else { Open-Folder $p } })
    $ui.CmbStyle.Add_SelectionChanged({ if ($script:Loading -or -not $ui.CmbStyle.SelectedItem) { return }; $script:Settings.FolderStyle = [string]$ui.CmbStyle.SelectedItem.Tag; Save-AppSetting; Update-SaveInfo })
    $ui.CmbHave.Add_SelectionChanged({ if ($script:Loading -or -not $ui.CmbHave.SelectedItem) { return }; $script:Settings.AlreadyHave = [string]$ui.CmbHave.SelectedItem.Tag; Save-AppSetting })

    # Imports done.
    $ui.LstHistory.Add_SelectionChanged({ Update-HistoryEmpty })
    $ui.LstHistory.Add_MouseDoubleClick({ if ($ui.LstHistory.SelectedItem) { Open-Folder $ui.LstHistory.SelectedItem.Folder } })
    $ui.LstHistory.Add_ContextMenuOpening({ param($s, $e) if (-not $ui.LstHistory.SelectedItem) { $e.Handled = $true } })
    $ui.BtnHistOpen.Add_Click({ if ($ui.LstHistory.SelectedItem) { Open-Folder $ui.LstHistory.SelectedItem.Folder } })
    $ui.MnuHistOpen.Add_Click({ if ($ui.LstHistory.SelectedItem) { Open-Folder $ui.LstHistory.SelectedItem.Folder } })
    $ui.MnuHistRemove.Add_Click({ $r = $ui.LstHistory.SelectedItem; if ($r) { [void]$script:HistoryRows.Remove($r); Save-History; Update-HistoryEmpty } })

    # Keys: Ctrl+I import, F5 refresh, F1 Help.
    $window.Add_PreviewKeyDown({
            param($s, $e)
            if (-not $window.Content.IsEnabled) { return }   # (the first-start question is open)
            if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help; return }
            if ($e.Key -eq 'F5') { $e.Handled = $true; Invoke-Safely { Start-DeviceSearch }; return }
            if ($e.Key -eq 'I' -and [Windows.Input.Keyboard]::Modifiers -eq [Windows.Input.ModifierKeys]::Control) { $e.Handled = $true; Invoke-Safely { Start-Import } }
        })

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Add_Tick({ try { Invoke-Tick } catch { Write-AppLog "Tick: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" } })

    $window.Add_ContentRendered({
            Invoke-Safely {
                Update-HistoryEmpty
                $timer.Start()
                Start-DeviceSearch
                if (-not (Get-SaveInto) -and -not $script:Settings.FirstRunDone) { [void](Confirm-SaveInto) }
            }
        })
    $window.Add_Closing({
            param($s, $e)
            if ($script:WorkClosed) { return }   # (Windows is shutting down: already stopped and saved)
            if ($script:ImportJob -and -not $script:ImportJob.Done -and -not $script:CloseRequest.Ending) {
                $script:AskingToClose = $true
                try { $stop = Show-AppMessage 'An import is still running. Stop it and close? What''s been copied so far is kept, and the rest is offered again next time.' -YesText 'Stop and close' -NoText 'Keep importing' }
                finally { $script:AskingToClose = $false }
                if (-not $stop) { $e.Cancel = $true; return }
            }
            Close-AppWork
        })
    Register-CloseRequest $window
    function Close-AppWork {
        <# Closing for good: stops an import (after the file it's copying; what's copied is kept), remembers
           the window and saves. Also run when Windows shuts down, with no question. #>
        $script:WorkClosed = $true
        if ($script:ImportJob -and -not $script:ImportJob.Done) {
            $script:ImportJob.Cancel()
            $until = (Get-Date).AddSeconds(5)
            while (-not $script:ImportJob.Done -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 100 }
            if ($script:ImportJob.Done) { Complete-Import }
        }
        $b = $window.RestoreBounds
        if ($b.Width -gt 0 -and $b.Height -gt 0) {
            $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
        }
        Save-AppSetting
        $timer.Stop()
    }
    if ($env:PI_SELFTEST -and (Test-Path -LiteralPath $env:PI_SELFTEST)) { . $env:PI_SELFTEST }   # tests only (tools\Test-Start.ps1, not in the release)
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void](Show-AppMessage "$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath" -Owner $null)
    exit 1
}
