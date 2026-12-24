param(
    [Parameter(Mandatory = $true)][string]$TeamId,
    [Parameter(Mandatory = $true)][string]$BundleId,
    [Parameter(Mandatory = $true)][string]$AscKeyId,
    [Parameter(Mandatory = $true)][string]$AscIssuerId,
    [Parameter(Mandatory = $true)][string]$AscP8Path,
    [Parameter(Mandatory = $true)][string]$DistP12Path,
    [Parameter(Mandatory = $true)][string]$DistP12Password,
    [string]$Repo = "X0130/family-cost"
)

$ErrorActionPreference = "Stop"
if (-not (Test-Path -LiteralPath $AscP8Path)) { throw "找不到 .p8 密钥文件: $AscP8Path" }
if (-not (Test-Path -LiteralPath $DistP12Path)) { throw "找不到 .p12 证书文件: $DistP12Path" }

$p8B64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $AscP8Path)))
$p12B64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $DistP12Path)))

Write-Host "正在加密写入 TestFlight Secrets 到 $Repo（证书与密钥绝不进入代码库）..."
$TeamId.Trim() | gh secret set APPLE_TEAM_ID --repo $Repo
$BundleId.Trim() | gh secret set APP_BUNDLE_ID --repo $Repo
$AscKeyId.Trim() | gh secret set ASC_KEY_ID --repo $Repo
$AscIssuerId.Trim() | gh secret set ASC_ISSUER_ID --repo $Repo
$p8B64 | gh secret set ASC_KEY_P8_BASE64 --repo $Repo
$p12B64 | gh secret set IOS_DIST_P12_BASE64 --repo $Repo
$DistP12Password | gh secret set IOS_DIST_P12_PASSWORD --repo $Repo

Write-Host "配置完成！正在触发首次全自动 TestFlight 发布..."
gh workflow run deploy-testflight.yml --repo $Repo --ref main
Write-Host "约 4~6 分钟后，两部 iPhone 打开官方 TestFlight App 即可直接安装和自动更新！"
