#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

try {
  $request = [Console]::In.ReadToEnd() | ConvertFrom-Json
  if ($request.operation -eq 'record') {
    $recordArgs = @{ Record = $true; Output = $request.output; Seconds = $request.seconds; Fps = $request.fps }
    if ($request.region) { $recordArgs.Region = $request.region }
    & (Join-Path $PSScriptRoot 'pointer.ps1') @recordArgs
    exit $LASTEXITCODE
  }

  if (-not [Environment]::UserInteractive -or (Get-Process -Id $PID).SessionId -eq 0) {
    throw 'Connect the server from an interactive Windows session.'
  }
  Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase, System.Drawing
  $reference = @(
    [Windows.Automation.AutomationElement].Assembly.Location
    [Windows.Automation.AutomationElementIdentifiers].Assembly.Location
    [Windows.Rect].Assembly.Location
    [Drawing.Bitmap].Assembly.Location
    'System.Core.dll'
  ) | Select-Object -Unique
  Add-Type -Path (Join-Path $PSScriptRoot 'computer-window.cs') -ReferencedAssemblies $reference

  $result = switch ($request.operation) {
    'list' { @{ windows = [ComputerWindow]::List() } }
    'observe' { [ComputerWindow]::Observe($request.window, $request.screenshot) }
    { $_ -in 'click','set_text' } {
      [ComputerWindow]::Act($request.window, $request.element, $request.operation, $request.text)
      @{ ok = $true }
    }
    default { throw 'Unknown desktop operation.' }
  }
  [Console]::WriteLine(($result | ConvertTo-Json -Depth 8 -Compress))
} catch {
  [Console]::Error.WriteLine($_.Exception.GetBaseException().Message)
  exit 1
}

