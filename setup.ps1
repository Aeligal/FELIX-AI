# F.E.L.I.X. setup (Windows PowerShell): finds Godot, builds the AI with MinGW, and adds two short names to your
# PowerShell profile:
#   godot  = your Godot 4.7 console program
#   felix  = felix\build_win\felix_agent.exe, run from the felix folder (so paths like models\felix.txt work)
# Run:  powershell -ExecutionPolicy Bypass -File setup.ps1     (safe to run again: never adds the shortcuts twice)
$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot

$G = Get-ChildItem -Path "$env:USERPROFILE\Downloads", "$env:USERPROFILE\Desktop", "$env:USERPROFILE", (Split-Path $Root) `
  -Filter "Godot_v4.7*console.exe" -Recurse -Depth 3 -ErrorAction SilentlyContinue | Select-Object -First 1
if ($G) { Write-Host "Godot: $($G.FullName)" }
else { Write-Host "Godot 4.7 not found: download it from https://godotengine.org/download and unzip it in Downloads (the AI still builds)." }

foreach ($tool in "cmake", "g++") {
  if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
    Write-Host "$tool not found: see GETTING_STARTED.md, section 1 (then open a NEW PowerShell)."
    exit 1
  }
}
cmake -S "$Root\felix" -B "$Root\felix\build_win" -G "MinGW Makefiles"
if ($LASTEXITCODE) { exit 1 }
cmake --build "$Root\felix\build_win" -j
if ($LASTEXITCODE) { exit 1 }

$Mark = "# F.E.L.I.X. shortcuts"
if (-not (Test-Path $PROFILE)) { New-Item -ItemType File -Force -Path $PROFILE | Out-Null }
if (Select-String -Path $PROFILE -Pattern $Mark -SimpleMatch -Quiet) {
  Write-Host "Shortcuts already in $PROFILE."
} else {
  Add-Content $PROFILE $Mark
  if ($G) { Add-Content $PROFILE "Set-Alias godot '$($G.FullName)'" }
  Add-Content $PROFILE "function felix { Push-Location '$Root\felix'; try { & '.\build_win\felix_agent.exe' @args } finally { Pop-Location } }"
  Write-Host "Added godot and felix to $PROFILE."
}
Write-Host "PowerShell must be allowed to run your profile once:  Set-ExecutionPolicy -Scope CurrentUser RemoteSigned"
Write-Host "Then open a new PowerShell and try:  felix --help"
