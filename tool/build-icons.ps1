# Compile the approved square artwork into native resources. No network or SDK required.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationCore
$project = Split-Path $PSScriptRoot
$master = [uri](Join-Path $project 'branding/tile-snapshot.png')
$res = Join-Path $project 'android/app/src/main/res'

function Get-TileIconPng([int]$Size) {
    $image = [System.Windows.Media.Imaging.BitmapImage]::new()
    $image.BeginInit()
    $image.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $image.UriSource = $master
    $image.DecodePixelWidth = $Size
    $image.EndInit()
    if ($image.PixelHeight -ne $Size) { throw 'Expected square icon artwork' }
    $png = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
    $png.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($image))
    $stream = [IO.MemoryStream]::new()
    try {
        $png.Save($stream)
        return ,$stream.ToArray()
    } finally { $stream.Dispose() }
}

function Write-TileIconPng([string]$Path, [int]$Size) {
    [void][IO.Directory]::CreateDirectory((Split-Path $Path))
    [IO.File]::WriteAllBytes($Path, (Get-TileIconPng $Size))
}

Write-TileIconPng "$project/assets/app_icon.png" 160
Write-TileIconPng "$res/drawable-nodpi/tile_art.png" 288
$densities = @{mdpi=48; hdpi=72; xhdpi=96; xxhdpi=144; xxxhdpi=192}
foreach ($density in $densities.Keys) {
    Write-TileIconPng "$res/mipmap-$density/ic_tile.png" $densities[$density]
}

# ICONDIR and ICONDIRENTRY records followed by lossless PNG frames.
$sizes = @(16, 20, 24, 32, 40, 48, 64, 96, 128, 256)
$bytes = [IO.MemoryStream]::new()
$writer = [IO.BinaryWriter]::new($bytes)
try {
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    $icons = foreach ($size in $sizes) {
        $png = Get-TileIconPng $size
        $writer.Write([byte]($size % 256))
        $writer.Write([byte]($size % 256))
        $writer.Write([uint16]0)
        $writer.Write([uint16]1)
        $writer.Write([uint16]32)
        $writer.Write([uint32]$png.Length)
        $writer.Write([uint32]$offset)
        $offset += $png.Length
        ,$png
    }
    foreach ($icon in $icons) { $writer.Write([byte[]]$icon) }
    $writer.Flush()
    [IO.File]::WriteAllBytes("$project/windows/runner/resources/tile_snapshot.ico", $bytes.ToArray())
} finally {
    $writer.Dispose()
    $bytes.Dispose()
}
