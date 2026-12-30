# Only for the isolated FamilyCost environment. No run is dispatched by this script.
param(
    [Parameter(Mandatory=$true)][string]$AscKeyId,
    [Parameter(Mandatory=$true)][guid]$AscIssuerId,
    [Parameter(Mandatory=$true)][string]$AscP8Path,
    [Parameter(Mandatory=$true)][string]$DistP12Path,
    [Parameter(Mandatory=$true)][string]$AppProfile,
    [Parameter(Mandatory=$true)][string]$WidgetProfile,
    [SecureString]$DistP12Password
)
$ErrorActionPreference = 'Stop'
$repo = 'X0130/family-cost'
$environment = 'familycost-testflight'
if ($AscKeyId -cnotmatch '^[A-Z0-9]{10}$') { throw 'Check the team API Key ID.' }
$null = Get-Command gh -CommandType Application -ErrorAction Stop
$policy = gh api "repos/$repo/environments/$environment/deployment-branch-policies" | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $policy.total_count -ne 1 -or
    $policy.branch_policies[0].name -ne 'codex/i4-trial-experience' -or
    $policy.branch_policies[0].type -ne 'branch') { throw 'Check environment branch restrictions before storing credentials.' }
$files = @{
    ASC_KEY_P8_BASE64 = $AscP8Path
    IOS_DIST_P12_BASE64 = $DistP12Path
    IOS_APP_PROFILE_BASE64 = $AppProfile
    IOS_WIDGET_PROFILE_BASE64 = $WidgetProfile
}
foreach ($path in $files.Values) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'A signing file is missing.' }
}
if (-not $DistP12Password) { $DistP12Password = Read-Host 'Apple Distribution .p12 password' -AsSecureString }
function Set-FamilyCostEnvironmentSecret([string]$Name, [string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { throw "Missing value for $Name" }
    $Value | gh secret set $Name --repo $repo --env $environment
    if ($LASTEXITCODE -ne 0) { throw "Failed to set $Name" }
}
Set-FamilyCostEnvironmentSecret 'ASC_KEY_ID' $AscKeyId
Set-FamilyCostEnvironmentSecret 'ASC_ISSUER_ID' $AscIssuerId.ToString()
foreach ($key in $files.Keys) {
    $path = (Resolve-Path -LiteralPath $files[$key]).Path
    Set-FamilyCostEnvironmentSecret $key ([Convert]::ToBase64String([IO.File]::ReadAllBytes($path)))
}
$address = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($DistP12Password)
try {
    Set-FamilyCostEnvironmentSecret 'IOS_DIST_P12_PASSWORD' ([Runtime.InteropServices.Marshal]::PtrToStringBSTR($address))
} finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($address)
}
Write-Host 'Environment secrets updated. No build or upload was requested.'
