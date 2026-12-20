$ErrorActionPreference = "Stop"
swift --version
swift test
if ($LASTEXITCODE) { throw "Swift tests failed" }
swift build -c release --product IsletBridge
if ($LASTEXITCODE) { throw "Swift build failed" }
$bin = (swift build -c release --show-bin-path | Select-Object -Last 1).Trim()
New-Item bridge -ItemType Directory -Force | Out-Null
Copy-Item "$bin/IsletBridge.exe" bridge/
# 只打包运行库目录，不复制 SDK、编译器或用户目录中的其他文件。
$runtime = (Get-Command swiftCore.dll -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (!$runtime) {
  $runtime = ($env:Path.Split(';') | ForEach-Object { if ($_ -and (Test-Path "$_/swiftCore.dll")) { "$_/swiftCore.dll" } } | Select-Object -First 1)
}
if (!$runtime) {
  $runtime = (Get-ChildItem -Path "$env:LOCALAPPDATA/Programs/Swift","C:/Program Files/Swift" -Filter swiftCore.dll -File -Recurse -ErrorAction SilentlyContinue | Where-Object FullName -match '(x86_64|x64|amd64)' | Select-Object -First 1).FullName
}
if (!$runtime) { throw "Swift runtime not found" }
$dir = Split-Path $runtime
Write-Host "Runtime directory $dir"
Copy-Item "$dir/*.dll" bridge/
Get-ChildItem bridge | Select-Object Name,Length
$env:Path="$env:SystemRoot/System32;$env:SystemRoot"
'{"action":"ping"}' | ./bridge/IsletBridge.exe
if ($LASTEXITCODE) { throw "Swift runtime smoke test failed" }
