# Windows version of with_sims.sh: runs felix_agent with N headless simulators started for it
# (any mode: test, ppo, train, exam). The simulators are stopped when felix_agent ends (also on Ctrl+C).
# Examples (PowerShell, from anywhere):
#   ~\robot-ai\felix\with_sims.ps1 --mode test --model models/felix_moving.txt
#   ~\robot-ai\felix\with_sims.ps1 --servers 12 --mode ppo --init models/felix_moving.txt --test-mazes 40 --minutes 60
#   ~\robot-ai\felix\with_sims.ps1 --watch --mode ppo ...   (--watch: one simulator in a window)
#   ~\robot-ai\felix\with_sims.ps1 --sim frc --port 9201 --servers 14 --mode frc ...   (the FRC field, frc_sim)
# Godot: $env:GODOT, else ~\tools\godot\Godot_v4.7.2-stable_win64_console.exe
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$godot = if ($env:GODOT) { $env:GODOT } else { "$HOME\tools\godot\Godot_v4.7.2-stable_win64_console.exe" }
$sim = "..\felix_sim"
# felix_agent.exe is built with MinGW and needs its runtime DLLs.
if (Test-Path "$HOME\tools\mingw64\bin") { $env:PATH = "$HOME\tools\mingw64\bin;$env:PATH" }
$servers = 8; $port = 9101; $watch = $false; $rest = @()
for ($i = 0; $i -lt $args.Count; $i++) {
  switch ($args[$i]) {
    "--servers" { $servers = [int]$args[++$i] }
    "--port"    { $port = [int]$args[++$i] }
    "--watch"   { $watch = $true }
    "--sim"     { if ($args[++$i] -eq "frc") { $sim = "..\frc_sim" } }
    default     { $rest += $args[$i] }
  }
}

$agent = ".\build_win\felix_agent.exe"
if (-not (Test-Path $agent)) { Write-Host "build first: cd $PWD; cmake -S . -B build_win -G `"MinGW Makefiles`"; cmake --build build_win -j"; exit 1 }
if (-not (Test-Path $godot)) { Write-Host "Godot not found at $godot (set `$env:GODOT)"; exit 1 }
if (-not (Test-Path $sim)) { Write-Host "simulator folder $sim not found"; exit 1 }

Write-Host "Starting $servers simulators on ports $port-$($port + $servers - 1) ..."
New-Item -ItemType Directory -Force logs | Out-Null
$procs = @()
try {
  for ($i = 0; $i -lt $servers; $i++) {
    $p = $port + $i
    # --watch: the first simulator gets a window (it runs at full speed and gets 1/N of the episodes).
    $simArgs = if ($watch -and $i -eq 0) { @("--path", $sim, "--", "--ai", "--spectate", "--bind", "127.0.0.1", "--port", $p) }
               else { @("--headless", "--path", $sim, "--", "--ai", "--bind", "127.0.0.1", "--port", $p) }
    $procs += Start-Process $godot -ArgumentList $simArgs -NoNewWindow -PassThru `
      -RedirectStandardOutput "logs\sim_$p.log" -RedirectStandardError "logs\sim_$p.err.log"
  }
  if ($watch) { Write-Host "Watching: the simulator on port $port has a window. Keep it open (closing it stops the training)." }
  # Wait until every simulator is listening (at most 30 s).
  for ($t = 0; $t -lt 60; $t++) {
    $ready = 0
    for ($i = 0; $i -lt $servers; $i++) {
      if (Select-String -Quiet -Pattern "listening" -Path "logs\sim_$($port + $i).log" -ErrorAction SilentlyContinue) { $ready++ }
    }
    if ($ready -eq $servers) { break }
    Start-Sleep -Milliseconds 500
  }
  if ($ready -ne $servers) { Write-Host "only $ready of $servers simulators started; see logs\sim_*.log"; exit 1 }

  & $agent --port $port --servers $servers @rest
  $code = $LASTEXITCODE
} finally {
  foreach ($p in $procs) { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
}
exit $code
