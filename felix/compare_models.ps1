# Windows version of compare_models.sh: runs THE independent test (round 0) and fresh repeat sets
# (rounds 1..R) on a model and prints one line per round plus the average. Results are also saved in
# logs\eval\<name>_r<K>.out.
#   powershell -ExecutionPolicy Bypass -File ~\robot-ai\felix\compare_models.ps1 models/felix.txt 2 --guide auto --gps-plain off --gps-moving off --goal touch --time-limit long
# Optional first options (before the model): -Servers N (default 8). Needs the simulator ports free.
param([int]$Servers = 8, [Parameter(Mandatory = $true)][string]$Model, [int]$Rounds = 2,
      [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest = @())
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$name = [IO.Path]::GetFileNameWithoutExtension($Model)
if ($Rest -contains "sensed") { $name = "${name}_sensed" }
New-Item -ItemType Directory -Force logs\eval | Out-Null
$results = @()
for ($r = 0; $r -le $Rounds; $r++) {
  $out = "logs\eval\${name}_r$r.out"
  & powershell -ExecutionPolicy Bypass -File .\with_sims.ps1 --servers $Servers --mode test --test-round $r --model $Model @Rest *> $out
  $line = Select-String -Path $out -Pattern "^RESULT" | Select-Object -First 1
  if (-not $line) { Write-Host "round $r failed: see $out"; exit 1 }
  Write-Host $line.Line
  $results += $line.Line
}
# RESULT round K: overall X% (a/b), random moving X%, moving levels X%, plain Expert X%, ...
$sum = @(0.0, 0.0, 0.0, 0.0)
foreach ($l in $results) {
  $m = [regex]::Matches($l, "([0-9.]+)%")
  for ($k = 0; $k -lt 4; $k++) { $sum[$k] += [double]$m[$k].Groups[1].Value }
}
$n = $results.Count
Write-Host ("AVERAGE over {0} rounds ({1}): overall {2:N1}%, random moving {3:N1}%, moving levels {4:N1}%, plain Expert {5:N1}%" -f `
  $n, $Model, ($sum[0] / $n), ($sum[1] / $n), ($sum[2] / $n), ($sum[3] / $n))
