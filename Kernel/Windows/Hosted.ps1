param([Parameter(Mandatory)][ValidateSet('gecko','chromium')][string]$Engine,
      [ValidateSet('setup','prepare','bootstrap','build')][string]$Phase = 'setup')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:PYTHONUNBUFFERED = '1'
# mach 在 bootstrap 结束时用 Python 默认编码重读 mozconfig，显式使用源码的 UTF-8。
$env:PYTHONUTF8 = '1'
# 安装工具只允许在一次性的 GitHub 托管 Windows 虚机运行，用户的工作机使用 README 的手动流程。
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') {
    throw 'Requires an ephemeral GitHub-hosted Windows runner'
}
$work = 'D:\ik'
$free = (Get-PSDrive D).Free / 1GB
Write-Host "Free GiB: $free, CPU: $env:NUMBER_OF_PROCESSORS"
if ($Phase -eq 'prepare') {
    if ($Engine -ne 'gecko') { throw 'Unexpected preparation phase' }
    python -B Kernel/Windows/build.py --work $work --engine gecko --prepare
    if ($LASTEXITCODE) { throw 'Gecko preparation failed' }
    exit 0
}
if ($Phase -eq 'bootstrap') {
    Push-Location "$work\gecko\src"
    try {
        python mach --no-interactive bootstrap --no-system-changes --no-agentic-tools --application-choice browser
        if ($LASTEXITCODE) { throw 'mach bootstrap failed' }
    } finally { Pop-Location }
    exit 0
}
if ($Phase -eq 'build') {
    python -B Kernel/Windows/build.py --work $work --output D:\islet-result --engine $Engine --jobs 4
    if ($LASTEXITCODE) { throw 'Build or launch test failed' }
    python -B Kernel/Windows/verify.py D:\islet-result --engine $Engine --static
    if ($LASTEXITCODE) { throw 'Kernel package verification failed' }
    exit 0
}
if ((Test-Path $work) -or (Test-Path D:\islet-result)) { throw 'Build directory already exists' }
if ($free -lt $(if ($Engine -eq 'gecko') {40} else {100})) { throw 'Insufficient disk space' }
function Get-IsletInstaller([string] $Url, [string] $Name) {
    $file = Join-Path $env:RUNNER_TEMP $Name
    curl.exe --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --retry 2 --max-time 240 $Url -o $file
    if ($LASTEXITCODE) { throw "Download failed: $Name" }
    return $file
}
if ($Engine -eq 'gecko') {
    $setup = Get-IsletInstaller 'https://archive.mozilla.org/pub/mozilla/libraries/win32/MozillaBuildSetup-4.2.1.exe' 'MozillaBuild.exe'
    $signature = Get-AuthenticodeSignature $setup
    Write-Host $signature.Status $signature.SignerCertificate.Subject
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Mozilla Corporation') {
        throw 'Invalid MozillaBuild publisher'
    }
    $proc = Start-Process $setup -ArgumentList '/S' -Wait -PassThru
    if ($proc.ExitCode) { throw "MozillaBuild setup failed: $($proc.ExitCode)" }
    # 分步继承变量，确保工具链初始化不会改变工作站设置或泄漏给另一台主机。
    'MOZILLABUILD=C:\mozilla-build' >> $env:GITHUB_ENV
    'MOZBUILD_STATE_PATH=D:\mozbuild' >> $env:GITHUB_ENV
    'MOZ_DISABLE_TELEMETRY=1' >> $env:GITHUB_ENV
    'MACH_HIDE_DEV_DRIVE_SUGGESTION=1' >> $env:GITHUB_ENV
    'C:\mozilla-build\bin' >> $env:GITHUB_PATH
    Get-Command 7z.exe
} else {
    # 使用微软 winget 清单中 10.0.28000 SDK 的安全修订版，验证完整安装器摘要。
    $setup = Get-IsletInstaller 'https://download.microsoft.com/download/1212c40d-4d67-46b9-a835-3dd8e9bbfcc4/KIT_BUNDLE_WINDOWSSDK_MEDIACREATION/winsdksetup.exe' 'winsdksetup.exe'
    if ((Get-FileHash $setup).Hash -ne '4BA2DC07EFB5E4804B37C3CF115BDEC0D11AA2AFD178004DCF8501CCAF74C6D3') {
        throw 'Invalid Windows SDK digest'
    }
    $proc = Start-Process $setup -ArgumentList '/q','/norestart' -Wait -PassThru
    if ($proc.ExitCode -notin 0,3010) { throw "Windows SDK setup failed: $($proc.ExitCode)" }
    $env:ISLET_DEPOT_TOOLS = 'D:\depot_tools'
    git clone --depth 1 https://chromium.googlesource.com/chromium/tools/depot_tools.git $env:ISLET_DEPOT_TOOLS
    if ($LASTEXITCODE) { throw 'depot_tools download failed' }
    $env:Path = "$env:ISLET_DEPOT_TOOLS;$env:Path"
    $env:DEPOT_TOOLS_WIN_TOOLCHAIN = '0'
    $env:DEPOT_TOOLS_UPDATE = '1'
    $env:GYP_MSVS_VERSION = '2026'
    cmd.exe /d /c 'gclient.bat --version'
    if ($LASTEXITCODE) { throw 'depot_tools initialization failed' }
    "ISLET_DEPOT_TOOLS=$env:ISLET_DEPOT_TOOLS" >> $env:GITHUB_ENV
    'GYP_MSVS_VERSION=2026' >> $env:GITHUB_ENV
    'DEPOT_TOOLS_WIN_TOOLCHAIN=0' >> $env:GITHUB_ENV
}
