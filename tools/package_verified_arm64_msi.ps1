param(
  [Parameter(Mandatory = $true)][string]$Payload,
  [Parameter(Mandatory = $true)][string]$License,
  [Parameter(Mandatory = $true)][string]$Output,
  [Parameter(Mandatory = $true)][string]$Python,
  [Parameter(Mandatory = $true)][string]$Verifier,
  [string]$PackageName = 'Blender 3.6.23 ARM64 (community build)',
  [string]$BaseName = 'blender-3.6.23-windows-arm64',
  [string]$UpgradeGuid = '4D50C870-7795-4CE6-BBC5-0EBB375BAB9A'
)
$ErrorActionPreference = 'Stop'
function Run([string]$command,[string[]]$arguments) {
  & $command @arguments
  if ($LASTEXITCODE -ne 0) { throw "$command failed: $LASTEXITCODE" }
}
function Normalize([string]$path) { return ((Resolve-Path -LiteralPath $path).Path).Replace('\','/') }
$payloadPath = Normalize $Payload
$licensePath = Normalize $License
$pythonPath = Normalize $Python
$verifierPath = Normalize $Verifier
if (Test-Path -LiteralPath $Output) { throw "Output must be a new directory: $Output" }
New-Item -ItemType Directory -Path $Output | Out-Null
$out = Normalize $Output
foreach ($val in $PackageName,$BaseName,$UpgradeGuid,$payloadPath,$licensePath,$out) {
  if ($val -match '[";\r\n]') { throw "Unsupported packaging path or name: $val" }
}
Run $pythonPath @($verifierPath,$payloadPath)
$env:DOTNET_ROLL_FORWARD = 'Major'
$toolsPath = Join-Path $out 'tools'
Run dotnet @('tool','install','wix','--version','4.0.6','--tool-path',$toolsPath)
$env:PATH = "$toolsPath;$env:PATH"
Run wix @('--version')
Run wix @('extension','add','-g','WixToolset.UI.wixext/4.0.6')
$cmake = @"
set(CPACK_GENERATOR WIX)
set(CPACK_WIX_VERSION 4)
set(CPACK_WIX_ARCHITECTURE arm64)
set(CPACK_WIX_SIZEOF_VOID_P 8)
set(CPACK_SIZEOF_VOID_P 8)
set(CPACK_WIX_INSTALL_SCOPE perMachine)
set(CPACK_WIX_UI_REF WixUI_InstallDir)
set(CPACK_WIX_UPGRADE_GUID "$UpgradeGuid")
set(CPACK_PACKAGE_NAME "$PackageName")
set(CPACK_PACKAGE_VENDOR "Community build")
set(CPACK_PACKAGE_DESCRIPTION "$PackageName")
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "$PackageName")
set(CPACK_PACKAGE_VERSION_MAJOR "3")
set(CPACK_PACKAGE_VERSION_MINOR "6")
set(CPACK_PACKAGE_VERSION_PATCH "23")
set(CPACK_PACKAGE_VERSION "3.6.23")
set(CPACK_PACKAGE_INSTALL_DIRECTORY "Blender ARM64/Blender 3.6")
set(CPACK_PACKAGE_FILE_NAME "$BaseName")
set(CPACK_RESOURCE_FILE_LICENSE "$licensePath")
set(CPACK_PACKAGE_EXECUTABLES "blender;Blender 3.6 ARM64")
set(CPACK_INSTALLED_DIRECTORIES "$payloadPath;/")
"@
$cfg = Join-Path $out 'package.cmake'
$cmake | Set-Content -LiteralPath $cfg -Encoding utf8
try {
  Run cpack @('--config',$cfg,'-B',$out)
} catch {
  Get-ChildItem -LiteralPath $out -Recurse -File -Filter wix.log | ForEach-Object { Get-Content -LiteralPath $_.FullName -Tail 60 }
  throw
}
$msi = Join-Path $out "$BaseName.msi"
if (!(Test-Path -LiteralPath $msi -PathType Leaf)) { throw 'CPack did not produce expected MSI' }
Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

public static class BlenderMsiSummary {
  [DllImport("msi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
  private static extern uint MsiGetSummaryInformationW(uint db, string file, uint count, out uint summary);
  [DllImport("msi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
  private static extern uint MsiSummaryInfoGetPropertyW(uint handle, uint prop, out uint type, out int value, IntPtr date, StringBuilder buffer, ref uint length);
  [DllImport("msi.dll", ExactSpelling = true)]
  private static extern uint MsiCloseHandle(uint handle);

  public static string ReadTemplate(string path) {
    uint rc = MsiGetSummaryInformationW(0, path, 0, out uint summary);
    if (rc != 0) throw new InvalidOperationException("Cannot open MSI summary: " + rc);
    try {
      var text = new StringBuilder(256);
      uint size = (uint)text.Capacity;
      rc = MsiSummaryInfoGetPropertyW(summary, 7, out uint kind, out int ignored, IntPtr.Zero, text, ref size);
      if (rc != 0 || kind != 30) throw new InvalidOperationException("Cannot read MSI template: " + rc + " type " + kind);
      return text.ToString();
    } finally { MsiCloseHandle(summary); }
  }
}
'@
$template = [BlenderMsiSummary]::ReadTemplate($msi)
if ($template -notmatch '^Arm64(?:;|$)') { throw "MSI summary not Arm64: $template" }
$admin = Join-Path $out 'admin-extracted'
New-Item -ItemType Directory -Path $admin | Out-Null
$msiLog = Join-Path $out 'msiexec-admin.log'
$p = Start-Process msiexec.exe -ArgumentList "/a ""$msi"" /qn TARGETDIR=""$admin"" /l*v ""$msiLog""" -Wait -PassThru
if ($p.ExitCode -ne 0) { Get-Content $msiLog -Tail 30; throw "MSI administrative extraction failed: $($p.ExitCode)" }
Run $pythonPath @($verifierPath,$admin)
$app = @(Get-ChildItem $admin -Recurse -File -Filter blender.exe)
if ($app.Count -ne 1) { throw "Expected one blender.exe, got $($app.Count)" }
$stagedRoot = $app[0].Directory.FullName
function Manifest([string]$folder) {
  Get-ChildItem $folder -Recurse -File | ForEach-Object {
    $rel = [IO.Path]::GetRelativePath($folder,$_.FullName).Replace('\','/')
    # Administrative extraction can write its MSI database at the extraction root.
    if ($rel -ne "$BaseName.msi") {
      "$rel  $((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)"
    }
  } | Sort-Object
}
$diff = @(Compare-Object @(Manifest $payloadPath) @(Manifest $stagedRoot))
if ($diff.Count) { $diff | Select-Object -First 25 | Write-Output; throw 'MSI extraction differs from verified staged files' }
Get-FileHash -LiteralPath $msi -Algorithm SHA256 | Format-List
Write-Output "MSI-ARM64-EXTRACT-AND-HASH-OK: $msi"
