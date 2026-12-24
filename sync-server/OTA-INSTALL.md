# 方案二：GitHub 全自动签名 + 极空间 Z4S 一键安装（免电脑免数据线）

配置完成后，以后每次改代码推送 GitHub，约 2.5 分钟自动签好名并推送到你家极空间 Z4S。
两部 iPhone 只需打开 Safari 访问 `https://familycost-z4s.taile3a64a.ts.net/install` 点一下 **「一键安装 / 无损更新」**，直接覆盖升级、保留全部账单，且 1 年不用重签。

## 只需一次性做完以下 3 步

### 第 1 步：更新极空间 Z4S 的 `node-server.mjs`
1. 把本目录最新的 `sync-server/node-server.mjs` 覆盖上传到极空间的 `/我的文件/Docker/familycost/node-server.mjs`。
2. 在极空间 Docker 中**重启 `familycost-sync` 容器**。
3. 浏览器打开 `https://familycost-z4s.taile3a64a.ts.net/install`，能看到「家账 · iPhone 一键安装」页面即升级成功。

### 第 2 步：准备两部手机的 `.p12` 证书 + `.mobileprovision` 描述文件
- 如果你有官方 Apple Developer 账号（688 元/年）：在开发者后台添加两部 iPhone 的 UDID，创建 Ad-Hoc 描述文件（`.mobileprovision`）并导出发布证书（`.p12`）。
- 如果使用个人共享/定制开发者证书（通常几十元/年，按手机 UDID 绑定）：供应商会直接提供 `.p12` 文件、证书密码和 `.mobileprovision` 文件（两部手机可买绑定同一证书的两个设备名额，或在后台同时加入两部手机的 UDID）。

### 第 3 步：一键把证书安全存入 GitHub 加密 Secrets（约 10 秒）
在 Windows PowerShell 运行：

```powershell
cd "C:\Users\xiaozixi\Documents\ChatGPT\ai"
.\scripts\setup-ota-secrets.ps1 `
  -P12Path "你的证书路径\cert.p12" `
  -P12Password "你的证书密码" `
  -ProvisionPath "你的描述文件路径\profile.mobileprovision" `
  -Z4sUrl "https://familycost-z4s.taile3a64a.ts.net" `
  -Z4sApiKey "你部署极空间时的API_KEY"
```

*(证书和密码全部以加密形式保存在 GitHub Secrets 中，绝不会写入公开仓库。)*

脚本会自动触发一次云端签名并把签好名的 `.ipa` 推到你的极空间 Z4S。以后每次更新，两部 iPhone 直接用 Safari 打开 `/install` 点一下按钮即可无损覆盖升级！
