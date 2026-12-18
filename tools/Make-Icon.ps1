<#
.SYNOPSIS
    Draws Photo Importer's icon: a white photo (hills and a sun) with a download arrow, on a solid rounded
    tile in the app's colour.

.DESCRIPTION
    Writes assets\Photo-Importer.ico (16, 20, 24, 32, 40, 48, 64 and 256 pixels, each drawn at its own size so
    small ones stay sharp) and assets\Photo-Importer.png (256 pixels, for the README and About box). The tile
    fills the whole square, so the taskbar icon is full size and solid. The colour is read from
    $script:AccentColour in src\Photo-Importer.ps1 unless -Colour is given.

.EXAMPLE
    .\tools\Make-Icon.ps1

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^#[0-9A-Fa-f]{6}$')][string]$Colour,
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not $OutDir) { $OutDir = Join-Path $root 'assets' }
if (-not $Colour) {
    $text = [IO.File]::ReadAllText((Join-Path $root 'src\Photo-Importer.ps1'))
    if ($text -match "AccentColour\s*=\s*'(#[0-9A-Fa-f]{6})'") { $Colour = $Matches[1] } else { $Colour = '#B7410E' }
}
Add-Type -AssemblyName System.Drawing

function New-RoundRect([single]$X, [single]$Y, [single]$W, [single]$H, [single]$R) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    if ($R -le 0.5) { $p.AddRectangle((New-Object Drawing.RectangleF $X, $Y, $W, $H)); return $p }
    $d = 2 * $R
    $p.AddArc($X, $Y, $d, $d, 180, 90); $p.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $p.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90); $p.AddArc($X, $Y + $H - $d, $d, $d, 90, 90); $p.CloseFigure()
    return $p
}

function New-IconImage([int]$Size) {
    $bmp = New-Object Drawing.Bitmap $Size, $Size, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.Clear([Drawing.Color]::Transparent)
    $s = [single]$Size
    $base = [Drawing.ColorTranslator]::FromHtml($Colour)
    $top  = [Drawing.Color]::FromArgb(255, [Math]::Min(255, $base.R + 34), [Math]::Min(255, $base.G + 30), [Math]::Min(255, $base.B + 24))
    $small = $Size -le 24

    # The tile: the whole square, rounded corners (less rounded when tiny, so the corners stay filled).
    $r = if ($small) { $s * 0.16 } else { $s * 0.2 }
    $brush = New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.RectangleF 0, 0, $s, $s), $top, $base, 90.0
    $g.FillPath($brush, (New-RoundRect 0 0 $s $s $r))
    $white = [Drawing.Brushes]::White
    $ink = New-Object Drawing.SolidBrush $base

    # The photo: a white rounded card with hills and a sun in the tile's colour.
    if ($small) { $px = $s * 0.14; $py = $s * 0.18; $pw = $s * 0.72; $ph = $s * 0.58 }
    else { $px = $s * 0.13; $py = $s * 0.14; $pw = $s * 0.62; $ph = $s * 0.50 }
    $g.FillPath($white, (New-RoundRect ([single]$px) ([single]$py) ([single]$pw) ([single]$ph) ([single]($pw * 0.1))))
    $m = $pw * 0.1
    $ix = $px + $m; $iy = $py + $m; $iw = $pw - 2 * $m; $ih = $ph - 2 * $m
    $sun = $iw * 0.2
    $g.FillEllipse($ink, [single]($ix + $iw * 0.66), [single]($iy + $ih * 0.04), [single]$sun, [single]$sun)
    $hills = New-Object Drawing.Drawing2D.GraphicsPath
    $pts = [Drawing.PointF[]]@(
        (New-Object Drawing.PointF ([single]$ix), ([single]($iy + $ih))),
        (New-Object Drawing.PointF ([single]($ix + $iw * 0.34)), ([single]($iy + $ih * 0.34))),
        (New-Object Drawing.PointF ([single]($ix + $iw * 0.56)), ([single]($iy + $ih * 0.72))),
        (New-Object Drawing.PointF ([single]($ix + $iw * 0.72)), ([single]($iy + $ih * 0.52))),
        (New-Object Drawing.PointF ([single]($ix + $iw)), ([single]($iy + $ih))))
    $hills.AddPolygon($pts)
    $g.FillPath($ink, $hills)

    # The download arrow: a white round badge with an arrow in the tile's colour (bigger sizes only).
    if (-not $small) {
        $bd = $s * 0.42
        $bx = $s * 0.52; $by = $s * 0.50
        $g.FillEllipse($ink, [single]($bx - $s * 0.03), [single]($by - $s * 0.03), [single]($bd + $s * 0.06), [single]($bd + $s * 0.06))
        $g.FillEllipse($white, [single]$bx, [single]$by, [single]$bd, [single]$bd)
        $cx = $bx + $bd / 2
        $lw = [Math]::Max(1.6, $bd * 0.13)
        $pen = New-Object Drawing.Pen $base, ([single]$lw)
        $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
        $g.DrawLine($pen, [single]$cx, [single]($by + $bd * 0.24), [single]$cx, [single]($by + $bd * 0.68))
        $g.DrawLines($pen, [Drawing.PointF[]]@(
            (New-Object Drawing.PointF ([single]($cx - $bd * 0.2)), ([single]($by + $bd * 0.5))),
            (New-Object Drawing.PointF ([single]$cx), ([single]($by + $bd * 0.7))),
            (New-Object Drawing.PointF ([single]($cx + $bd * 0.2)), ([single]($by + $bd * 0.5)))))
    }
    $g.Dispose()
    return $bmp
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$pngs = foreach ($sz in $sizes) {
    $img = New-IconImage $sz
    $ms = New-Object IO.MemoryStream
    $img.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
    if ($sz -eq 256) { $img.Save((Join-Path $OutDir 'Photo-Importer.png'), [Drawing.Imaging.ImageFormat]::Png) }
    $img.Dispose()
    , $ms.ToArray()
}
# An .ico with a PNG for every size (Windows Vista and later read these).
$out = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $out
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $sz = $sizes[$i]; $len = $pngs[$i].Length
    $bw.Write([byte]($sz % 256)); $bw.Write([byte]($sz % 256)); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$len); $bw.Write([uint32]$offset)
    $offset += $len
}
foreach ($pn in $pngs) { $bw.Write($pn) }
$bw.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir 'Photo-Importer.ico'), $out.ToArray())
Write-Output "Photo-Importer.ico ($($sizes -join ', ') px) and Photo-Importer.png in $OutDir, colour $Colour"
