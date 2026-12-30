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
- TestFlight 应用拥有独立的本机数据库和钥匙串，首次默认关闭 NAS 和局域网同步。两个账本入口在本机以零预算创建，记账示例不落库。首次为家人开通 NAS 时生成全新的家庭口令，在新版设备间共享。旧口令会重新合并旧记录。
- 保留旧版供查账，注意在快捷指令中重新选择新版的动作。以后覆盖更新使用相同签名团队、标识和应用组，不设置启动清库逻辑。
