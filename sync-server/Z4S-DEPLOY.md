# 极空间 Z4S 一键部署指南（0 元免域名方案：Tailscale Funnel）

## 为什么最推荐这套组合
- **0 元、无需买域名**：Tailscale 免费赠送永久固定的 `https://familycost-z4s.你的尾巴.ts.net` 官方 HTTPS 地址，重启 NAS 也不变。
- **两部 iPhone 不用装任何软件**：开启 Funnel 后走公网 HTTPS 入口，手机直接用原生 4G/5G 或公司纯 IPv4 Wi-Fi 静默同步，无需挂 VPN。
- **免公网 IP、免改光猫路由器**：采用 `TS_USERSPACE=true`，在极空间 Z4S 上无需特权模式、不开任何路由端口。
- **双层安全校验**：服务端强制校验 `API_KEY` + 家庭口令，数据 100% 落在自家 Z4S 硬盘上。

## 部署步骤（约 5 分钟）

### 1. 准备免费 Tailscale 账号与授权码（只需做一次）
1. 打开 [Tailscale 控制台](https://login.tailscale.com/)，用 GitHub / Google / Apple 账号免费登录。
2. 进入 **DNS** 页面：
   - 开启 **MagicDNS**；
   - 向下找到 **HTTPS Certificates**，点 **Enable HTTPS**。
3. 进入 **Access Controls**（ACL），确认底部已启用 Funnel（首次使用点页面上的 **Enable Funnel** 引导按钮，或确保 `nodeAttrs` 包含 `funnel` 权限）。
4. 进入 **Settings -> Keys -> Auth keys -> Generate auth key**：
   - 勾选 **Reusable**（可复用），生成并复制 `tskey-auth-...` 密钥。

### 2. 在极空间 Z4S 放好 2 个文件
1. 在极空间硬盘新建目录 `Docker/familycost`，在里面新建两个空子目录：`data` 和 `ts-state`。
2. 把本目录的 `node-server.mjs` 和 `tailscale-serve.json` 上传到 `Docker/familycost/` 下。

### 3. 在极空间 Z4S 启动 Docker Compose
1. 打开极空间 **Docker -> Compose -> 新增项目**，项目路径选 `Docker/familycost`。
2. 粘贴 `docker-compose.z4s-free.yml` 的内容，只改两处：
   - `TS_AUTHKEY`：粘贴第 1 步复制的 `tskey-auth-...`
   - `API_KEY`：改成你自定义的 24 位以上随机密钥（比如 `fc_2026_9k8m2p7q4x1v6n3r`）
3. 点击创建并启动。

### 4. 拿到永久 HTTPS 地址并 1 秒验证
1. 回到 Tailscale 控制台 **Machines** 列表，找到刚上线的 `familycost-z4s`，复制它的完整域名（格式如 `familycost-z4s.tail12345.ts.net`）。
2. 手机关掉 Wi-Fi 切 5G，在浏览器打开 `https://familycost-z4s.tail12345.ts.net/health`，看到 `{"ok":true,"service":"familycost-sync"}` 即全链路打通。
3. 打开网页原型 `preview/index.html` -> 底栏「自动」-> 同步模式选 **「真实自定义 HTTPS 接口」** -> 填入你的 `https://...ts.net` 地址、`API_KEY` 和家庭口令 -> 点 **「保存并立即同步」**，然后去 Z4S 的 `Docker/familycost/data/` 目录里就能看到实时落盘的家庭账本 JSON 文件。

---

## 备选：未来如有自己的域名
可改用同目录下的 `docker-compose.z4s.yml`（Cloudflare Tunnel），无需改动 `node-server.mjs` 和已有的 `data/` 账本数据。
