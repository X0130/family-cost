param(
    [string]$OutDir = "$env:USERPROFILE\Desktop\apple-cert",
    [string]$Email = "developer@example.com",
    [string]$CommonName = "Apple Distribution"
)

$ErrorActionPreference = "Stop"
$openssl = "C:\Program Files\Git\usr\bin\openssl.exe"
if (-not (Test-Path -LiteralPath $openssl)) {
    $cmd = Get-Command openssl -ErrorAction SilentlyContinue
    if ($cmd) { $openssl = $cmd.Source } else { throw "未找到 openssl，请确认已安装 Git for Windows。" }
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$keyPath = Join-Path $OutDir "dist_private.key"
$csrPath = Join-Path $OutDir "AppleDistribution.csr"

& $openssl genrsa -out $keyPath 2048
& $openssl req -new -key $keyPath -out $csrPath -subj "/emailAddress=$Email/CN=$CommonName/C=CN"

Write-Host "已生成："
Write-Host "  私钥（请妥善保管，切勿上传仓库）: $keyPath"
Write-Host "  请求文件（上传到苹果后台）: $csrPath"
