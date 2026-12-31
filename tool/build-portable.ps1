# Optional Windows x64 build using the Flutter SDK and Zig 0.13.
# No system-wide configuration, installation, signing or upload.
[CmdletBinding()]
param(
    [string]$FlutterRoot=$env:FLUTTER_ROOT,
    [string]$Zig='zig.exe',
    [switch]$Offline,
    [ValidatePattern('^[0-9][.a-zA-Z0-9-]+$')][string]$Version
)
$ErrorActionPreference='Stop'
if (-not $FlutterRoot) {
    $FlutterRoot = Split-Path (Split-Path (Get-Command flutter.bat).Source)
}
$zigPath=(Get-Command $Zig).Source
$zigRoot=Split-Path $zigPath
$engine=Join-Path $FlutterRoot 'bin/cache/artifacts/engine/windows-x64-release'
$dart=Join-Path $FlutterRoot 'bin/cache/dart-sdk/bin/dart.exe'
$flutter=Join-Path $FlutterRoot 'bin/flutter.bat'
$env:FLUTTER_ROOT=$FlutterRoot
$project=Split-Path $PSScriptRoot
Push-Location $project
try {
    $pubArgs=if ($Offline) { @('--offline') } else { @() }
    & $flutter --no-version-check pub get @pubArgs
    if($LASTEXITCODE){throw 'Flutter dependency resolution failed'}
    if(!(Test-Path "$engine/flutter_windows.h") -or !(Test-Path "$engine/flutter_windows.dll")){
        & $flutter --no-version-check precache --windows
        if($LASTEXITCODE){throw 'Windows engine unavailable'}
    }
    $stamp=Get-Date -Format 'yyyyMMdd-HHmmss'
    $target="build/portable-$stamp"
    $tag=if ($Version) { $Version } else { $stamp }
    # The ZIP tag may be a test label. The executable must identify the actual app.
    $manifest=Get-Content -LiteralPath 'pubspec.yaml' -Raw
    if ($manifest -notmatch '(?m)^version:\s*((\d+)\.(\d+)\.(\d+)(?:-[a-zA-Z0-9.-]+)?)\+(\d+)\s*$') {
        throw 'Expected version: major.minor.patch+build in pubspec.yaml'
    }
    $startupBuild=$Matches[1] + '+' + $Matches[5]
    if ($Version -and $Version -ne $Matches[1]) { $startupBuild=$Version + '+' + $Matches[5] }
    $versionHeader=@(
        ('#define FLUTTER_VERSION "{0}"' -f $Matches[1])
        "#define FLUTTER_VERSION_MAJOR $($Matches[2])"
        "#define FLUTTER_VERSION_MINOR $($Matches[3])"
        "#define FLUTTER_VERSION_PATCH $($Matches[4])"
        "#define FLUTTER_VERSION_BUILD $($Matches[5])"
    )
    $dest=Join-Path $project "dist/YangLeGeZhuShou2-$tag-x64"
    if ((Test-Path -LiteralPath $dest) -or (Test-Path -LiteralPath "$dest.zip")) {
        throw 'Release directory or ZIP already exists. Use another tag.'
    }
    [void][IO.Directory]::CreateDirectory("$dest/data")
    $defines=@()
    if ($Version -match '-test$') {
        $label=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("TILE_TEST_LABEL=$Version"))
        $defines=@("-dDartDefines=$label")
    }
    & $dart "$FlutterRoot/bin/cache/flutter_tools.snapshot" --no-version-check assemble "--output=$target" '-dTargetPlatform=windows-x64' '-dBuildMode=release' '-dTrackWidgetCreation=false' '-dTreeShakeIcons=true' '-dDartObfuscation=false' @defines release_bundle_windows-x64_assets
    if($LASTEXITCODE){throw 'Dart AOT compile failed'}
    $flags=@('c++','-target','x86_64-windows-gnu','-std=c++17','-O2','-s')
    $objects=@()
    foreach ($unit in 'quickjs','libregexp','libunicode','dtoa') {
        $obj=Join-Path $target "$unit.o"
        & $zigPath cc -target x86_64-windows-gnu -std=gnu11 -O2 -DNDEBUG -D_GNU_SOURCE -c "native/quickjs/$unit.c" -o $obj
        if ($LASTEXITCODE) {throw "QuickJS build failed for $unit"}
        $objects+=$obj
    }
    & $zigPath @flags -shared native/advisor.cpp @objects native/capture_win.cpp native/vision.cpp native/strategy.cpp -luser32 -lgdi32 -lcomdlg32 -ldwmapi -ladvapi32 -o "$target/tiles.dll"
    if($LASTEXITCODE){throw 'Native library compile failed'}
    Copy-Item -LiteralPath "$target/tiles.dll" -Destination $dest
    Set-Content -LiteralPath "$target/app_version.h" -Value $versionHeader -Encoding Ascii
    Set-Content -LiteralPath "$target/portable.rc" -Value '#pragma code_page(65001)','#include "app_version.h"','#include "Runner.rc"' -Encoding Ascii
    & $zigPath rc /d TILE_PORTABLE /i $target /i windows/runner /fo "$target/runner.res" "$target/portable.rc"
    if($LASTEXITCODE){throw 'Runner resource compile failed'}
    Copy-Item -LiteralPath "$engine/flutter_windows.dll","$engine/license.windows_flutter.md",'LICENSE','QUICKSTART.txt' -Destination $dest
    Copy-Item -LiteralPath "$target/flutter_assets" -Destination "$dest/data" -Recurse
    Copy-Item -LiteralPath "$target/windows/app.so","$engine/../windows-x64/icudtl.dat" -Destination "$dest/data"
    & "$PSScriptRoot/startup-files.ps1" -Output "$target/startup_files.inc" -Build $startupBuild `
        -FlutterDll "$dest/flutter_windows.dll" -TilesDll "$dest/tiles.dll" `
        -Assets "$dest/data/flutter_assets" -Icu "$dest/data/icudtl.dat" -Aot "$dest/data/app.so"
    & $zigPath @flags -municode -U_WIN32_WINNT -D_WIN32_WINNT=0x0A00 -DWINVER=0x0A00 '-Wl,--subsystem,windows' "-I$engine" "-I$target" -include "$target/app_version.h" tool/portable_runner.cpp "$target/runner.res" -luser32 -lole32 -lbcrypt -o "$target/羊了个助手.exe"
    if($LASTEXITCODE){throw 'Runner compile failed'}
    Copy-Item -LiteralPath "$target/羊了个助手.exe" -Destination $dest
    & "$PSScriptRoot/package.ps1" -Dist $dest -FlutterRoot $FlutterRoot -ZigRoot $zigRoot
} finally {
    Pop-Location
}
