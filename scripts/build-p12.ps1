param(
    [Parameter(Mandatory = $true)][string]$CerPath,
    [Parameter(Mandatory = $true)][string]$PrivateKeyPath,
    [Parameter(Mandatory = $true)][string]$Password,
    [string]$OutP12Path = "$env:USERPROFILE\Desktop\apple-cert\distribution.p12"
)

$ErrorActionPreference = "Stop"
$openssl = "C:\Program Files\Git\usr\bin\openssl.exe"
if (-not (Test-Path -LiteralPath $openssl)) {
    $cmd = Get-Command openssl -ErrorAction SilentlyContinue
    if ($cmd) { $openssl = $cmd.Source } else { throw "未找到 openssl。" }
}

$pemPath = [IO.Path]::ChangeExtension($CerPath, ".pem")
& $openssl x509 -in $CerPath -inform DER -out $pemPath -outform PEM
& $openssl pkcs12 -export -legacy -inkey $PrivateKeyPath -in $pemPath -out $OutP12Path -passout "pass:$Password"
Remove-Item -LiteralPath $pemPath -ErrorAction SilentlyContinue

Write-Host "成功合成可复用的 Apple Distribution 证书: $OutP12Path"
