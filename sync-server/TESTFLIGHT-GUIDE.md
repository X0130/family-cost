# 688 元官方 Apple Developer 账号 · 全自动 TestFlight 发布指南（纯 Windows，无需 Mac）

一个 688 元/年的苹果官方开发者账号可以发布**无限款**你以后开发的软件，且下面生成的 `.p8` 密钥与 `.p12` 发布证书**全部一次配置、所有新软件通用**。

## 1. 开通账号（约 1~2 天审核通过）
1. 在你的 iPhone 上从 App Store 下载官方 **Apple Developer** App。
2. 登录你的 Apple ID，进入「现在注册（Enroll）」，完成人脸实名认证并支付 688 元/年。

## 2. 一次性拿到 2 个通用文件（以后做别的软件直接复用）

### A. 生成 App Store Connect API 密钥（`.p8`）
1. 登录 [App Store Connect](https://appstoreconnect.apple.com) -> **用户和访问 -> 集成 -> App Store Connect API**。
2. 点 `+` 创建团队密钥，名称填 `GitHubCI`，访问权限选 **管理员（Admin）** 或 **App 管理（App Manager）**。
3. 记下页面上的 **Issuer ID** 和 **密钥 ID（Key ID）**，并点击 **下载 API 密钥**（保存 `AuthKey_XXXX.p8`）。

### B. 零 Mac 合成 Apple Distribution 发布证书（`.p12`）
1. 在 Windows 运行脚本生成证书请求文件（约 1 秒）：
   ```powershell
   .\scripts\generate-apple-csr.ps1 -Email "你的AppleID邮箱"
   ```
2. 登录 [Apple Developer 后台](https://developer.apple.com/account) -> **Certificates -> `+`** -> 选 **Apple Distribution** -> 上传桌面 `apple-cert\AppleDistribution.csr` -> 下载 `distribution.cer`（顺手在页面右上角记下你的 10 位 **Team ID**）。
3. 运行脚本合成 `.p12`（把密码换成你自定义的密码）：
   ```powershell
   .\scripts\build-p12.ps1 `
     -CerPath "你的下载路径\distribution.cer" `
     -PrivateKeyPath "$env:USERPROFILE\Desktop\apple-cert\dist_private.key" `
     -Password "你的自定义证书密码"
   ```

## 3. 在 App Store Connect 新建「家账」条目（每款新软件只需建一次）
1. 先在 [Apple Developer -> Identifiers](https://developer.apple.com/account/resources/identifiers/list) 点 `+` 注册唯一 Bundle ID（例如 `com.x0130.familycost`）。
2. 在 [App Store Connect -> App](https://appstoreconnect.apple.com/apps) 点 `+` -> **新建 App**，平台选 iOS，名称填「家账」，套装 ID 选刚才注册的 `com.x0130.familycost`。
3. 进入该 App 的 **TestFlight -> 内部测试** -> 新建内部测试组（如「家庭成员」），把**你自己和配偶的 Apple ID** 加进测试员（配偶邮箱收到苹果邀请后点接受即可）。

## 4. 一键写入 GitHub Secrets 并自动发版
运行一次即可自动打包、签名并直传 TestFlight（也可以直接把参数交给我帮你执行）：
```powershell
.\scripts\setup-testflight-secrets.ps1 `
  -TeamId "你的10位TeamID" `
  -BundleId "com.x0130.familycost" `
  -AscKeyId "你的KeyID" `
  -AscIssuerId "你的IssuerID" `
  -AscP8Path "你的路径\AuthKey_XXXX.p8" `
  -DistP12Path "$env:USERPROFILE\Desktop\apple-cert\distribution.p12" `
  -DistP12Password "你的自定义证书密码"
```

## 5. 以后每次开发新版本或新软件有多省心
- **更新家账**：我改完代码推送 -> 在 GitHub Actions 运行 `Deploy to TestFlight` -> 4~6 分钟后两部 iPhone 的 **TestFlight** 自动弹更新通知，点一下「更新」无损覆盖（免数据线、免开开发者模式、免国内备案、90 天自动续期）。
- **以后开发别的软件**：直接把同一个 `AuthKey.p8`、`distribution.p12`、`Team ID` 写进新仓库的 Secrets，只需改一个新 `APP_BUNDLE_ID`，5 分钟照样实现全自动 TestFlight 发版！
