// 零依赖 Node.js 家庭云同步服务端（适配极空间 Z4S Docker 直接挂载运行）
// 运行：PORT=8787 DATA_DIR=/data API_KEY=你的密钥 node node-server.mjs
import http from "node:http";
import fs from "node:fs";
import path from "node:path";

const PORT = Number(process.env.PORT || 8787);
const API_KEY = process.env.API_KEY || "";
const DATA_DIR = path.resolve(process.env.DATA_DIR || "./sync-data");
const MAX_BODY_BYTES = 5 * 1024 * 1024;
fs.mkdirSync(DATA_DIR, { recursive: true });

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
    "Access-Control-Allow-Headers": "Content-Type, X-API-Key",
    "Access-Control-Allow-Methods": "GET, POST, OPTIONS"
  });
  res.end(JSON.stringify(obj));
}

const server = http.createServer((req, res) => {
  if (req.method === "OPTIONS") {
    return sendJSON(res, 204, {});
  }

  const reqUrl = (req.url || "").split("?")[0];
  if (req.method === "GET" && reqUrl === "/health") {
    return sendJSON(res, 200, { ok: true, service: "familycost-sync" });
  }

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
    if (bytes > MAX_BODY_BYTES) {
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
            )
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
  console.log(`FamilyCost sync server listening on 0.0.0.0:${PORT}, data=${DATA_DIR}`);
});
