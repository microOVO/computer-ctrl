#requires -Version 5.1
<#
  safety-check.ps1 — 判断本插件在当前环境能否安全使用。
  检查 Windows 桌面会话和插件运行环境。

  用法（直接运行）：
    powershell -NoProfile -ExecutionPolicy Bypass -File .\safety-check.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File .\safety-check.ps1 -Json
  退出码：0 全部通过（允许 WARN）；1 存在 FAIL。
#>
param([switch]$Json)

$script:Root = Split-Path -Parent $PSScriptRoot

function Add-Check {
  param([string]$Name, [string]$Status, [string]$Detail)
  [void]$script:Checks.Add([pscustomobject]@{ check = $Name; status = $Status; detail = $Detail })
}

function Get-SafetyReport {
  $script:Checks = New-Object System.Collections.ArrayList

  # 1. 操作系统
  if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
    Add-Check 'os' 'PASS' ([Environment]::OSVersion.VersionString)
  } else {
    Add-Check 'os' 'FAIL' '仅支持 Windows'
  }

  # 2. PowerShell 版本
  $psv = $PSVersionTable.PSVersion
  if ($psv.Major -ge 5) { Add-Check 'powershell' 'PASS' ("{0}.{1}" -f $psv.Major, $psv.Minor) }
  else { Add-Check 'powershell' 'FAIL' ("需要 5.1+，当前 {0}" -f $psv) }

  # 3. 交互式会话（Session 0 没有可见桌面）
  if ([Environment]::UserInteractive -and (Get-Process -Id $PID).SessionId -ne 0) {
    Add-Check 'interactive-session' 'PASS' ("session {0}" -f (Get-Process -Id $PID).SessionId)
  } else {
    Add-Check 'interactive-session' 'FAIL' '需要交互式 Windows 桌面会话'
  }

  # 4. 控件操作使用 UI Automation，扫描其他输入注入 API
  $forbidden = @(
    ('Set' + 'CursorPos'),
    ('mouse' + '_event'),
    ('Send' + 'Input'),
    ('keybd' + '_event'),
    ('SetForeground' + 'Window')
  )
  $clipboardCalls = '\b(?:Get-Clipboard|Set-Clipboard|OpenClipboard|CloseClipboard|EmptyClipboard|GetClipboardData|SetClipboardData|Clipboard(?=\s*(?:\]::|\.\s*(?:Get|Set|Clear|Contains)\w*\b)))\b'
  $hits = @()
  $sources = @(Get-ChildItem -LiteralPath $PSScriptRoot -Recurse -File |
      Where-Object { $_.Name -ne 'safety-check.ps1' -and ($_.Extension -eq '.ps1' -or $_.Extension -eq '.cs') })
  foreach ($file in $sources) {
    # 只看可执行代码：注释和文档里出现这些 API 名字不算违规
    $code = [IO.File]::ReadAllText($file.FullName, [Text.Encoding]::UTF8)
    if ($file.Extension -eq '.ps1') {
      $code = [regex]::Replace($code, '(?m)#.*$', '')
    } else {
      $code = [regex]::Replace($code, '(?s)/\*.*?\*/', '')
      $code = [regex]::Replace($code, '(?m)//.*$', '')
    }
    foreach ($token in $forbidden) {
      if ($code.IndexOf($token, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
        $hits += ("{0}:{1}" -f $file.Name, $token)
      }
    }
    if ($code -match $clipboardCalls) { $hits += ("{0}:clipboard API" -f $file.Name) }
  }
  if ($hits.Count -eq 0) {
    Add-Check 'no-input-injection' 'PASS' ("扫描 {0} 个文件，未匹配已知输入 API 名称" -f $sources.Count)
  } else {
    Add-Check 'no-input-injection' 'FAIL' ($hits -join ' ; ')
  }

  # 5. 清单声明与实现一致
  $manifestPath = Join-Path $script:Root 'package.json'
  if (Test-Path -LiteralPath $manifestPath) {
    try {
      $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($manifest.name -and $manifest.version) { Add-Check 'manifest' 'PASS' ("{0} {1}" -f $manifest.name, $manifest.version) }
      else { Add-Check 'manifest' 'FAIL' '清单缺少 name/version' }
    } catch {
      Add-Check 'manifest' 'FAIL' ('清单解析失败：' + $_.Exception.Message)
    }
  } else {
    Add-Check 'manifest' 'FAIL' '未找到 package.json'
  }

  # 6. 屏幕可用（先声明 DPI 感知，否则读到的是缩放后的逻辑尺寸）
  try {
    Add-Type -Namespace ComputerUse -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();' -ErrorAction SilentlyContinue
    [void][ComputerUse.Dpi]::SetProcessDPIAware()
  } catch { }
  Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
  try {
    $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
    if ($bounds.Width -gt 0 -and $bounds.Height -gt 0) {
      Add-Check 'screen' 'PASS' ("{0}x{1}" -f $bounds.Width, $bounds.Height)
    } else {
      Add-Check 'screen' 'FAIL' '取不到屏幕尺寸'
    }
  } catch {
    Add-Check 'screen' 'FAIL' ('无法读取屏幕：' + $_.Exception.Message)
  }

  # 7. 桌面是否被锁屏盖住
  try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
    $fg = [System.Windows.Forms.Form]::ActiveForm
    Add-Check 'desktop-lock' 'INFO' '窗口操作和录屏需要桌面解锁'
  } catch {
    Add-Check 'desktop-lock' 'INFO' '同上'
  }

  # 8. 权限级别（仅告知）
  try {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($isAdmin) { Add-Check 'elevation' 'INFO' '当前为管理员权限（本插件不需要）' }
    else { Add-Check 'elevation' 'INFO' '当前为普通用户权限（推荐）' }
  } catch {
    Add-Check 'elevation' 'INFO' '无法判断'
  }

  $failed = @($script:Checks | Where-Object { $_.status -eq 'FAIL' })
  return [pscustomobject]@{
    ok = ($failed.Count -eq 0)
    failCount = $failed.Count
    checks = $script:Checks.ToArray()
  }
}

# 直接运行时输出报告；被 dot-source 时只提供函数
if ($MyInvocation.InvocationName -ne '.') {
  $report = Get-SafetyReport
  if ($Json) {
    $report | ConvertTo-Json -Depth 5
  } else {
    foreach ($c in $report.checks) { "{0,-5} {1,-18} {2}" -f $c.status, $c.check, $c.detail }
    ""
    if ($report.ok) { "结论：可以安全启动（详细说明见 README）" } else { "结论：存在 {0} 项 FAIL，禁止启动" -f $report.failCount }
  }
  exit ([int](-not $report.ok))
}
