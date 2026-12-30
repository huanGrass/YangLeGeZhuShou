# Generate the embedded list from this build's immutable inputs only.
param(
    [Parameter(Mandatory)][string]$Output,
    [Parameter(Mandatory)][string]$FlutterDll,
    [Parameter(Mandatory)][string]$TilesDll,
    [Parameter(Mandatory)][string]$Assets,
    [Parameter(Mandatory)][string]$Icu,
    [Parameter(Mandatory)][string]$Aot,
    [Parameter(Mandatory)][ValidatePattern('^[0-9][.a-zA-Z0-9+-]+$')][string]$Build,
    [string]$Configuration = 'Release'
)
if ($Configuration -ne 'Release') { return }
$ErrorActionPreference = 'Stop'
$Output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
$entries = [ordered]@{
    'flutter_windows.dll' = $FlutterDll
    'tiles.dll' = $TilesDll
    'data\app.so' = $Aot
    'data\icudtl.dat' = $Icu
}
$root = (Get-Item -LiteralPath $Assets).FullName.TrimEnd('\') + '\'
foreach ($item in Get-ChildItem -LiteralPath $root -Recurse -File -Force | Sort-Object FullName) {
    $entries['data\flutter_assets\' + $item.FullName.Substring($root.Length)] = $item.FullName
}
foreach ($file in 'AssetManifest.bin','policy\entry.mjs','policy\expected_moves.mjs','policy\supply_settings.json') {
    if (!$entries.Contains("data\flutter_assets\$file")) {throw "Missing runtime asset: $file"}
}
$lines = @("#define STARTUP_BUILD L""$Build""")
$lines += foreach ($name in $entries.Keys) {
    $hash = (Get-FileHash -LiteralPath $entries[$name] -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -notmatch '^[a-f0-9]{64}$') {throw "Hash unavailable for $name"}
    '{L"' + $name.Replace('\','\\') + '","' + $hash + '"},'
}
$text = $lines -join "`n"
if (!(Test-Path -LiteralPath $Output) -or [IO.File]::ReadAllText($Output) -cne $text) {
    [IO.File]::WriteAllText($Output, $text, [Text.UTF8Encoding]::new($false))
}
Write-Output "Startup check: $($entries.Count) files ($Build)"
