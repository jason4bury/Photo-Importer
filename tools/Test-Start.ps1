<#
    Test start (not in the release). Make made-up samples first with tools\New-TestPhotos.ps1, then run from
    Source with an empty test data folder:
        $env:PI_SELFTEST = (Resolve-Path .\tools\Test-Start.ps1); $env:PI_DATA_DIR = '<an empty test data folder>'
        $env:PI_TEST_ROOT = '<the folder New-TestPhotos.ps1 made>'
        powershell -NoProfile -STA -File .\src\Photo-Importer.ps1
    Dot-sourced by the app just before its window shows. Checks the date reader (JPEG EXIF, HEIC Exif item,
    MP4 header, a PNG with no date) and the folder names; reads the Camera folder, ticks and searches;
    imports into <root>\Photos and checks every file landed in the folder for its day; reads it again and
    checks nothing is offered twice; checks "same name and size" and "check the contents"; reads the folder
    through the Windows shell (the way a phone is read) and checks the copies are byte for byte the same;
    reads the pretend phone (DCIM\100APPLE, 101APPLE, Pictures\Screenshots) and an empty, "locked" one;
    cancels an import; saves pictures of the window and the dialogs to the data folder; logs what happened
    (TEST lines in the log), then closes. Set PI_TEST_KEEP=1 to leave the window open at the end.
#>
$script:TestT0 = Get-Date
$script:TestFails = 0
$script:TestRoot = $env:PI_TEST_ROOT
function Test-Check([string]$What, [bool]$Ok, [string]$Detail = '') {
    $script:TestFails += [int](-not $Ok)
    Write-AppLog ("TEST {0}: {1}{2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $What, $(if ($Detail) { " ($Detail)" } else { '' }))
}
function Save-TestShot([string]$Name) {
    $script:Window.UpdateLayout()
    $c = $script:Window.Content
    $w = [int]$c.ActualWidth; $h = [int]$c.ActualHeight
    $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap $w, $h, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($c)
    $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [IO.File]::Create((Join-Path $script:DataDir $Name)); $enc.Save($fs); $fs.Close()
    Write-AppLog "TEST picture saved: $Name"
}
function Show-TestDialog([scriptblock]$Open, [string]$Name) {
    <# Opens a dialog, saves a picture of it a second later and closes it. #>
    $script:TestShotName = $Name
    $dt = New-Object Windows.Threading.DispatcherTimer
    $dt.Interval = [TimeSpan]::FromMilliseconds(900)
    $dt.Add_Tick({
            $this.Stop()
            try {
                $w = @($script:Window.OwnedWindows)[0]
                $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$w.ActualWidth), ([int]$w.ActualHeight), 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
                $rtb.Render($w)
                $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
                $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
                $fs = [IO.File]::Create((Join-Path $script:DataDir $script:TestShotName)); $enc.Save($fs); $fs.Close()
                Test-Check "Dialog opens: $script:TestShotName" $true $w.Title
                $w.Close()
            } catch { Test-Check "Dialog opens: $script:TestShotName" $false $_.Exception.Message }
        })
    $dt.Start()
    try { & $Open } catch { Test-Check "Dialog opens: $Name" $false $_.Exception.Message }
}
function Get-ExifTaken([string]$Path) {
    <# The date taken, read the other way (System.Drawing), to check the app's own reader against. #>
    Add-Type -AssemblyName System.Drawing
    $img = [Drawing.Image]::FromFile($Path)
    try { $t = [Text.Encoding]::ASCII.GetString($img.GetPropertyItem(0x9003).Value).Trim([char]0); return [datetime]::ParseExact($t, 'yyyy:MM:dd HH:mm:ss', $null) }
    finally { $img.Dispose() }
}
function Get-MediaFiles([string]$Folder) { @(Get-ChildItem -LiteralPath $Folder -Recurse -File | Where-Object { [PhotoImporter.Library]::IsMedia($_.Name) }) }
function Wait-Idle { return (-not $script:ScanJob -and -not $script:ImportJob -and -not $script:HaveJob -and -not $script:DeviceJob) }

$script:Camera = Join-Path $script:TestRoot 'Camera'
$script:Out1 = Join-Path $script:TestRoot 'Photos'
$script:Out2 = Join-Path $script:TestRoot 'Photos via shell'
$script:Out3 = Join-Path $script:TestRoot 'Photos cancelled'

$script:TestSteps = @(
    {   # The date reader and folder names.
        $jpg = Join-Path $script:Camera 'IMG_1001.JPG'
        $want = Get-ExifTaken $jpg
        $got = [PhotoImporter.DateReader]::Read($jpg)
        Test-Check 'JPEG date taken (EXIF)' ($got -eq $want) "$got"
        $heic = [PhotoImporter.DateReader]::Read((Join-Path $script:Camera 'IMG_2001.HEIC'))
        Test-Check 'HEIC date taken (Exif item)' ($null -ne $heic -and $heic.Hour -eq 11) "$heic"
        $mp4 = Join-Path $script:Camera 'VID_0001.MP4'
        if (Test-Path -LiteralPath $mp4) {
            $m = [PhotoImporter.DateReader]::Read($mp4)
            Test-Check 'MP4 date taken (movie header)' ($null -ne $m -and [Math]::Abs(($m - (Get-Item $mp4).LastWriteTime.AddDays(-5)).TotalSeconds) -lt 2) "$m"
        }
        Test-Check 'PNG with no date gives none' ($null -eq [PhotoImporter.DateReader]::Read((Join-Path $script:Camera 'Drawing.png')))
        $d = Get-Date '2026-12-13'
        Test-Check 'Folders: 2026\2026-12-13' ([PhotoImporter.Library]::FolderFor($d, 'YearYMD') -eq '2026\2026-12-13')
        Test-Check 'Folders: 2026-12-13' ([PhotoImporter.Library]::FolderFor($d, 'YMD') -eq '2026-12-13')
        Test-Check 'Folders: 13 Dec 2026' ([PhotoImporter.Library]::FolderFor($d, 'DMonY') -match '^13 \S+ 2026$') ([PhotoImporter.Library]::FolderFor($d, 'DMonY'))
        Test-Check 'Folders: 2026\12 - December' ([PhotoImporter.Library]::FolderFor($d, 'YMonth') -match '^2026\\12 - \S+$') ([PhotoImporter.Library]::FolderFor($d, 'YMonth'))
        Test-Check 'Save into starts blank' (-not (Get-SaveInto))
        Test-Check 'Suggested folder is in Pictures' ((Get-SuggestedFolder) -eq (Join-Path ([Environment]::GetFolderPath('MyPictures')) 'Phone Photos')) (Get-SuggestedFolder)
        Write-AppLog ("TEST window {0:0} x {1:0} at {2:0},{3:0}" -f $script:Window.ActualWidth, $script:Window.ActualHeight, $script:Window.Left, $script:Window.Top)
        Save-TestShot 'test-start.png'
        return $true
    },
    { if (-not (Wait-Idle)) { return $false }; Set-SaveInto $script:Out1; Select-Source (New-Source 'Folder' $script:Camera $script:Camera "Folder: $script:Camera") -Force; return $true },
    {   # The folder has been read.
        if (-not (Wait-Idle)) { return $false }
        $files = Get-MediaFiles $script:Camera
        Test-Check 'Every photo and video in the folder is listed' ($script:Items.Count -eq $files.Count) "$($script:Items.Count) of $($files.Count)"
        Test-Check 'Grouped by day' ($script:Dates.Count -ge 5) "$($script:Dates.Count) days"
        $png = $script:Items | Where-Object Name -eq 'Drawing.png'
        Test-Check 'No date inside: the file date is used' ($png -and $png.Taken.Date -eq (Get-Date '2026-03-14')) "$($png.Taken)"
        $n = 0; $total = [PhotoImporter.Library]::CountTicked($script:Dates, [ref]$n)
        Test-Check 'Everything new is ticked' ($total -eq $script:Items.Count) "$total"
        Test-Check 'Import button counts them' ($script:UI.TxtImport.Text -eq ('Import {0:N0} new...' -f $total)) $script:UI.TxtImport.Text
        Test-Check 'A day is on show with its pictures' ($script:Day -and $script:UI.LstThumbs.Items.Count -eq $script:Day.Count) "$($script:UI.LstThumbs.Items.Count)"
        $script:UI.TxtSearch.Text = '2026-03-14'
        Test-Check 'Search finds a day' (@($script:UI.LstDays.ItemsSource).Count -eq 1) "$(@($script:UI.LstDays.ItemsSource).Count)"
        $script:UI.TxtSearch.Clear()
        # Leave the newest day out of the first import.
        $script:LeftOut = $script:Dates[0]
        $script:LeftOut.Ticked = $false
        $script:WantFirst = $total - $script:LeftOut.Count
        Test-Check 'Unticking a day' ($script:LeftOut.Ticked -eq $false) "$($script:LeftOut.Label)"
        $script:LstDaysCheck = $script:UI.LstDays.SelectedItem
        return $true
    },
    { Save-TestShot 'test-list.png'; Start-Import; Test-Check 'Import starts' ([bool]$script:ImportJob); return $true },
    {   # The first import.
        if ($script:ImportJob) { $script:SawProgress = $script:SawProgress -or $script:UI.PanelProgress.Visibility -eq 'Visible'; return $false }
        $copied = Get-MediaFiles $script:Out1
        Test-Check 'First import copies the ticked ones' ($copied.Count -eq $script:WantFirst) "$($copied.Count) of $script:WantFirst"
        $wrong = @()
        foreach ($m in $script:Items) {
            if ($m.Day -eq $script:LeftOut) { continue }
            $p = Join-Path (Join-Path $script:Out1 ([PhotoImporter.Library]::FolderFor($m.Taken, 'YearYMD'))) $m.Name
            if (-not (Test-Path -LiteralPath $p)) { $wrong += $m.Name }
        }
        Test-Check 'Each one is in the folder for its day' ($wrong.Count -eq 0) ($wrong -join ', ')
        Test-Check 'No temp folder or .part files left' (-not (Test-Path -LiteralPath (Join-Path $script:Out1 '.photo-importer-temp')) -and -not (Get-ChildItem -LiteralPath $script:Out1 -Recurse -Filter '*.part'))
        Test-Check 'Listed in Imports done' ($script:HistoryRows.Count -eq 1) $(if ($script:HistoryRows.Count) { $script:HistoryRows[0].Info })
        Test-Check 'imported.txt written' ((Get-Content -LiteralPath $script:IndexPath).Count -eq $script:WantFirst)
        Test-Check 'Imported ones are done, the day left out is not' (($script:Items | Where-Object { -not $_.Done }).Count -eq $script:LeftOut.Count)
        Test-Check 'Import button counts the rest' ($script:UI.TxtImport.Text -eq 'Import...') $script:UI.TxtImport.Text
        Start-Scan
        return $true
    },
    {   # Read again: only the day left out is new.
        if (-not (Wait-Idle)) { return $false }
        $new = [PhotoImporter.Library]::CountNew($script:Items)
        Test-Check 'Reading again offers only what is new' ($new -eq $script:LeftOut.Count) "$new new"
        Test-Check 'Status bar counts' ($script:UI.TxtCounts.Text -eq ('{0:N0} new of {1:N0} in the folder' -f $new, $script:Items.Count)) $script:UI.TxtCounts.Text
        $done = $script:Dates | Where-Object { $_.AllDone } | Select-Object -First 1
        Test-Check 'Imported days say N done' ($done -and $done.DoneText -eq "$($done.Count) done") "$($done.DoneText)"
        Save-TestShot 'test-second-read.png'
        Start-Import
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        $all = Get-MediaFiles $script:Out1
        Test-Check 'Second import brings in the rest, nothing twice' ($all.Count -eq $script:Items.Count) "$($all.Count) of $($script:Items.Count)"
        Test-Check 'Nothing left to import' ([PhotoImporter.Library]::CountNew($script:Items) -eq 0)
        # Same name and size, different contents: a second folder with IMG_1001.JPG changed by one byte.
        $script:Camera2 = Join-Path $script:TestRoot 'Camera2'
        New-Item -ItemType Directory -Path $script:Camera2 -Force | Out-Null
        $b = [IO.File]::ReadAllBytes((Join-Path $script:Camera 'IMG_1001.JPG')); $b[$b.Length - 10] = $b[$b.Length - 10] -bxor 0x55
        [IO.File]::WriteAllBytes((Join-Path $script:Camera2 'IMG_1001.JPG'), $b)
        Copy-Item -LiteralPath (Join-Path $script:Camera 'IMG_1002.JPG') -Destination $script:Camera2
        Select-Source (New-Source 'Folder' $script:Camera2 $script:Camera2 "Folder: $script:Camera2") -Force
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        Test-Check 'Same name and size counts as done' (($script:Items | Where-Object Done).Count -eq 2)
        foreach ($m in $script:Items) { $m.Ticked = $true }
        Start-Import
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        $h = $script:HistoryRows[0].Data
        Test-Check 'Same name and size: skipped' ([int]$h.Skipped -eq 2 -and [int]$h.Copied -eq 0) $script:HistoryRows[0].Info
        $script:Settings.AlreadyHave = 'Contents'
        foreach ($m in $script:Items) { $m.Ticked = $true }
        Start-Import
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        $h = $script:HistoryRows[0].Data
        $two = Get-ChildItem -LiteralPath $script:Out1 -Recurse -Filter 'IMG_1001 (2).JPG'
        Test-Check 'Check the contents: a different photo is copied with (2)' ([int]$h.Copied -eq 1 -and [int]$h.Skipped -eq 1 -and $two) $script:HistoryRows[0].Info
        $script:Settings.AlreadyHave = 'NameSize'
        # Through the Windows shell (the way a phone is read), into another folder.
        $script:Index.Clear()
        Set-SaveInto $script:Out2
        Select-Source (New-Source 'Shell' $script:Camera $script:Camera "Shell: $script:Camera") -Force
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        $files = Get-MediaFiles $script:Camera
        Test-Check 'Read through the shell: all listed' ($script:Items.Count -eq $files.Count) "$($script:Items.Count) of $($files.Count)"
        $jpg = $script:Items | Where-Object Name -eq 'IMG_1001.JPG'
        Test-Check 'Shell gives the date taken' ($jpg -and $jpg.Taken -eq (Get-ExifTaken (Join-Path $script:Camera 'IMG_1001.JPG'))) "$($jpg.Taken)"
        Test-Check 'Shell gives the size' ($jpg -and $jpg.Size -eq (Get-Item (Join-Path $script:Camera 'IMG_1001.JPG')).Length) "$($jpg.Size)"
        Start-Import
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        $copies = Get-MediaFiles $script:Out2
        Test-Check 'Copied off through the shell (as from a phone)' ($copies.Count -eq $script:Items.Count) "$($copies.Count)"
        $bad = 0
        foreach ($c in $copies) {
            $src = Get-ChildItem -LiteralPath $script:Camera -Recurse -Filter $c.Name | Select-Object -First 1
            if (-not $src -or [PhotoImporter.ImportJob]::Hash($src.FullName) -ne [PhotoImporter.ImportJob]::Hash($c.FullName)) { $bad++ }
        }
        Test-Check 'Shell copies are byte for byte the same' ($bad -eq 0) "$bad differ"
        $png = Get-ChildItem -LiteralPath $script:Out2 -Recurse -Filter 'Drawing.png' | Select-Object -First 1
        Test-Check 'Shell copy goes in the folder for its file date' ($png -and $png.DirectoryName -like '*2026-03-14') "$($png.DirectoryName)"
        # A pretend phone: DCIM\100APPLE, 101APPLE and Pictures\Screenshots, but not Music.
        Select-Source (New-Source 'Phone' 'Test iPhone' (Join-Path $script:TestRoot 'Phone') 'Test iPhone') -Force
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        $names = @($script:Items | ForEach-Object Name | Sort-Object)
        Test-Check 'Phone: camera folders and screenshots are read' ($names.Count -eq 9 -and $names -contains 'IMG_0001.HEIC' -and $names -contains 'IMG_0007.JPG' -and $names -contains 'Screenshot_1.png') ($names -join ', ')
        Test-Check 'Phone: HEIC and MOV are listed' (($script:Items | Where-Object { $_.Ext -in 'HEIC', 'MOV' }).Count -eq 2)
        $mov = $script:Items | Where-Object Ext -eq 'MOV'
        Test-Check 'Phone: videos are marked' ($mov -and $mov.IsVideo)
        $script:UI.LstDays.SelectedItem = ($script:Dates | Where-Object { $_.Items | Where-Object Ext -eq 'HEIC' } | Select-Object -First 1)
        return $true
    },
    { Save-TestShot 'test-phone.png'; return $true },
    {
        # A newer iPhone: month folders (202509_a) under Internal Storage, no DCIM folder.
        Select-Source (New-Source 'Phone' 'New iPhone' (Join-Path $script:TestRoot 'New iPhone') 'New iPhone') -Force
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        $names = @($script:Items | ForEach-Object Name | Sort-Object)
        Test-Check 'iPhone month folders (no DCIM) are read' ($names.Count -eq 3 -and $names -contains 'IMG_3003.HEIC') ($names -join ', ')
        # Which way up: read from the file through a shell stream, as for a phone.
        $upright = Join-Path $script:TestRoot 'New iPhone\Internal Storage\202509_a\IMG_3002.JPG'
        $plain = Join-Path $script:TestRoot 'New iPhone\Internal Storage\202509_a\IMG_3001.JPG'
        $s1 = [PhotoImporter.Shell]::ReadAll($upright); $t1 = [PhotoImporter.DateReader]::Turn($s1, 'JPG'); $s1.Dispose()
        $s2 = [PhotoImporter.Shell]::ReadAll($plain); $t2 = [PhotoImporter.DateReader]::Turn($s2, 'JPG'); $s2.Dispose()
        Test-Check 'Orientation read through a shell stream' ($t1 -eq 6 -and $t2 -eq 0) "turned $t1, plain $t2"
        $s3 = [PhotoImporter.Shell]::ReadAll($upright); $len3 = $s3.Length; $d3 = [PhotoImporter.DateReader]::Turn($s3, 'JPG'); $s3.Dispose()
        Test-Check 'Whole-file read gives the whole file' ($len3 -eq (Get-Item -LiteralPath $upright).Length -and $d3 -eq 6) "$len3 bytes"
        $b = [PhotoImporter.Shell]::Thumb($upright, 256)
        $u = [PhotoImporter.ThumbJob].GetMethod('Upright', [Reflection.BindingFlags]'NonPublic,Static').Invoke($null, [object[]]@($b, 6))
        Test-Check 'A turned thumbnail swaps width and height' ($b -and $u.PixelWidth -eq $b.PixelHeight -and $u.PixelHeight -eq $b.PixelWidth) "$($b.PixelWidth)x$($b.PixelHeight) -> $($u.PixelWidth)x$($u.PixelHeight)"
        return $true
    },
    {
        # A phone that shows no storage (a locked iPhone): a plain-words message.
        $empty = Join-Path $script:TestRoot 'Locked iPhone'
        New-Item -ItemType Directory -Path (Join-Path $empty 'Internal Storage') -Force | Out-Null
        Select-Source (New-Source 'Phone' 'Apple iPhone' $empty 'Apple iPhone') -Force
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        Test-Check 'Locked iPhone: says unlock and Trust' ($script:UI.PanelMessage.Visibility -eq 'Visible' -and $script:UI.TxtMsgBody.Text -match 'Trust') $script:UI.TxtMsgTitle.Text
        Save-TestShot 'test-locked.png'
        $script:AppleConnected = $true; $script:AppleDriver = $false; Show-NoPhone
        Test-Check 'No Apple driver: says so and offers Apple Devices' ($script:UI.BtnMsgApple.Visibility -eq 'Visible')
        Save-TestShot 'test-no-driver.png'
        $script:AppleConnected = $false; Show-NoPhone
        Save-TestShot 'test-no-phone.png'
        # Cancel part-way.
        Set-SaveInto $script:Out3
        $script:Index.Clear()
        Select-Source (New-Source 'Folder' $script:Camera $script:Camera "Folder: $script:Camera") -Force
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        Start-Import; Stop-Import
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        $h = $script:HistoryRows[0].Data
        $got = (Get-MediaFiles $script:Out3).Count
        Test-Check 'Cancel stops it' ($script:UI.TxtStatus.Text -like 'Cancelled*' -and $got -lt $script:Items.Count) "$got copied: $($script:UI.TxtStatus.Text)"
        Test-Check 'Cancel leaves no .part files' (-not (Get-ChildItem -LiteralPath $script:Out3 -Recurse -Force -Filter '*.part'))
        Test-Check 'Cancel: what was not copied is still new' ([PhotoImporter.Library]::CountNew($script:Items) -eq $script:Items.Count - $got)
        # Back to the first folder for the pictures, picked in the Phone list, with the two newest days
        # not imported yet (their folders taken away and the imported list forgotten).
        Set-SaveInto $script:Out1
        foreach ($r in @($script:Dates)[0..1]) { Remove-Item -LiteralPath (Join-Path $script:Out1 ([PhotoImporter.Library]::FolderFor($r.Day, 'YearYMD'))) -Recurse -Force }
        $script:Index.Clear()
        foreach ($h in @($script:HistoryRows)) { if ($h.Data.Source -notlike 'Folder: P:\Camera' -or $h.Data.Into -ne $script:Out1) { [void]$script:HistoryRows.Remove($h) } }   # only tidy imports in the pictures
        Update-HistoryEmpty
        $src = New-Source 'Folder' $script:Camera $script:Camera "Folder: $script:Camera"
        $list = $script:UI.CmbSource.ItemsSource
        $list.Insert(0, $src)
        $script:SourceLoading = $true
        $script:UI.CmbSource.ItemsSource = $null; $script:UI.CmbSource.ItemsSource = $list; $script:UI.CmbSource.SelectedItem = $src
        $script:SourceLoading = $false
        Select-Source $src -Force
        return $true
    },
    {
        if (-not (Wait-Idle)) { return $false }
        if (-not $script:TestShotWait) { $script:TestShotWait = 1; $script:UI.LstDays.SelectedIndex = 0; return $false }
        if ($script:TestShotWait++ -lt 5) { return $false }
        Set-Status 'Ready'
        Save-TestShot 'test-main.png'
        return $true
    },
    {
        Show-TestDialog { Show-Settings } 'test-settings.png'
        return $true
    },
    { Show-TestDialog { Show-About -Owner $script:Window } 'test-about.png'; return $true },
    { Show-TestDialog { Show-Help } 'test-help.png'; return $true },
    { $fr = $script:Settings.FirstRunDone; $si = $script:Settings.SaveInto; Show-TestDialog { [void](Confirm-SaveInto) } 'test-first-run.png'; $script:Settings.FirstRunDone = $fr; $script:Settings.SaveInto = $si; return $true },
    {
        Write-AppLog ("TEST done in {0:0}s, {1} failed" -f ((Get-Date) - $script:TestT0).TotalSeconds, $script:TestFails)
        if (-not $env:PI_TEST_KEEP) { $script:Window.Close() }
        return $true
    }
)

$script:Window.Add_ContentRendered({
        $script:TestStep = 0
        $script:TestStepStart = Get-Date
        $t = New-Object Windows.Threading.DispatcherTimer
        $t.Interval = [TimeSpan]::FromMilliseconds(500)
        $t.Add_Tick({
                if ($script:TestStep -ge $script:TestSteps.Count) { $this.Stop(); return }
                if (@($script:Window.OwnedWindows).Count) { return }   # a dialog is open
                try {
                    $next = & $script:TestSteps[$script:TestStep]
                    if (-not $next -and ((Get-Date) - $script:TestStepStart).TotalSeconds -gt 90) { Test-Check "Step $($script:TestStep) timed out" $false; $next = $true }
                } catch { $script:TestFails++; Write-AppLog "TEST step $($script:TestStep) failed: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"; $next = $true }
                if ($next) { $script:TestStep++; $script:TestStepStart = Get-Date }
            })
        $t.Start()
    })
