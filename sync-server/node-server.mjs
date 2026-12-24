// 零依赖 Node.js 家庭云同步 + iOS OTA 一键安装服务端（适配极空间 Z4S Docker）
// 运行：PORT=8787 DATA_DIR=/data API_KEY=你的密钥 node node-server.mjs
import http from "node:http";
import fs from "node:fs";
import path from "node:path";

const PORT = Number(process.env.PORT || 8787);
const API_KEY = process.env.API_KEY || "";
const DATA_DIR = path.resolve(process.env.DATA_DIR || "./sync-data");
const OTA_DIR = path.join(DATA_DIR, "ota");
const MAX_JSON_BYTES = 5 * 1024 * 1024;
const MAX_IPA_BYTES = 80 * 1024 * 1024;

fs.mkdirSync(DATA_DIR, { recursive: true });
fs.mkdirSync(OTA_DIR, { recursive: true });

function mergeByIdLWW(a = [], b = []) {
  const map = new Map();
  for (const item of [...a, ...b]) {
    const prev = map.get(item.id);
    const nextTs = item.updated_at ?? item.updatedAt ?? 0;
    const prevTs = prev ? (prev.updated_at ?? prev.updatedAt ?? 0) : -1;
    if (!prev || nextTs >= prevTs) {
      map.set(item.id, item);
    }
  }
  return [...map.values()];
}

function sendJSON(res, status, obj) {
  res.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers": "Content-Type, X-API-Key, X-App-Version, X-Build-Number, X-Bundle-Id, X-Release-Notes",
    "Access-Control-Allow-Methods": "GET, POST, OPTIONS"
  });
  res.end(JSON.stringify(obj));
}

function escapeXml(str = "") {
  return String(str)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

function getPublicBaseUrl(req) {
  const host = req.headers["x-forwarded-host"] || req.headers.host || `127.0.0.1:${PORT}`;
  const proto = req.headers["x-forwarded-proto"] || (String(host).includes("127.0.0.1") || String(host).includes("localhost") ? "http" : "https");
  return `${proto}://${host}`;
}

function readOtaMeta() {
  const metaPath = path.join(OTA_DIR, "meta.json");
  if (!fs.existsSync(metaPath)) return null;
  try {
    return JSON.parse(fs.readFileSync(metaPath, "utf8"));
  } catch {
    return null;
  }
}

function renderInstallPage(baseUrl, meta, hasIpa) {
  const manifestUrl = `${baseUrl}/ota/manifest.plist`;
  const itmsUrl = `itms-services://?action=download-manifest&url=${encodeURIComponent(manifestUrl)}`;
  const versionText = meta ? `v${meta.version} (Build ${meta.build})` : "暂未上传签名包";
  const updatedText = meta?.uploadedAt ? new Date(meta.uploadedAt).toLocaleString("zh-CN", { hour12: false }) : "—";
  const sizeText = meta?.sizeBytes ? `${(meta.sizeBytes / 1024 / 1024).toFixed(2)} MB` : "—";
  const notesText = meta?.notes || "日常覆盖安装自动保留全部本地与家庭账本数据";

  return `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover" />
<title>家账 · iPhone 一键安装</title>
<style>
  * { box-sizing: border-box; }
  body {
    margin: 0;
    min-height: 100vh;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
    background: #eef2f5;
    color: #14171f;
    display: flex;
    align-items: center;
    justify-content: center;
    padding: 20px;
  }
  .card {
    width: 100%;
    max-width: 400px;
    background: #fff;
    border: 1px solid #e2e8f0;
    border-radius: 20px;
    padding: 26px 22px;
    box-shadow: 0 12px 32px rgba(20, 23, 31, 0.08);
    text-align: center;
  }
  .logo {
    width: 68px;
    height: 68px;
    margin: 0 auto 14px;
    border-radius: 16px;
    background: #0d736d;
    color: #fff;
    font-size: 30px;
    font-weight: 700;
    display: grid;
    place-items: center;
    box-shadow: 0 8px 20px rgba(13, 115, 109, 0.28);
  }
  h1 { margin: 0 0 6px; font-size: 21px; }
  .sub { margin: 0 0 18px; font-size: 13px; color: #64748b; }
  .meta {
    background: #f8fafc;
    border: 1px solid #e2e8f0;
    border-radius: 12px;
    padding: 12px 14px;
    text-align: left;
    font-size: 13px;
    line-height: 1.75;
    margin-bottom: 18px;
  }
  .meta strong { color: #14171f; }
  .meta span { color: #64748b; }
  .install-btn {
    display: block;
    width: 100%;
    padding: 14px 16px;
    border-radius: 12px;
    background: #0d736d;
    color: #fff;
    text-decoration: none;
    font-size: 16px;
    font-weight: 700;
    box-shadow: 0 6px 16px rgba(13, 115, 109, 0.3);
  }
  .install-btn.disabled {
    background: #94a3b8;
    box-shadow: none;
    pointer-events: none;
  }
  .tip {
    margin-top: 14px;
    font-size: 12px;
    color: #64748b;
    line-height: 1.6;
    text-align: left;
  }
</style>
</head>
<body>
  <div class="card">
    <div class="logo">家</div>
    <h1>家账 FamilyCost</h1>
    <p class="sub">极空间私有云 · iPhone 在线一键安装与无损更新</p>
    <div class="meta">
      <div><span>当前版本：</span><strong>${escapeXml(versionText)}</strong></div>
      <div><span>包体大小：</span><strong>${escapeXml(sizeText)}</strong></div>
      <div><span>发布时间：</span><strong>${escapeXml(updatedText)}</strong></div>
      <div><span>更新说明：</span><strong>${escapeXml(notesText)}</strong></div>
    </div>
    ${hasIpa
      ? `<a class="install-btn" href="${itmsUrl}">一键安装 / 无损更新</a>`
      : `<a class="install-btn disabled" href="#">等待首次自动签名包上传</a>`}
    <div class="tip">
      1. 请使用 iPhone 自带 <strong>Safari 浏览器</strong>打开此页面。<br/>
      2. 点击按钮后在弹窗点「安装」，回到手机主屏幕即可看到自动覆盖更新。<br/>
      3. <strong>请勿先卸载旧版</strong>，直接覆盖安装会自动保留所有历史账单与 NAS 配置。
    </div>
  </div>
</body>
</html>`;
}

const server = http.createServer((req, res) => {
  if (req.method === "OPTIONS") {
    return sendJSON(res, 204, {});
  }

  const reqUrl = (req.url || "").split("?")[0];

  // Health check
  if (req.method === "GET" && reqUrl === "/health") {
    const meta = readOtaMeta();
    return sendJSON(res, 200, {
      ok: true,
      service: "familycost-sync",
      otaReady: fs.existsSync(path.join(OTA_DIR, "FamilyCost.ipa")),
      otaBuild: meta?.build || null
    });
  }

  // OTA Install Landing Page (Open in iPhone Safari)
  if (req.method === "GET" && (reqUrl === "/install" || reqUrl === "/install/")) {
    const ipaPath = path.join(OTA_DIR, "FamilyCost.ipa");
    const html = renderInstallPage(getPublicBaseUrl(req), readOtaMeta(), fs.existsSync(ipaPath));
    res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
    return res.end(html);
  }

  // Apple OTA Manifest Plist
  if (req.method === "GET" && reqUrl === "/ota/manifest.plist") {
    const ipaPath = path.join(OTA_DIR, "FamilyCost.ipa");
    if (!fs.existsSync(ipaPath)) {
      return sendJSON(res, 404, { error: "No signed IPA uploaded yet" });
    }
    const meta = readOtaMeta() || {};
    const baseUrl = getPublicBaseUrl(req);
    const ipaUrl = `${baseUrl}/ota/FamilyCost.ipa?b=${encodeURIComponent(meta.build || "1")}`;
    const bundleId = meta.bundleId || "com.familycost.verify";
    const version = meta.version || "1.0.0";
    const plist = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>items</key>
  <array>
    <dict>
      <key>assets</key>
      <array>
        <dict>
          <key>kind</key>
          <string>software-package</string>
          <key>url</key>
          <string>${escapeXml(ipaUrl)}</string>
        </dict>
      </array>
      <key>metadata</key>
      <dict>
        <key>bundle-identifier</key>
        <string>${escapeXml(bundleId)}</string>
        <key>bundle-version</key>
        <string>${escapeXml(version)}</string>
        <key>kind</key>
        <string>software</string>
        <key>title</key>
        <string>家账</string>
      </dict>
    </dict>
  </array>
</dict>
</plist>`;
    res.writeHead(200, { "Content-Type": "application/xml; charset=utf-8", "Cache-Control": "no-store" });
    return res.end(plist);
  }

  // Signed IPA Download for iOS itms-services
  if (req.method === "GET" && reqUrl === "/ota/FamilyCost.ipa") {
    const ipaPath = path.join(OTA_DIR, "FamilyCost.ipa");
    if (!fs.existsSync(ipaPath)) {
      return sendJSON(res, 404, { error: "IPA not found" });
    }
    const stat = fs.statSync(ipaPath);
    res.writeHead(200, {
      "Content-Type": "application/octet-stream",
      "Content-Length": stat.size,
      "Content-Disposition": 'attachment; filename="FamilyCost.ipa"',
      "Cache-Control": "no-store"
    });
    return fs.createReadStream(ipaPath).pipe(res);
  }

  // Authenticated OTA Upload (called automatically by GitHub Actions after signing)
  if (req.method === "POST" && reqUrl === "/v1/ota/upload") {
    if (API_KEY && req.headers["x-api-key"] !== API_KEY) {
      return sendJSON(res, 401, { error: "Unauthorized" });
    }
    const chunks = [];
    let total = 0;
    let aborted = false;
    req.on("data", chunk => {
      total += chunk.length;
      if (total > MAX_IPA_BYTES) {
        aborted = true;
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      if (aborted || total === 0) {
        return sendJSON(res, 400, { error: "Invalid or empty IPA payload" });
      }
      try {
        const ipaBuf = Buffer.concat(chunks);
        const ipaPath = path.join(OTA_DIR, "FamilyCost.ipa");
        const tmpIpa = `${ipaPath}.tmp`;
        fs.writeFileSync(tmpIpa, ipaBuf);
        fs.renameSync(tmpIpa, ipaPath);

        const rawNotes = req.headers["x-release-notes"] ? decodeURIComponent(String(req.headers["x-release-notes"])) : "自动签名发布";
        const meta = {
          version: String(req.headers["x-app-version"] || "1.0.0"),
          build: String(req.headers["x-build-number"] || Date.now()),
          bundleId: String(req.headers["x-bundle-id"] || "com.familycost.verify"),
          notes: rawNotes,
          sizeBytes: ipaBuf.length,
          uploadedAt: new Date().toISOString()
        };
        const metaPath = path.join(OTA_DIR, "meta.json");
        fs.writeFileSync(`${metaPath}.tmp`, JSON.stringify(meta, null, 2));
        fs.renameSync(`${metaPath}.tmp`, metaPath);

        sendJSON(res, 200, { ok: true, installUrl: `${getPublicBaseUrl(req)}/install`, meta });
      } catch (e) {
        sendJSON(res, 500, { error: String(e) });
      }
    });
    return;
  }

  // Family Ledger Cloud Sync Endpoint
  const match = reqUrl.match(/^\/v1\/family\/([A-Za-z0-9_-]{6,64})$/);
  if (!match || req.method !== "POST") {
    return sendJSON(res, 404, { error: "Not Found" });
  }
  if (API_KEY && req.headers["x-api-key"] !== API_KEY) {
    return sendJSON(res, 401, { error: "Unauthorized" });
  }

  const roomHash = match[1].toLowerCase();
  let body = "";
  let bytes = 0;
  req.on("data", chunk => {
    bytes += chunk.length;
    if (bytes > MAX_JSON_BYTES) {
      req.destroy();
      return;
    }
    body += chunk;
  });
  req.on("end", () => {
    try {
      const incoming = JSON.parse(body);
      const filePath = path.join(DATA_DIR, `${roomHash}.json`);
      const tmpPath = `${filePath}.tmp`;
      const existing = fs.existsSync(filePath) ? JSON.parse(fs.readFileSync(filePath, "utf8")) : null;
      const merged = existing
        ? {
            senderMemberId: incoming.senderMemberId,
            senderName: incoming.senderName,
            sharedAccounts: mergeByIdLWW(existing.sharedAccounts, incoming.sharedAccounts),
            familyTransactions: mergeByIdLWW(existing.familyTransactions, incoming.familyTransactions),
            familyBudgetCents:
              (incoming.familyBudgetUpdatedAt ?? 0) >= (existing.familyBudgetUpdatedAt ?? 0)
                ? (incoming.familyBudgetCents ?? existing.familyBudgetCents)
                : existing.familyBudgetCents,
            familyBudgetUpdatedAt: Math.max(
              incoming.familyBudgetUpdatedAt ?? 0,
              existing.familyBudgetUpdatedAt ?? 0
            ),
            recurringItems: mergeByIdLWW(existing.recurringItems || [], incoming.recurringItems || []),
            savingsGoals: mergeByIdLWW(existing.savingsGoals || [], incoming.savingsGoals || []),
            sharedShortcutURL: incoming.sharedShortcutURL || existing.sharedShortcutURL || null
          }
        : incoming;
      fs.writeFileSync(tmpPath, JSON.stringify(merged));
      fs.renameSync(tmpPath, filePath);
      sendJSON(res, 200, merged);
    } catch (e) {
      sendJSON(res, 400, { error: String(e) });
    }
  });
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`FamilyCost sync + OTA server listening on 0.0.0.0:${PORT}, data=${DATA_DIR}`);
});
