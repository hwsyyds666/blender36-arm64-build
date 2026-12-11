param(
    [Parameter(Mandatory = $true)][string]$BlenderSource
)
$ErrorActionPreference = 'Stop'
function Invoke-CheckedGit([string[]]$Arguments) {
    & git @Arguments
    if ($LASTEXITCODE -ne 0) { throw "git $($Arguments[0]) failed: $LASTEXITCODE" }
}
$commit = '5f7cca3c38bc4c9a1a58886a0cb574c36c88db0d'
$dest = Join-Path (Resolve-Path $BlenderSource).Path 'release/datafiles/assets'
if (Test-Path $dest) {
    if (Get-ChildItem -Force $dest | Select-Object -First 1) {
        throw "Refusing to overwrite existing Blender assets: $dest"
    }
} else {
    New-Item -ItemType Directory -Path $dest | Out-Null
}
Push-Location $dest
try {
    Invoke-CheckedGit @('init')
    Invoke-CheckedGit @('remote','add','origin','https://projects.blender.org/blender/blender-assets.git')
    Invoke-CheckedGit @('lfs','install','--local','--skip-smudge')
    Invoke-CheckedGit @('fetch','--depth','1','origin',$commit)
    Invoke-CheckedGit @('sparse-checkout','set','--cone','publish')
    Invoke-CheckedGit @('checkout','--detach',$commit)
    Invoke-CheckedGit @('lfs','pull','--include','publish/**','origin')
    Invoke-CheckedGit @('lfs','checkout','publish')
    $actual = & git rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or $actual -ne $commit) { throw 'Wrong Blender release assets' }
    $scene = 'publish/geometry_nodes/procedural_hair_node_assets.blend'
    if (!(Test-Path $scene -PathType Leaf)) { throw 'Missing required Blender hair node assets' }
    if ((Get-FileHash $scene -Algorithm SHA256).Hash -ne '36369700d23ad965a8c1a5de826e67dc38e096214da69ee632f33557b48f1727') {
        throw 'Release hair node assets are corrupted or are still LFS pointers'
    }
    Write-Output 'Pinned Blender 3.6.23 release assets fetched and verified.'
} finally {
    Pop-Location
}
