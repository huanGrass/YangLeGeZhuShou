# Export the two verified installers with Chinese names for local sharing.
# A separate asset prefix keeps 1.x update checkers on their own channel.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    [string]$Dist = (Join-Path $PSScriptRoot '../dist')
)
$ErrorActionPreference = 'Stop'
$folder = (Resolve-Path -LiteralPath $Dist).Path
$prefix = "YangLeGeZhuShou2-$Version"
$labels = [ordered]@{
    "$prefix-x64.zip" = "羊了个助手${Version}电脑版.zip"
    "$prefix-android-arm64-v8a.apk" = "羊了个助手${Version}手机版.apk"
}
$assets = foreach ($name in $labels.Keys) {
    $source = Join-Path $folder $name
    $label = $labels[$name]
    $target = Join-Path $folder $label
    $hash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
    if ((Test-Path -LiteralPath $target) -and (Get-FileHash -LiteralPath $target).Hash -ne $hash) {
        throw "A different file already exists: $target"
    }
    [pscustomobject]@{ Name = $name; Label = $label; Path = $target; SHA256 = $hash }
}
foreach ($asset in $assets) {
    if (!(Test-Path -LiteralPath $asset.Path)) {
        [IO.File]::Copy((Join-Path $folder $asset.Name), $asset.Path, $false)
    }
    if ((Get-FileHash -LiteralPath $asset.Path).Hash -ne $asset.SHA256) {
        throw "Copy verification failed: $($asset.Path)"
    }
}
$assets
