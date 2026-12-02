#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName = 'Single')]
param(
  [Parameter(Mandatory, ParameterSetName = 'Single')][string]$Cmd,
  [Parameter(Mandatory, ParameterSetName = 'File')][string]$CmdFile,
  [Parameter(Mandatory, ParameterSetName = 'Serve')][switch]$Serve
)

$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$OutputEncoding = [Console]::OutputEncoding
$entry = Join-Path (Split-Path -Parent $PSScriptRoot) 'computer.js'

function Invoke-Request([string]$line) {
  $request = $null
  try { $request = $line | ConvertFrom-Json } catch { }
  if ($request.op -eq 'safety') {
    . (Join-Path $PSScriptRoot 'safety-check.ps1')
    $report = Get-SafetyReport
    [ordered]@{ id = $request.id; ok = $report.ok; protocol = 'cu/1'; checks = $report.checks } |
      ConvertTo-Json -Depth 8 -Compress
  } else {
    $line | & node $entry --serve
  }
}

if ($Serve) {
  while ($null -ne ($line = [Console]::ReadLine())) {
    if ($line.Trim()) { Invoke-Request $line }
  }
} elseif ($CmdFile) {
  $file = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CmdFile)
  Invoke-Request ([IO.File]::ReadAllText($file, [Text.Encoding]::UTF8))
} else {
  Invoke-Request $Cmd
}
