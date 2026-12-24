import {DatabaseSync} from "node:sqlite";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {spawn} from "node:child_process";
import {once} from "node:events";
import {fileURLToPath} from "node:url";
const root=fileURLToPath(new URL("../../",import.meta.url));
const dir=fs.mkdtempSync(path.join(os.tmpdir(),"familycost-check-"));
const swift=fs.readFileSync(path.join(root,"FamilyCost/Sources/Data/DatabaseManager.swift"),"utf8");
const blocks=[...swift.matchAll(/"""([\s\S]*?)"""/g)].map(m=>m[1]);
function sql(part){const query=blocks.find(q=>q.includes(part));assert.ok(query,part);return query}
let count=0;
function check(value,expected,title){assert.deepEqual(value,expected,title);console.log(++count,title)}
const db=new DatabaseSync(path.join(dir,"ledger.sqlite"));
let server;
try {
db.exec(`PRAGMA journal_mode=WAL;
CREATE TABLE transactions(id TEXT PRIMARY KEY, ledger_id TEXT DEFAULT 'F', paid_by_member_id TEXT DEFAULT 'P', account_id TEXT, target_account_id TEXT,type TEXT,amount_cents INTEGER,occurred_at INTEGER,merchant TEXT,fingerprint TEXT,is_deleted INTEGER DEFAULT 0,needs_review INTEGER DEFAULT 0);
INSERT INTO transactions(id,account_id,type,amount_cents) VALUES ('legacy','a','transfer',10000);`);
db.exec(sql("ALTER TABLE transactions"));
check(db.prepare("select needs_review from transactions").get().needs_review,1,"legacy incomplete transfer");
const balances=()=>Object.fromEntries(db.prepare(sql("WITH valid AS")).all().map(r=>[r.account,r.balance]));
check(balances(),{},"pending transfer excluded");
db.exec("UPDATE transactions SET target_account_id='b',fee_cents=50,unresolved_transfer=0,needs_review=0");
check(balances(),{a:-10050,b:10000},"transfer with fee");
db.exec("INSERT INTO transactions(id,account_id,type,amount_cents,occurred_at,merchant,fingerprint) VALUES ('x','a','expense',2000,100,'咖啡','order:A')");
const match=db.prepare(sql("AND NOT (? AND fingerprint"));
const candidate=(merchant="咖啡",kind="expense",id="",member="P",account="a",time=300)=>match.get(2000,kind,time-600,time+600,merchant,member,"F",account,account,Number(!!id),id,time)?.id;
check(candidate(),"x","possible second capture");
check(candidate("超市"),undefined,"other merchant");
check(candidate("咖啡","refund"),undefined,"opposite direction");
check(candidate("咖啡","expense","order:B"),undefined,"two distinct orders");
check(candidate("咖啡","expense","","Q"),undefined,"other payer");
check(candidate("咖啡","expense","","P","b"),undefined,"other account");
check(candidate("咖啡","expense","","P","a",701),undefined,"outside window");
const strong=db.prepare(sql("AND fingerprint=? AND type=?"));
check(strong.get("order:A","expense",2000,100)?.id,"x","repeat import");
db.exec("INSERT INTO transactions(id,type,account_id,amount_cents,duplicate_of) VALUES('pending','expense','a',2000,'x');");
check(balances(),{a:-12050,b:10000},"suspected duplicate excluded");
db.exec("INSERT INTO transactions(id,type,account_id,amount_cents,refund_of) VALUES('refund','refund','a',1500,'x')");
check(balances(),{a:-10550,b:10000},"partial refund");
db.exec("UPDATE transactions SET is_deleted=1 WHERE id='refund'");
check(balances(),{a:-12050,b:10000},"delete refund");
const file=path.join(dir,"snapshot.sqlite");
db.prepare("VACUUM INTO ?").run(file);
const copy=new DatabaseSync(file,{readOnly:true});
check(copy.prepare("PRAGMA integrity_check").get().integrity_check,"ok","snapshot integrity");
check(copy.prepare("select * from transactions").all(),db.prepare("select * from transactions").all(),"WAL snapshot row equality");
copy.close();
db.exec("BEGIN; UPDATE transactions SET amount_cents=1; ROLLBACK;");
check(balances(),{a:-12050,b:10000},"rollback");
const source=fs.readFileSync(path.join(root,"sync-server/node-server.mjs"),"utf8");
const local=path.join(dir,"server.mjs");
fs.writeFileSync(local,source.replace('server.listen(PORT, "0.0.0.0"','server.listen(0, "127.0.0.1"').replace('console.log(`FamilyCost sync','console.log(server.address().port); console.log(`FamilyCost sync'));
server=spawn(process.execPath,[local],{env:{...process.env,DATA_DIR:dir,API_KEY:"testOnly"},stdio:["ignore","pipe","inherit"]});
const [chunk]=await once(server.stdout,"data");
const port=parseInt(chunk.toString());
async function send(txs){
const res=await fetch("http://127.0.0.1:"+port+"/v1/family/mockroom",{method:"POST",headers:{"X-API-Key":"testOnly","Content-Type":"application/json"},body:JSON.stringify({senderName:"模拟",familyTransactions:txs,sharedAccounts:[]})});
assert.equal(res.status,200);return (await res.json()).familyTransactions}
const old={id:"a",updated_at:100,merchant:"咖啡",note:"示例"};
await send([old]);
check((await send([{id:"b",updated_at:101,fee_cents:80}])).length,2,"two phones offline merge");
const tomb={id:"a",updated_at:102,merchant:"",note:"",is_deleted:true};
check((await send([tomb]))[0],tomb,"replace with redacted tombstone");
check((await send([old]))[0],tomb,"stale device cannot resurrect");
check((await send([]))[1].fee_cents,80,"preserve added fields");

const base={id:"edit",updated_at:110,category_id:"food",note:"before",category_revision:0,details_revision:0,ack_revision:0};
await send([{...base,category_id:"dining",category_revision:110}]);
const edit={...base,note:"after",details_revision:110};
const merged=(await send([edit])).find(x=>x.id==="edit");
check([merged.category_id,merged.note,merged.updated_at],["dining","after",111],"offline category plus note");
check((await send([edit])).find(x=>x.id==="edit"),merged,"replay does not advance clock");
check((await send([{id:"edit",is_deleted:true,updated_at:111}])).find(x=>x.id==="edit").note,undefined,"deletion wins tie without fields");
console.log(count,"checks passed");
} finally {
if(server && server.exitCode===null){const done=once(server,"exit");server.kill();await done}
db.close();
fs.rmSync(dir,{recursive:true,force:true});
}
