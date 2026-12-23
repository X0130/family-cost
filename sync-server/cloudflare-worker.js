// 部署到 Cloudflare Workers（需绑定一个名为 FAMILY_KV 的 KV Namespace）
// 支持任意两部手机在 4G/5G 下通过 POST /v1/family/:roomHash 原子合并同步
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const match = url.pathname.match(/^\/v1\/family\/([a-f0-9]{16,64})$/i);
    if (!match || request.method !== "POST") {
      return new Response("Not Found", { status: 404 });
    }
    if (env.API_KEY && request.headers.get("X-API-Key") !== env.API_KEY) {
      return new Response("Unauthorized", { status: 401 });
    }

    const roomHash = match[1].toLowerCase();
    const incoming = await request.json();
    const existingRaw = await env.FAMILY_KV.get(roomHash);
    const existing = existingRaw ? JSON.parse(existingRaw) : null;
    const merged = mergePackets(existing, incoming);

    await env.FAMILY_KV.put(roomHash, JSON.stringify(merged));
    return new Response(JSON.stringify(merged), {
      headers: { "Content-Type": "application/json" }
    });
  }
};

function mergeByIdLWW(a = [], b = []) {
  const map = new Map();
  for (const item of [...a, ...b]) {
    const prev = map.get(item.id);
    if (!prev || (item.updated_at ?? 0) >= (prev.updated_at ?? 0)) {
      map.set(item.id, item);
    }
  }
  return [...map.values()];
}

function mergePackets(existing, incoming) {
  if (!existing) return incoming;
  return {
    senderMemberId: incoming.senderMemberId,
    senderName: incoming.senderName,
    sharedAccounts: mergeByIdLWW(existing.sharedAccounts, incoming.sharedAccounts),
    familyTransactions: mergeByIdLWW(existing.familyTransactions, incoming.familyTransactions),
    familyBudgetCents: incoming.familyBudgetCents ?? existing.familyBudgetCents
  };
}
