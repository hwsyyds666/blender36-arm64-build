param(
    [Parameter(Mandatory)][string]$Stage,
    [Parameter(Mandatory)][string]$Dependencies
)
$ErrorActionPreference = 'Stop'

function Require-Directory([string]$Path) {
    if (!(Test-Path -LiteralPath $Path -PathType Container)) { throw "Missing directory: $Path" }
}

function Install-Directory([string]$Source, [string]$Destination) {
    Require-Directory $Source
    if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Recurse -Force }
    Copy-Item -LiteralPath $Source -Destination $Destination -Recurse
}

$Stage = (Resolve-Path -LiteralPath $Stage).Path
$Dependencies = (Resolve-Path -LiteralPath $Dependencies).Path
$shared = Join-Path $Stage 'blender.shared'
$site = Join-Path $Stage '3.6/python/lib/site-packages'
$usd = Join-Path $Dependencies 'usd'
$mx = Join-Path $Dependencies 'materialx'
Require-Directory $shared
Require-Directory $site
Require-Directory $usd
Require-Directory $mx

$usdDll = @(Get-ChildItem -LiteralPath $usd -Recurse -Filter 'usd_ms.dll' -File)
if ($usdDll.Count -ne 1) { throw 'Expected exactly one rebuilt usd_ms.dll' }
$mxDll = @(Get-ChildItem -LiteralPath "$mx/bin" -Filter 'MaterialX*.dll' -File)
foreach ($file in 'MaterialXCore.dll','MaterialXFormat.dll','MaterialXGenMsl.dll','MaterialXGenShader.dll') {
    if ($file -notin $mxDll.Name) { throw "Expected rebuilt $file" }
}

$manifestPath = Join-Path $shared 'blender.shared.manifest'
[xml]$manifest = Get-Content -LiteralPath $manifestPath -Raw
$fileByName = @{}
foreach ($node in @($manifest.SelectNodes("/*[local-name()='assembly']/*[local-name()='file']"))) {
    $name = $node.GetAttribute('name')
    if (!$name -or $name -notmatch '^[A-Za-z0-9_.+-]+\.dll$') { throw "Unexpected manifest file name: $name" }
    if ($fileByName.ContainsKey($name)) {
        $null = $node.ParentNode.RemoveChild($node)
    } else {
        $fileByName[$name] = $node
    }
}

Get-ChildItem -LiteralPath $shared -Filter 'MaterialX*.dll' -File | Remove-Item -Force
foreach ($f in @($usdDll) + @($mxDll)) {
    Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $shared $f.Name) -Force
    if (!$fileByName.ContainsKey($f.Name)) {
        $node = $manifest.CreateElement('file',$manifest.DocumentElement.NamespaceURI)
        $node.SetAttribute('name',$f.Name)
        $null = $manifest.DocumentElement.AppendChild($node)
        $fileByName[$f.Name] = $node
    }
}
foreach ($name in $fileByName.Keys) {
    if (!(Test-Path -LiteralPath (Join-Path $shared $name) -PathType Leaf)) { throw "Private assembly refers to a missing file: $name" }
}

Install-Directory "$usd/lib/python/pxr" (Join-Path $site 'pxr')
Install-Directory "$usd/lib/usd" (Join-Path $shared 'usd')
if (Test-Path -LiteralPath "$usd/plugin/usd" -PathType Container) {
    $pluginRoot = Join-Path $shared 'plugin'
    New-Item -ItemType Directory -Force -Path $pluginRoot | Out-Null
    Install-Directory "$usd/plugin/usd" (Join-Path $pluginRoot 'usd')
    $libraryIndex = Join-Path $shared 'usd/plugInfo.json'
    $pluginIndex = Join-Path $pluginRoot 'usd/plugInfo.json'
    if (!(Test-Path -LiteralPath $pluginIndex -PathType Leaf)) { throw "USD plugin index missing: $pluginIndex" }
    $index = Get-Content -LiteralPath $libraryIndex -Raw | ConvertFrom-Json -AsHashtable
    if (!$index.Contains('Includes')) { throw "USD library index has no Includes: $libraryIndex" }
    $entry = '../plugin/usd/plugInfo.json'
    $index['Includes'] = @(@($index['Includes']) + $entry | Sort-Object -Unique)
    $index | ConvertTo-Json -Depth 64 | Set-Content -LiteralPath $libraryIndex -Encoding utf8
}
$materialXSite = Join-Path $site 'MaterialX'
Install-Directory "$mx/python/MaterialX" $materialXSite
Get-ChildItem -LiteralPath $materialXSite -Recurse -Filter '*.lib' -File | Remove-Item -Force
$mxResources = Join-Path $shared 'materialx'
New-Item -ItemType Directory -Force -Path $mxResources | Out-Null
Install-Directory "$mx/libraries" (Join-Path $mxResources 'libraries')
$manifest.Save($manifestPath)
Write-Output "Installed rebuilt USD and MaterialX native trees and removed duplicate DLL entries from the side-by-side manifest."
