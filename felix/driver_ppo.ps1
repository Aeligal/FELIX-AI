# Driver plan stage 5 on Windows (the laptop), 24/7: starts N Godot driver worlds (frc_sim/tests/driver_server.gd,
# ports 9500..), runs felix_driver_ppo in rounds of $Minutes, each round continuing from the best driver so far
# (models/driver/driver_ppo.txt, else driver_dag2.txt). Stop: create felix\logs\STOP_DRIVER_PPO.
#   powershell -ExecutionPolicy Bypass -File driver_ppo.ps1 [-Servers 16] [-Minutes 360]
param([int]$Servers = 16, [int]$Minutes = 360, [int]$Port = 9500)
Set-Location $PSScriptRoot
$godot = if ($env:GODOT) { $env:GODOT } else { "$HOME\tools\godot\Godot_v4.7.2-stable_win64_console.exe" }
if (-not (Test-Path $godot)) { Write-Host "Godot not found at $godot (set `$env:GODOT)"; exit 1 }
$exe = if (Test-Path build_win\felix_driver_ppo.exe) { "build_win\felix_driver_ppo.exe" } else { "build\felix_driver_ppo.exe" }
New-Item -ItemType Directory -Force logs | Out-Null
# Godot's _console.exe starts a second Godot process: stopping the one Start-Process returns leaves the world running
# and holding its port. Stop every driver world by its command line instead.
function Stop-Worlds {
  Get-CimInstance Win32_Process -Filter "Name LIKE 'Godot%'" | Where-Object { $_.CommandLine -match 'driver_server\.gd' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
$round = 0
while (-not (Test-Path logs\STOP_DRIVER_PPO)) {
  $round += 1
  Stop-Worlds
  Start-Sleep -Seconds 2
  $init = if (Test-Path models\driver\driver_ppo.txt) { "models/driver/driver_ppo.txt" } else { "models/driver/driver_dag2.txt" }
  $procs = @()
  for ($k = 0; $k -lt $Servers; $k++) {
    $procs += Start-Process $godot -ArgumentList @("--headless", "--path", "..\frc_sim", "--script", "res://tests/driver_server.gd", "--", "--port", ($Port + $k)) `
      -NoNewWindow -PassThru -RedirectStandardOutput "logs\driver_server_$k.out" -RedirectStandardError "logs\driver_server_$k.err"
  }
  Start-Sleep -Seconds 5
  Write-Host ("{0}  round {1}: PPO from {2}, {3} worlds, {4} min" -f (Get-Date -Format "MM-dd HH:mm"), $round, $init, $Servers, $Minutes)
  & $exe --init $init --out models/driver/driver_ppo.txt --log logs/driver_ppo.csv --servers $Servers --port $Port `
    --minutes $Minutes --seed $round --validate-every 10
  Write-Host ("{0}  round {1} ended (exit {2})" -f (Get-Date -Format "MM-dd HH:mm"), $round, $LASTEXITCODE)
  foreach ($p in $procs) { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
  Stop-Worlds
  # A failed round (e.g. a world did not start) waits 5 min instead of retrying in a tight loop.
  Start-Sleep -Seconds $(if ($LASTEXITCODE -ne 0 -and $Minutes -gt 1) { 300 } else { 10 })
}
