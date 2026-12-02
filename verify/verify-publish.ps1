#requires -Version 5.1
<#
  verify-publish.ps1 — 发布前脱敏检查。
  把 plugins 目录里的每个文件当成要公开的内容来扫：绝对路径、用户名、机器名、邮箱、IP、
  UNC 路径、私钥/令牌样式、长十六进制串；PNG 额外检查文本/EXIF 块。

  用法：powershell -NoProfile -ExecutionPolicy Bypass -File .\verify-publish.ps1 [-Json]
  退出码：0 无命中；1 有命中。无法核实的项目单独列在报告中。
#>
param([switch]$Json)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$self = $MyInvocation.MyCommand.Name

function New-Pattern([string]$name, [string]$regex) {
  [pscustomobject]@{ name = $name; regex = [regex]::new($regex) }
}

$patterns = @(
  (New-Pattern 'absolute-path' '(?<![A-Za-z])[A-Za-z]:[\\/]')
  (New-Pattern 'user-profile' '[\\/]Users[\\/]')
  (New-Pattern 'unc-path' '\\\\[A-Za-z0-9._-]+\\')
  (New-Pattern 'email' '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}')
  (New-Pattern 'ipv4' '\b(?:\d{1,3}\.){3}\d{1,3}\b')
  (New-Pattern 'long-hex' '\b[0-9a-fA-F]{32,}\b')
  (New-Pattern 'private-key' 'BEGIN (RSA |OPENSSH |EC |PGP )?PRIVATE KEY')
  (New-Pattern 'secret-assignment' '(?i)(api[_-]?key|secret|password|passwd|token)\s*[:=]\s*\S{6,}')
)
if ($env:USERNAME) { $patterns += New-Pattern 'env-username' ([regex]::Escape($env:USERNAME)) }
if ($env:COMPUTERNAME) { $patterns += New-Pattern 'env-computername' ([regex]::Escape($env:COMPUTERNAME)) }

$textExtensions = @('.ps1', '.cs', '.md', '.json', '.tsv', '.txt', '.yml', '.yaml', '.svg', '.js', '.mjs')
$findings = New-Object System.Collections.ArrayList
$unverified = New-Object System.Collections.ArrayList
$scanned = 0

$items = Get-ChildItem -LiteralPath $Root | Where-Object { $_.Name -notin 'node_modules', '.git' }
$files = foreach ($item in $items) {
  if ($item.PSIsContainer) { Get-ChildItem -LiteralPath $item.FullName -Recurse -File }
  else { $item }
}
$files = $files | Where-Object { $_.Name -ne $self }
foreach ($file in $files) {
  $scanned++
  $ext = $file.Extension.ToLowerInvariant()
  if ($textExtensions -contains $ext) {
    $lineNo = 0
    foreach ($line in (Get-Content -LiteralPath $file.FullName -Encoding UTF8)) {
      $lineNo++
      foreach ($p in $patterns) {
        if ($p.regex.IsMatch($line)) {
          [void]$findings.Add([pscustomobject]@{
              file = $file.FullName.Substring($Root.Length).TrimStart('\')
              line = $lineNo
              rule = $p.name
            })
        }
      }
    }
  } elseif ($ext -eq '.png') {
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    $ascii = [Text.Encoding]::ASCII.GetString($bytes)
    foreach ($chunk in @('tEXt', 'iTXt', 'zTXt', 'eXIf')) {
      if ($ascii.Contains($chunk)) {
        [void]$findings.Add([pscustomobject]@{
            file = $file.FullName.Substring($Root.Length).TrimStart('\')
            line = 0
            rule = ('png-' + $chunk)
          })
      }
    }
  } else {
    [void]$unverified.Add($file.FullName.Substring($Root.Length).TrimStart('\'))
  }
}

$report = [pscustomobject]@{
  scanned = $scanned
  findings = $findings.ToArray()
  unverified = $unverified.ToArray()
  ok = ($findings.Count -eq 0)
}

if ($Json) {
  $report | ConvertTo-Json -Depth 5
} else {
  "扫描文件：$scanned"
  if ($findings.Count -eq 0) {
    '命中：无'
  } else {
    '命中：'
    $findings | ForEach-Object { "  {0}:{1}  [{2}]" -f $_.file, $_.line, $_.rule }
  }
  ''
  if ($unverified.Count -gt 0) {
    '无法核实（需人工确认）：'
    $unverified | ForEach-Object { "  $_" }
  } else {
    '无法核实：无'
  }
  ''
  '注意：本脚本只能检查文件内容与 PNG 文本块；NTFS ACL、备用数据流、文件时间戳、'
  '      以及截图背后是否包含他人信息，仍需人工确认。'
}
exit ([int](-not $report.ok))
