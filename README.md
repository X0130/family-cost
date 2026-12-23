# 家账 FamilyCost

面向国内家庭合并管账的 iOS 本地自动记账应用（SwiftUI + GRDB + CloudKit + AppIntents + Vision OCR）。

## 立即体验交互原型

直接用浏览器打开 `preview/index.html`：
- 顶部切换 **我的手机（陈默） / 配偶手机（林夏）**，体验双端实时同步、共享账户派生余额，以及个人卡代付家庭开支时的隐私脱敏。
- 右侧点击预设或输入自定义商户、金额与付款方式，模拟 **双击背面截屏记账**、OCR 坐标识别、防误触过滤、3 分钟指纹去重，以及顶部确认卡片一键切换「家庭/个人」和撤销。

## iOS 工程构建（macOS + Xcode 15.4+）

```bash
cd FamilyCost
brew install xcodegen
xcodegen generate
open FamilyCost.xcodeproj
```

### 方式一：只有 Windows 电脑（GitHub Actions 自动产出 `.ipa` + Sideloadly 安装）
1. 将当前目录推送到你自己的 GitHub 仓库（公开或私有均可）。
2. 打开仓库的 **Actions** -> 选择 `Build iOS IPA (FamilyCostVerify)` -> 点击 **Run workflow**（约 3 分钟完成）。
3. 下载产物 `FamilyCostVerify-IPA`，解压得到 `FamilyCostVerify.ipa`。
4. 在 Windows 安装 [Sideloadly](https://sideloadly.io/)，分别用数据线连接两部 iPhone，拖入 `FamilyCostVerify.ipa` 并用各自免费 Apple ID 签名安装。
5. 安装后在 iPhone 打开 **设置 -> 通用 -> VPN与设备管理** 信任开发者证书。

### 方式二：有 Mac + Xcode
1. 生成并打开 `FamilyCost.xcodeproj`。
2. 免费 Apple ID 验证：选择 `FamilyCostVerify` target，在 Signing & Capabilities 选自己的 Personal Team，分别连接两部 iPhone 点击 Run 即可（内置 `MultipeerConnectivity` 同 Wi-Fi 双机秒级同步，无需付费开发者账号）。
3. 付费开发者账号（688 元/年）启用远程 iCloud 同步：切换至 `FamilyCostCloud` target，确认已勾选 App Groups (`group.com.familycost.shared`) 与 CloudKit (`iCloud.com.familycost.app`)。

## 两部 iPhone 实测步骤
1. **开启 4G/5G 移动网络家庭云同步（两选一）**：
   - **免费零代码方式（Supabase）**：注册免费的 [Supabase](https://supabase.com) 新建项目 -> 在 SQL Editor 执行 `sync-server/supabase.sql` -> 复制 Project URL 和 Anon Key 填入两部手机的「自动记账 -> 家庭云同步」，再填入同一个「家庭同步口令」（如 `FAM-8392-K4P9`）点「保存并立即同步」。
   - **自建/云函数方式**：把 `sync-server/cloudflare-worker.js` 部署到 Cloudflare Workers（或把 `sync-server/node-server.mjs` 跑在任意国内云服务器上），在 App 中选「自定义 HTTPS 接口」填入域名和同一个家庭口令即可。
   - 后续如开通 688 元/年苹果开发者账号，可切到 `FamilyCostCloud` 目标启用原生 iCloud `CKShare` 同步，连口令也无需配置。
2. **配置双击背面截屏快捷指令**：
   - 打开系统「快捷指令」App -> 右上角 `+` 新建。
   - 添加第 1 步操作：**截屏**（搜索“截屏”）。
   - 添加第 2 步操作：**家账 -> 截屏自动记账**，把参数「支付截图」选为上一步的「截屏」。
   - 完成后打开 iPhone **设置 -> 辅助功能 -> 触控 -> 轻点背面 -> 轻点两下**，选择刚才新建的快捷指令。
3. **真机验证三件事**：
   - 打开微信或支付宝任意一笔已付款的账单详情页（或实际付款成功页），双击手机背面，观察顶部是否自动弹出金额、商户、分类确认卡片。
   - 在卡片上点「转入家庭」或匹配到共享账户（如小荷包/亲属卡/6019），看另一部手机的「账单」和「账户」共享余额是否实时更新。
   - 用个人卡（如 8821）记一笔家庭开支，确认自己手机扣减了该卡余额，而另一部手机只显示「XX个人支付」不暴露个人卡信息。
