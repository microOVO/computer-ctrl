# Windows PowerShell implementation of the explicit recording commands.

function Stop-ScreenRecording {
  param([string]$Channel)

  $stop = $null
  if (-not [Threading.EventWaitHandle]::TryOpenExisting("Local\$Channel.Record.Stop", [ref]$stop)) {
    'Computer Ctrl is not recording'
    return
  }

  try { [void]$stop.Set() } finally { $stop.Dispose() }
  'Recording stop requested. See the recording terminal for the saved path.'
}

function Resolve-RecordingEncoder {
  param([string]$FFmpegPath)

  if ($FFmpegPath) {
    $encoder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($FFmpegPath)
    if (-not [IO.File]::Exists($encoder)) { throw "FFmpeg was not found at '$encoder'." }
    return $encoder
  }

  $application = Get-Command ffmpeg.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($application) { return $application.Source }

  $encoder = Join-Path $env:LOCALAPPDATA 'ComputerCtrl\tools\ffmpeg.exe'
  if ([IO.File]::Exists($encoder)) { return $encoder }
  throw 'Install FFmpeg with gdigrab and libx264, or supply -FFmpegPath.'
}

function Start-ScreenRecording {
  param(
    [string]$Channel,
    [string]$Output,
    [int]$Seconds,
    [int]$Fps,
    [string]$Region,
    [string]$FFmpegPath
  )

  $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
  if ([IO.Path]::GetExtension($destination) -ine '.mp4') { throw '-Output must end in .mp4.' }
  $folder = [IO.Path]::GetDirectoryName($destination)
  if (-not [IO.Directory]::Exists($folder)) { throw "Output directory does not exist: '$folder'." }
  if (Test-Path -LiteralPath $destination) { throw "Output already exists: '$destination'." }
  if (-not [Environment]::UserInteractive -or (Get-Process -Id $PID).SessionId -eq 0) {
    throw 'Screen recording requires an interactive Windows desktop.'
  }

  $encoder = Resolve-RecordingEncoder -FFmpegPath $FFmpegPath
  $tempPath = Join-Path $folder ('.pointer-recording-' + [guid]::NewGuid().ToString('N') + '.mp4')
  $encoderArgs = @('-hide_banner', '-loglevel', 'error', '-n', '-stdin', '-f', 'gdigrab', '-framerate', $Fps, '-draw_mouse', '1')
  if ($Region) {
    $bounds = $Region.Split(',')
    $left = [int]$bounds[0]
    $top = [int]$bounds[1]
    $width = [int]$bounds[2]
    $height = [int]$bounds[3]
    if ($width -lt 2 -or $height -lt 2) { throw '-Region width and height must be at least 2 pixels.' }
    $encoderArgs += @('-offset_x', $left, '-offset_y', $top, '-video_size', ('{0}x{1}' -f $width, $height))
  }
  $encoderArgs += @('-i', 'desktop')
  if ($Seconds -gt 0) { $encoderArgs += @('-t', $Seconds) }
  $encoderArgs += @(
    '-an', '-vf', 'pad=ceil(iw/2)*2:ceil(ih/2)*2',
    '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '23', '-pix_fmt', 'yuv420p',
    '-movflags', '+faststart', '-abort_on', 'empty_output', ('"' + $tempPath + '"')
  )

  $mutex = [Threading.Mutex]::new($false, "Local\$Channel.Record")
  $ownsMutex = $false
  $stop = $null
  $job = $null
  $process = $null
  $completed = $false
  try {
    try { $ownsMutex = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
    if (-not $ownsMutex) { throw 'Computer Ctrl is already recording in this session.' }

    $created = $false
    $stop = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::ManualReset, "Local\$Channel.Record.Stop", [ref]$created)
    if (-not $created) { [void]$stop.Reset() }
    Add-Type -Path (Join-Path $PSScriptRoot 'recording-job.cs')
    $job = [RecordingJob]::Create()

    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $encoder
    $info.Arguments = $encoderArgs -join ' '
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($info)
    try { $job.Add($process) }
    catch {
      if (-not $process.HasExited) {
        try { $process.Kill() } catch [InvalidOperationException] { }
        $process.WaitForExit()
        throw
      }
    }
    $errors = $process.StandardError.ReadToEndAsync()

    Write-Host "Recording desktop to '$destination'. Use -StopRecording to save and stop."
    while (-not $process.WaitForExit(100)) {
      if ($stop.WaitOne(0)) {
        try { $process.StandardInput.WriteLine('q') } catch [IO.IOException] { }
        if (-not $process.WaitForExit(15000)) { throw 'FFmpeg timed out while saving the recording.' }
        break
      }
    }

    $details = $errors.GetAwaiter().GetResult().Trim()
    if ($process.ExitCode -ne 0 -or -not [IO.File]::Exists($tempPath) -or [IO.FileInfo]::new($tempPath).Length -eq 0) {
      if (-not $details) { $details = 'No video was written.' }
      throw "Recording failed (FFmpeg exit code $($process.ExitCode)). $details"
    }
    $completed = $true
    try { [IO.File]::Move($tempPath, $destination) }
    catch { throw "Recording was saved to '$tempPath'. Could not move it to '$destination'. $($_.Exception.Message)" }
    "Saved recording: $destination"
  } finally {
    if ($null -ne $job) { $job.Dispose() }
    if ($null -ne $process) {
      try { [void]$process.WaitForExit(3000) } finally { $process.Dispose() }
    }
    if (-not $completed -and [IO.File]::Exists($tempPath)) {
      Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
    }
    if ($null -ne $stop) { $stop.Dispose() }
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
  }
}

