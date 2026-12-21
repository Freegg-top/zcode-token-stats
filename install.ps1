param(
  [ValidateSet('menu', 'apply', 'remove', 'check', 'ensure')]
  [string]$Action = 'menu',
  [string]$ZCodePath = '',
  [switch]$NoPause,
  [switch]$Relaunch   # start ZCode again after installing or removing
)

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$directRuntime = Join-Path $env:LOCALAPPDATA 'ZCodeTokenStats\direct'

function Test-ZCodeExe([string]$Path) {
  return $Path -and (Test-Path -LiteralPath $Path -PathType Leaf) -and ((Split-Path -Leaf $Path) -ieq 'ZCode.exe')
}

function Find-ZCode {
  $candidates = New-Object System.Collections.Generic.List[string]

  if ($ZCodePath) {
    if (Test-Path -LiteralPath $ZCodePath -PathType Leaf) {
      if ((Split-Path -Leaf $ZCodePath) -ieq 'app.asar') {
        $candidates.Add((Join-Path (Split-Path -Parent (Split-Path -Parent $ZCodePath)) 'ZCode.exe'))
      } else {
        $candidates.Add($ZCodePath)
      }
    } elseif (Test-Path -LiteralPath $ZCodePath -PathType Container) {
      $candidates.Add((Join-Path $ZCodePath 'ZCode.exe'))
    }
  }

  Get-Process -Name ZCode -ErrorAction SilentlyContinue | ForEach-Object {
    if ($_.Path) { $candidates.Add($_.Path) }
  }

  $candidates.Add((Join-Path $env:LOCALAPPDATA 'Programs\ZCode\ZCode.exe'))
  $candidates.Add((Join-Path $env:ProgramFiles 'ZCode\ZCode.exe'))
  if (${env:ProgramFiles(x86)}) {
    $candidates.Add((Join-Path ${env:ProgramFiles(x86)} 'ZCode\ZCode.exe'))
  }
  if ($env:ZCODE_HOME) { $candidates.Add((Join-Path $env:ZCODE_HOME 'ZCode.exe')) }

  $uninstallRoots = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
  )
  foreach ($root in $uninstallRoots) {
    try {
      Get-ItemProperty -Path $root -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like '*ZCode*' } |
        ForEach-Object {
          if ($_.InstallLocation) {
            $candidates.Add((Join-Path $_.InstallLocation 'ZCode.exe'))
          }
          if ($_.DisplayIcon) {
            $icon = ($_.DisplayIcon -replace ',\d+\s*$', '').Trim('"')
            if ($icon) { $candidates.Add($icon) }
          }
        }
    } catch {}
  }

  foreach ($candidate in $candidates | Select-Object -Unique) {
    if (Test-ZCodeExe $candidate) { return (Resolve-Path -LiteralPath $candidate).Path }
  }
  return $null
}

function Resolve-ZCode {
  $exe = Find-ZCode
  if (-not $exe) {
    Write-Host '未自动找到 ZCode。' -ForegroundColor Yellow
    $entered = Read-Host '请输入 ZCode.exe 的完整路径（直接回车取消）'
    if ($entered) {
      $script:ZCodePath = $entered.Trim('"')
      $exe = Find-ZCode
    }
  }
  if (-not $exe) {
    throw '未找到 ZCode。请先安装 ZCode，或用 -ZCodePath 指定 ZCode.exe。'
  }
  return $exe
}

function Stop-ZCodeForPatch {
  $running = @(Get-Process -Name ZCode -ErrorAction SilentlyContinue)
  if ($running.Count -eq 0) { return }

  Write-Host ''
  Write-Host 'ZCode 正在运行，安装/卸载前必须完全退出。' -ForegroundColor Yellow
  $answer = Read-Host '是否现在自动关闭 ZCode？请先保存工作 [Y/N]'
  if ($answer -notmatch '^[Yy]') {
    Write-Host '请手动完全退出 ZCode（包括托盘）后重新运行本安装器。' -ForegroundColor Yellow
    throw 'ZCode is still running.'
  }

  $running | ForEach-Object {
    try { [void]$_.CloseMainWindow() } catch {}
  }
  Start-Sleep -Seconds 3
  $remaining = @(Get-Process -Name ZCode -ErrorAction SilentlyContinue)
  if ($remaining.Count -gt 0) {
    $remaining | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
  }
  if (@(Get-Process -Name ZCode -ErrorAction SilentlyContinue).Count -gt 0) {
    throw 'ZCode 仍在运行，请从托盘退出后重试。'
  }
}

function Install-DirectRuntime {
  $legacyBackup = Join-Path $env:LOCALAPPDATA 'ZCodeTokenStats\backup'
  if (Test-Path -LiteralPath $legacyBackup) {
    Remove-Item -LiteralPath $legacyBackup -Recurse -Force -ErrorAction SilentlyContinue
  }
  if (Test-Path -LiteralPath $directRuntime) {
    Remove-Item -LiteralPath $directRuntime -Recurse -Force
  }
  New-Item -ItemType Directory -Path $directRuntime -Force | Out-Null
  Copy-Item -LiteralPath (Join-Path $scriptRoot 'src') -Destination $directRuntime -Recurse -Force
}

function Remove-DirectRuntime {
  if (Test-Path -LiteralPath $directRuntime) {
    Remove-Item -LiteralPath $directRuntime -Recurse -Force -ErrorAction SilentlyContinue
  }
}

function Set-DirectEnvironment {
  $env:ZTS_DIRECT = '1'
  $env:ZTS_LOADER = Join-Path $directRuntime 'src\main-loader.cjs'
}

function Clear-DirectEnvironment {
  Remove-Item Env:ZTS_DIRECT -ErrorAction SilentlyContinue
  Remove-Item Env:ZTS_LOADER -ErrorAction SilentlyContinue
}

function Invoke-Patch([string]$Exe, [string]$Operation, [string]$Asar) {
  $env:ELECTRON_RUN_AS_NODE = '1'
  $env:ELECTRON_NO_ASAR = '1'
  Set-DirectEnvironment
  try {
    $script = Join-Path $scriptRoot 'patch.js'
    $process = Start-Process -FilePath $Exe -ArgumentList @(
      ('"' + $script + '"'),
      $Operation,
      ('"' + $Asar + '"')
    ) -WorkingDirectory $scriptRoot -NoNewWindow -Wait -PassThru
    return $process.ExitCode
  } finally {
    Remove-Item Env:ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue
    Remove-Item Env:ELECTRON_NO_ASAR -ErrorAction SilentlyContinue
    Clear-DirectEnvironment
  }
}

function Invoke-PatchCaptured([string]$Exe, [string]$Operation, [string]$Asar) {
  $stdout = Join-Path $env:TEMP ('zts-' + [guid]::NewGuid().ToString('N') + '.out')
  $stderr = Join-Path $env:TEMP ('zts-' + [guid]::NewGuid().ToString('N') + '.err')
  $env:ELECTRON_RUN_AS_NODE = '1'
  $env:ELECTRON_NO_ASAR = '1'
  Set-DirectEnvironment
  try {
    $script = Join-Path $scriptRoot 'patch.js'
    $process = Start-Process -FilePath $Exe -ArgumentList @(
      ('"' + $script + '"'),
      $Operation,
      ('"' + $Asar + '"')
    ) -WorkingDirectory $scriptRoot -NoNewWindow -Wait -PassThru `
      -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    $text = ''
    if (Test-Path -LiteralPath $stdout) { $text += (Get-Content -LiteralPath $stdout -Raw -ErrorAction SilentlyContinue) }
    if (Test-Path -LiteralPath $stderr) { $text += (Get-Content -LiteralPath $stderr -Raw -ErrorAction SilentlyContinue) }
    return [pscustomobject]@{ Code = $process.ExitCode; Text = $text.Trim() }
  } finally {
    Remove-Item Env:ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue
    Remove-Item Env:ELECTRON_NO_ASAR -ErrorAction SilentlyContinue
    Clear-DirectEnvironment
    Remove-Item -LiteralPath $stdout,$stderr -Force -ErrorAction SilentlyContinue
  }
}

function Wait-AnyKey {
  if ($NoPause) { return }
  Write-Host ''
  Write-Host '按任意键退出...' -ForegroundColor Yellow
  try {
    [void]$Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
  } catch {
    [void](Read-Host)
  }
  Write-Host ''
}

function Write-Section([string]$Title) {
  Write-Host ''
  Write-Host ('  ' + $Title) -ForegroundColor Cyan
  Write-Host '  ------------------------------------' -ForegroundColor DarkGray
}

function Get-OverlayState([string]$Exe, [string]$Asar) {
  $result = Invoke-PatchCaptured $Exe 'check' $Asar
  if ($result.Code -ne 0) {
    if ($result.Text) { Write-Host $result.Text -ForegroundColor DarkGray }
    throw "检查失败，退出码 $($result.Code)。"
  }
  $status = $null
  try { $status = $result.Text | ConvertFrom-Json } catch {}
  if (-not $status) { Write-Host $result.Text }
  return $status
}

function Show-OverlayState($Status) {
  if (-not $Status) { return }
  Write-Section '当前状态'
  Write-Host ('  渲染补丁    ' + $(if ($Status.patched) { '已安装' } else { '未安装' })) -ForegroundColor $(if ($Status.patched) { 'Green' } else { 'Yellow' })
  Write-Host ('  SQLite 数据层  ' + $(if ($Status.patched) { '已启用' } else { '未启用' })) -ForegroundColor $(if ($Status.patched) { 'Green' } else { 'Yellow' })
  Write-Host ('  后台兼容补丁  ' + $(if ($Status.cliPatched) { '保留' } else { '未安装（direct 模式）' })) -ForegroundColor DarkGray
  Write-Host ('  自动适配    ' + $(if ($Status.autoAdaptable) { '支持' } else { '不支持' }))
  if ($Status.component) { Write-Host ('  组件标识    ' + $Status.component) -ForegroundColor DarkGray }
  Write-Host ''
  Write-Host '  检查完成。' -ForegroundColor Green
}

function Invoke-Check([string]$Exe, [string]$Asar) {
  Write-Host '  正在检查当前状态...' -ForegroundColor DarkGray
  Show-OverlayState (Get-OverlayState $Exe $Asar)
}

function Invoke-Ensure([string]$Exe, [string]$Asar) {
  # Entry point of the launcher: repair the overlay while ZCode is closed, then open it.
  # ZCode ends every process it started when it quits, so the repair has to come from
  # outside; the launcher is that outside process.
  if (@(Get-Process -Name ZCode -ErrorAction SilentlyContinue).Count -gt 0) {
    Write-Host '  ZCode 正在运行，直接打开。' -ForegroundColor DarkGray
    Start-Process -FilePath $Exe
    return
  }
  $status = Get-OverlayState $Exe $Asar
  if ($status -and $status.patched) {
    Write-Host '  统计胶囊已注入，无需处理。' -ForegroundColor Green
  } else {
    Invoke-ApplyRemove $Exe $Asar 'apply'
  }
  Start-Process -FilePath $Exe
  Write-Host '  已重新打开 ZCode。' -ForegroundColor Gray
}

function Invoke-ApplyRemove([string]$Exe, [string]$Asar, [string]$Operation) {
  Stop-ZCodeForPatch
  Write-Section $(if ($Operation -eq 'apply') { '安装 / 更新' } else { '卸载' })
  if ($Operation -eq 'apply') {
    Install-DirectRuntime
    Write-Host '  正在应用 SQLite 数据层和渲染补丁...' -ForegroundColor DarkGray
  } else {
    Write-Host '  正在恢复 ZCode 原始文件...' -ForegroundColor DarkGray
  }
  $result = Invoke-PatchCaptured $Exe $Operation $Asar
  if ($result.Code -ne 0) {
    if ($result.Text) { Write-Host $result.Text -ForegroundColor DarkGray }
    throw "操作失败，退出码 $($result.Code)。已尝试按备份恢复原包。"
  }
  Write-Host ''
  if ($Operation -eq 'apply') {
    Write-Host '  ✓ 安装完成' -ForegroundColor Green
  } else {
    Remove-DirectRuntime
    Write-Host '  ✓ 卸载完成' -ForegroundColor Green
    Write-Host '    已恢复原始文件。' -ForegroundColor Gray
  }
  # The patched files only load when ZCode starts, so offer to start it.
  if ($Relaunch) {
    Start-Process -FilePath $Exe
    Write-Host '    已重新打开 ZCode。' -ForegroundColor Gray
  } elseif (-not $NoPause) {
    $answer = Read-Host '    是否现在重新打开 ZCode？[Y/N]'
    if ($answer -match '^[Yy]') { Start-Process -FilePath $Exe }
  }
}

function Show-Banner {
  Clear-Host
  Write-Host ''
  Write-Host '  ZCode Token Stats 1.1.0' -ForegroundColor Cyan
  Write-Host '  ------------------------------------' -ForegroundColor DarkGray
  Write-Host '  Token / 速度 / 子代理用量' -ForegroundColor Gray
  Write-Host ''
}

function Show-Menu {
  Write-Host '  请选择操作' -ForegroundColor White
  Write-Host ''
  Write-Host '  [1]  安装 / 更新' -ForegroundColor Green
  Write-Host '       应用补丁并保留安全备份' -ForegroundColor DarkGray
  Write-Host '  [2]  卸载' -ForegroundColor Yellow
  Write-Host '       恢复 ZCode 原始文件' -ForegroundColor DarkGray
  Write-Host '  [3]  检查状态' -ForegroundColor Cyan
  Write-Host '       查看补丁和适配状态' -ForegroundColor DarkGray
  Write-Host '  [4]  退出' -ForegroundColor Gray
  Write-Host ''
  $choice = Read-Host '  输入选项 (1-4)'
  switch ($choice.Trim()) {
    '1' { return 'apply' }
    '2' { return 'remove' }
    '3' { return 'check' }
    '4' { return 'exit' }
    default {
      Write-Host '  无效选项，请重新输入。' -ForegroundColor Yellow
      Start-Sleep -Milliseconds 700
      return Show-Menu
    }
  }
}

try {
  Show-Banner

  $operation = $Action
  if ($operation -eq 'menu') {
    $operation = Show-Menu
    if ($operation -eq 'exit') { exit 0 }
  }

  $exe = Resolve-ZCode
  $asar = Join-Path (Split-Path -Parent $exe) 'resources\app.asar'
  if (-not (Test-Path -LiteralPath $asar -PathType Leaf)) {
    throw "未找到 app.asar：$asar"
  }
  Write-Host ('  ZCode  ' + $exe) -ForegroundColor DarkGray
  Write-Host ''

  if ($operation -eq 'check') {
    Invoke-Check $exe $asar
  } elseif ($operation -eq 'ensure') {
    Invoke-Ensure $exe $asar
  } else {
    Invoke-ApplyRemove $exe $asar $operation
  }
  Wait-AnyKey
  exit 0
} catch {
  Write-Host ''
  Write-Host ('  错误：' + $_.Exception.Message) -ForegroundColor Red
  Write-Host '  补丁操作失败时，patch.js 会按备份恢复原包。' -ForegroundColor DarkGray
  Wait-AnyKey
  exit 1
}
