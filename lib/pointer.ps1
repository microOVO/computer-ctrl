#requires -Version 5.1
# Recording command retained at the original path for existing clients.
[CmdletBinding(DefaultParameterSetName = 'Record')]
param(
  [Parameter(Mandatory, ParameterSetName = 'Record')][switch]$Record,
  [Parameter(Mandatory, ParameterSetName = 'Record')][string]$Output,
  [Parameter(ParameterSetName = 'Record')][ValidateRange(1, 86400)][int]$Seconds,
  [Parameter(ParameterSetName = 'Record')][ValidateRange(1, 60)][int]$Fps = 30,
  [Parameter(ParameterSetName = 'Record')][ValidatePattern('^-?\d+,-?\d+,\d+,\d+$')][string]$Region,
  [Parameter(ParameterSetName = 'Record')][string]$FFmpegPath,
  [Parameter(Mandatory, ParameterSetName = 'StopRecording')][switch]$StopRecording
)

$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
try { $sid = $identity.User } finally { $identity.Dispose() }
$session = (Get-Process -Id $PID).SessionId
$channel = "ComputerCtrl.$session.$($sid.Value)"

. (Join-Path $PSScriptRoot 'screen-recording.ps1')
if ($StopRecording) {
  Stop-ScreenRecording -Channel $channel
} else {
  Start-ScreenRecording -Channel $channel -Output $Output -Seconds $Seconds -Fps $Fps -Region $Region -FFmpegPath $FFmpegPath
}
exit 0
