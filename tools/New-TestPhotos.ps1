<#
.SYNOPSIS
    Makes a folder of made-up sample photos and videos for testing Photo Importer (not in the release).

.DESCRIPTION
    Under -Root it makes:
        Camera\          JPEG "photos" (drawn skies, hills, sun and shapes) with EXIF dates taken over several
                         days, two MP4 videos with a creation time (needs FFmpeg; skipped without it), a fake
                         HEIC with an Exif item, a PNG with no date inside (its file date is used), and a
                         sub-folder, so folders inside are read too
        Phone\Internal Storage\DCIM\100APPLE\   a pretend iPhone (the same kind of folder tree a phone shows)
        Phone\Internal Storage\Pictures\Screenshots\
        New iPhone\Internal Storage\202509_a\   a pretend newer iPhone (month folders, no DCIM)
    Every picture is drawn here: none are real photos.

.EXAMPLE
    .\tools\New-TestPhotos.ps1 -Root "$env:TEMP\pi-test"
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Root, [int]$Days = 6, [switch]$NoVideo)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$camera = Join-Path $Root 'Camera'
$phone  = Join-Path $Root 'Phone\Internal Storage'
foreach ($d in $camera, (Join-Path $camera 'More'), (Join-Path $phone 'DCIM\100APPLE'), (Join-Path $phone 'DCIM\101APPLE'), (Join-Path $phone 'Pictures\Screenshots'), (Join-Path $phone 'Music')) {
    New-Item -ItemType Directory -Path $d -Force | Out-Null
}

function New-Exif([int]$Id, [string]$Text) {
    $p = [Runtime.Serialization.FormatterServices]::GetUninitializedObject([Drawing.Imaging.PropertyItem])
    $bytes = [Text.Encoding]::ASCII.GetBytes($Text + [char]0)
    $p.Id = $Id; $p.Type = 2; $p.Len = $bytes.Length; $p.Value = $bytes
    return $p
}

$palettes = @(
    @('#FF9A5A', '#FFD39A', '#2E5E4E', '#3F7F5F'), @('#5AA9E6', '#BFE3FF', '#4C8C3C', '#6FB05A'), @('#7B4DA0', '#F28AA0', '#2B2D5C', '#463F7A'),
    @('#F6C453', '#FFF1C1', '#B5651D', '#D98E3A'), @('#2D6A8E', '#9FD5E8', '#E8D5A8', '#C7B07A'), @('#E85D3F', '#F9B872', '#5B3A29', '#7D5236'))
function New-Picture([string]$Path, [datetime]$Taken, [int]$Seed, [switch]$NoDate, [int]$Turn = 0) {
    $rnd = New-Object Random $Seed
    $w = 1200; $h = 900
    $bmp = New-Object Drawing.Bitmap $w, $h
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $pal = $palettes[$Seed % $palettes.Count] | ForEach-Object { [Drawing.ColorTranslator]::FromHtml($_) }
    $sky = New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.Rectangle 0, 0, $w, $h), $pal[0], $pal[1], 90.0
    $g.FillRectangle($sky, 0, 0, $w, $h)
    $g.FillEllipse((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(230, 255, 250, 220))), $rnd.Next(100, 900), $rnd.Next(60, 260), 170, 170)
    foreach ($layer in 0, 1) {
        $pts = New-Object 'Collections.Generic.List[Drawing.PointF]'
        $pts.Add((New-Object Drawing.PointF 0, $h))
        $base = 520 + 140 * $layer
        for ($x = 0; $x -le $w; $x += 100) { $pts.Add((New-Object Drawing.PointF $x, ($base + $rnd.Next(-110, 90)))) }
        $pts.Add((New-Object Drawing.PointF $w, $h))
        $g.FillPolygon((New-Object Drawing.SolidBrush $pal[2 + $layer]), $pts.ToArray())
    }
    for ($i = 0; $i -lt 3; $i++) { $g.FillEllipse((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(120, 255, 255, 255))), $rnd.Next(0, $w), $rnd.Next(40, 300), $rnd.Next(120, 260), $rnd.Next(30, 70)) }
    $g.Dispose()
    if (-not $NoDate) {
        $t = $Taken.ToString('yyyy:MM:dd HH:mm:ss')
        $bmp.SetPropertyItem((New-Exif 0x9003 $t))
        $bmp.SetPropertyItem((New-Exif 0x0132 $t))
        if ($Turn) { $o = New-Exif 0x0112 'x'; $o.Type = 3; $o.Len = 2; $o.Value = [BitConverter]::GetBytes([uint16]$Turn); $bmp.SetPropertyItem($o) }
    }
    $fmt = if ($Path -like '*.png') { [Drawing.Imaging.ImageFormat]::Png } else { [Drawing.Imaging.ImageFormat]::Jpeg }
    $bmp.Save($Path, $fmt)
    $bmp.Dispose()
    # A file date a little later than the date taken (as a copied file's would be).
    (Get-Item -LiteralPath $Path).LastWriteTime = $Taken.AddDays(3)
}

$start = (Get-Date).Date.AddDays(-$Days - 20)
$n = 0
for ($d = 0; $d -lt $Days; $d++) {
    $day = $start.AddDays($d * 3)
    $count = 3 + ($d % 4) * 2
    for ($i = 0; $i -lt $count; $i++) {
        $n++
        $folder = if ($i -eq $count - 1) { Join-Path $camera 'More' } else { $camera }
        New-Picture (Join-Path $folder ('IMG_{0:0000}.JPG' -f (1000 + $n))) $day.AddHours(9 + $i).AddMinutes($i * 7) $n
    }
}
# A picture with no date inside: its file date is used.
New-Picture (Join-Path $camera 'Drawing.png') (Get-Date '2026-03-14 12:00') 99 -NoDate
(Get-Item -LiteralPath (Join-Path $camera 'Drawing.png')).LastWriteTime = Get-Date '2026-03-14 12:00'

# A fake HEIC: just enough of the HEIF layout (ftyp, meta with iinf/iloc, mdat holding an Exif item).
function New-FakeHeic([string]$Path, [datetime]$Taken) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "pi-exif-$PID.jpg"
    New-Picture $tmp $Taken 7
    $jpg = [IO.File]::ReadAllBytes($tmp); Remove-Item $tmp
    $at = -1
    for ($i = 0; $i -lt $jpg.Length - 6; $i++) { if ($jpg[$i] -eq 0x45 -and $jpg[$i + 1] -eq 0x78 -and $jpg[$i + 2] -eq 0x69 -and $jpg[$i + 3] -eq 0x66 -and $jpg[$i + 4] -eq 0) { $at = $i; break } }
    $len = ($jpg[$at - 2] * 256 + $jpg[$at - 1]) - 2
    $exif = New-Object byte[] (4 + $len)
    [Array]::Copy([byte[]](0, 0, 0, 6), 0, $exif, 0, 4)
    [Array]::Copy($jpg, $at, $exif, 4, $len)
    function BE32([int]$v) { return [byte[]]@((($v -shr 24) -band 255), (($v -shr 16) -band 255), (($v -shr 8) -band 255), ($v -band 255)) }
    function BE16([int]$v) { return [byte[]]@((($v -shr 8) -band 255), ($v -band 255)) }
    function Box([string]$Type, [byte[]]$Body) { return [byte[]]((BE32 (8 + $Body.Length)) + [Text.Encoding]::ASCII.GetBytes($Type) + $Body) }
    $ftyp = Box 'ftyp' ([Text.Encoding]::ASCII.GetBytes('heic') + (BE32 0) + [Text.Encoding]::ASCII.GetBytes('mif1heic'))
    $infe = Box 'infe' ([byte[]](2, 0, 0, 0) + (BE16 1) + (BE16 0) + [Text.Encoding]::ASCII.GetBytes('Exif') + [byte[]](0))
    $iinf = Box 'iinf' ([byte[]](0, 0, 0, 0) + (BE16 1) + $infe)
    $hdlr = Box 'hdlr' ([byte[]](0, 0, 0, 0) + (BE32 0) + [Text.Encoding]::ASCII.GetBytes('pict') + (BE32 0) + (BE32 0) + (BE32 0) + [byte[]](0))
    # iloc v0: offset_size 4, length_size 4, base_offset_size 0; one item, one extent. The offset is filled in below.
    $ilocBody = [byte[]](0, 0, 0, 0, 0x44, 0x00) + (BE16 1) + (BE16 1) + (BE16 0) + (BE16 1) + (BE32 0) + (BE32 $exif.Length)
    $iloc = Box 'iloc' $ilocBody
    $meta = Box 'meta' ([byte[]](0, 0, 0, 0) + $hdlr + $iinf + $iloc)
    $offset = $ftyp.Length + $meta.Length + 8
    $o = BE32 $offset
    $ilocAt = $ftyp.Length + 12 + $hdlr.Length + $iinf.Length
    [Array]::Copy($o, 0, $meta, $ilocAt - $ftyp.Length + 8 + 4 + 2 + 2 + 2 + 2 + 2, 4)
    $mdat = Box 'mdat' $exif
    [IO.File]::WriteAllBytes($Path, [byte[]]($ftyp + $meta + $mdat))
}
New-FakeHeic (Join-Path $phone 'DCIM\100APPLE\IMG_0001.HEIC') $start.AddDays(1).AddHours(15)
New-FakeHeic (Join-Path $camera 'IMG_2001.HEIC') $start.AddDays(3).AddHours(11)

# Pretend iPhone photos and a screenshot.
for ($i = 2; $i -le 7; $i++) {
    $folder = if ($i -le 4) { 'DCIM\100APPLE' } else { 'DCIM\101APPLE' }
    New-Picture (Join-Path $phone ('{0}\IMG_{1:0000}.JPG' -f $folder, $i)) $start.AddDays(1 + [int]($i / 3)).AddHours(10 + $i) (40 + $i)
}
New-Picture (Join-Path $phone 'Pictures\Screenshots\Screenshot_1.png') $start.AddDays(2) 60 -NoDate
'not a photo' | Set-Content (Join-Path $phone 'Music\song.txt')

# A pretend newer iPhone (with Apple Devices): month folders straight under Internal Storage, no DCIM.
$phone2 = Join-Path $Root 'New iPhone\Internal Storage'
foreach ($d in (Join-Path $phone2 '202509_a'), (Join-Path $phone2 '202510_a')) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
New-Picture (Join-Path $phone2 '202509_a\IMG_3001.JPG') $start.AddDays(2).AddHours(9) 70
New-Picture (Join-Path $phone2 '202509_a\IMG_3002.JPG') $start.AddDays(2).AddHours(10) 72 -Turn 6   # taken holding the phone upright
New-FakeHeic (Join-Path $phone2 '202510_a\IMG_3003.HEIC') $start.AddDays(3).AddHours(12)

# Two short videos with a creation time inside (FFmpeg makes them, if it's there).
$ff = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue
if ($ff -and -not $NoVideo) {
    $v1 = $start.AddDays(3).AddHours(14)
    $v2 = $start.AddDays(1).AddHours(16)
    foreach ($v in @(@((Join-Path $camera 'VID_0001.MP4'), $v1, 'testsrc2'), @((Join-Path $phone 'DCIM\100APPLE\IMG_0008.MOV'), $v2, 'mandelbrot'))) {
        $iso = $v[1].ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        & $ff.Source -hide_banner -loglevel error -y -f lavfi -i "$($v[2])=size=640x360:rate=25" -t 2 -pix_fmt yuv420p -metadata "creation_time=$iso" $v[0]
        (Get-Item -LiteralPath $v[0]).LastWriteTime = $v[1].AddDays(5)
    }
}
Write-Output ("Made {0} files under {1}" -f @(Get-ChildItem -LiteralPath $Root -Recurse -File).Count, $Root)
