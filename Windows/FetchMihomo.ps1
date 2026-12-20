param([Parameter(Mandatory = $true)][string]$Destination)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
# 固定官方发布包和预先核对的摘要，避免在构建过程中信任动态返回的版本号或校验值。
$version = 'v1.19.35'
$url = "https://github.com/MetaCubeX/mihomo/releases/download/$version/mihomo-windows-amd64-compatible-$version.zip"
$sha256 = 'ef7dd4dfd66a3c0f89325b6a69a946ca0962f5419c2e35df70d64647cde5dc6a'
$root = [System.IO.Directory]::CreateDirectory($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)).FullName
$archive = [System.IO.Path]::GetTempFileName()
$staged = Join-Path $root ([System.IO.Path]::GetRandomFileName())
try {
    Invoke-WebRequest -Uri $url -OutFile $archive -UseBasicParsing
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $sha256) {
        throw 'Mihomo SHA256 mismatch'
    }
    # 只取预期的根目录条目，不使用压缩包内路径创建文件，也不执行下载的程序。
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $entry = $zip.GetEntry('mihomo-windows-amd64-compatible.exe')
        if ($null -eq $entry -or $entry.Length -eq 0) { throw 'Missing Mihomo executable' }
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $staged)
    } finally {
        $zip.Dispose()
    }
    Move-Item -LiteralPath $staged -Destination (Join-Path $root 'mihomo.exe') -Force
} finally {
    Remove-Item -LiteralPath $archive, $staged -Force -ErrorAction SilentlyContinue
}
