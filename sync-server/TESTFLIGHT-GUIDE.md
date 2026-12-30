# FamilyCost 小组件版 TestFlight 发布

仅在 `codex/i4-trial-experience` 使用。保留旧版和旧 NAS 数据。不要向 main 合并或从 main 执行同名工作流。

## 首次配置

1. 在 Apple Developer 注册两个显式应用标识 `com.x0130.familycost`、`com.x0130.familycost.widgets`。两者都启用 App Groups，选择同一个新组 `group.com.x0130.familycost.widgets`。若标识已被占用，先同步调整 scripts/testflight.py、相关测试和钥匙串标识。
2. 在 App Store Connect 新建一个 iOS App，使用主应用标识。小组件随主应用分发。用户和访问 → 集成中申请 API 访问，创建仅用于上传的团队密钥，使用满足上传要求的最低权限。仅在本地保管密钥。
3. 创建 Apple Distribution 证书，保管含私钥的加密 p12 文件。为两个应用标识分别生成 App Store Connect 类型的描述文件，选同一证书。不要把签名材料提交到仓库、工件或聊天中。
4. 在 GitHub 的 familycost-testflight 环境中仅允许上述分支部署。用已登录的 GitHub CLI 运行 scripts/setup-testflight-secrets.ps1，传入 AscKeyId、AscIssuerId、AscP8Path、DistP12Path、AppProfile 和 WidgetProfile。脚本交互式读取证书密码，只写入环境密钥。不要在仓库级设置发布密钥。
5. 在 TestFlight 内部测试组中按需启用自动分发并选定测试员。上传后仍须核对 Apple 处理状态及合规提示。外部测试可能需要 Beta 审核。

## 后续更新

- 交付版本的提交信息以 `[testflight]` 开头，推送试用分支后先检查，再签名上传至 TestFlight。不会提交 App Store 正式审核。
- 只验证归档时使用 `[tf-check]` 前缀。普通开发提交保留试用验证流程。发布前确认应用版本号与扩展相同。任务以运行编号加 100 作为构建号，已成功上传的版本不要用重跑复用构建号。
- `[tf-check]` 在一台 Mac 做无签名归档和两种设备的模拟器检查，不绑定发布环境。可追加 `[screens]` 生成虚构账单预览，保留一天。追加 `[macos-26]` 可验证备用机型。两个标记都仅用于检查。
- `[testflight]` 只运行一个发布作业。先运行自测和一次模拟器编译，在 iPhone、iPad 分别验证首次安装与升级。验证通过后才在同机的另一份干净源码中，用同一提交及 SwiftPM 锁定版本完成一次签名归档。证书和描述文件只供签名步骤使用，Apple API 密钥只供上传步骤使用。两个目录共享同一虚拟机，发布前应审查该分支脚本及依赖。
- 首次等待 Mac 超时后，从 Actions 任务页确认没有分配机器或开始步骤。只在原任务已取消、提交未变、备用机型检查通过后，重跑原发布任务。备用机使用 macos-26，脚本会再次核对原任务记录。只要已有步骤启动或记录不明确，脚本就会停止，不能直接重传。
- 上传中断时在 App Store Connect 按应用、版本号和构建号查上传记录。已收到或正在处理就等待，状态不确定时暂停。确认失败且未收到后才用新构建号发布。分别记录排队、自检与模拟器、签名归档、上传及 Apple 处理时间。
- TestFlight 应用拥有独立的本机数据库和钥匙串，首次默认关闭 NAS 和局域网同步。两个账本入口在本机以零预算创建，记账示例不落库。首次为家人开通 NAS 时生成全新的家庭口令，在新版设备间共享。旧口令会重新合并旧记录。
- 保留旧版供查账，注意在快捷指令中重新选择新版的动作。以后覆盖更新使用相同签名团队、标识和应用组，不设置启动清库逻辑。
