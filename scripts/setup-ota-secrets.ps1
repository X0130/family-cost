param(
    [Parameter(Mandatory = $true)][string]$P12Path,
    [Parameter(Mandatory = $true)][string]$P12Password,
    [Parameter(Mandatory = $true)][string]$ProvisionPath,
    [Parameter(Mandatory = $true)][string]$Z4sUrl,
    [Parameter(Mandatory = $true)][string]$Z4sApiKey,
    [string]$Repo = "X0130/family-cost"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $P12Path)) { throw "找不到 .p12 证书文件: $P12Path" }
if (-not (Test-Path -LiteralPath $ProvisionPath)) { throw "找不到 .mobileprovision 描述文件: $ProvisionPath" }

$p12Base64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $P12Path)))
$provBase64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $ProvisionPath)))

Write-Host "正在加密上传 5 项 Secrets 到 GitHub 仓库 $Repo（绝不提交到代码库）..."
$p12Base64 | gh secret set IOS_P12_BASE64 --repo $Repo
$P12Password | gh secret set IOS_P12_PASSWORD --repo $Repo
$provBase64 | gh secret set IOS_MOBILEPROVISION_BASE64 --repo $Repo
($Z4sUrl.TrimEnd("/")) | gh secret set Z4S_OTA_URL --repo $Repo
$Z4sApiKey | gh secret set Z4S_API_KEY --repo $Repo

Write-Host "配置完成！正在触发一次自动签名并推送到极空间 Z4S OTA..."
gh workflow run build-ios-ipa.yml --repo $Repo --ref main
Write-Host "约 3 分钟后，两部 iPhone 直接用 Safari 打开 $($Z4sUrl.TrimEnd('/'))/install 点一键安装即可！"
