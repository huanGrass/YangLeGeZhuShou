[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Dist,
    [Parameter(Mandatory)][string]$FlutterRoot,
    [Parameter(Mandatory)][string]$ZigRoot
)
$ErrorActionPreference='Stop'
$licenses=Join-Path $Dist 'licenses'
[void][IO.Directory]::CreateDirectory($licenses)
Copy-Item "$PSScriptRoot/../native/quickjs/LICENSE" "$licenses/QuickJS-NG.txt"
Copy-Item "$PSScriptRoot/../assets/Legacy-MIT.txt" "$licenses/Legacy-MIT.txt"
Copy-Item "$FlutterRoot/LICENSE" "$licenses/Flutter.txt"
Copy-Item "$FlutterRoot/bin/cache/pkg/sky_engine/license" "$licenses/FlutterEngine.txt"
Copy-Item "$FlutterRoot/bin/cache/artifacts/material_fonts/materialicons_license.txt" "$licenses/MaterialIcons.txt"
Copy-Item "$ZigRoot/LICENSE" "$licenses/Zig.txt"
foreach ($name in 'libcxx','libcxxabi','libunwind') {
    Copy-Item "$ZigRoot/lib/$name/LICENSE.TXT" "$licenses/$name.txt"
}
foreach ($file in '羊了个助手.exe','tiles.dll','flutter_windows.dll','data/app.so','data/icudtl.dat','data/flutter_assets/assets/app_icon.png','data/flutter_assets/NOTICES.Z','data/flutter_assets/policy/entry.mjs','data/flutter_assets/policy/supply_settings.json','QUICKSTART.txt','LICENSE') {
    if(!(Test-Path -LiteralPath (Join-Path $Dist $file) -PathType Leaf)){throw "Missing $file"}
}
Compress-Archive -LiteralPath $Dist -DestinationPath "$Dist.zip" -CompressionLevel Optimal
Get-Item -LiteralPath "$Dist.zip" | Select-Object FullName,Length
Get-FileHash -LiteralPath "$Dist.zip" -Algorithm SHA256
