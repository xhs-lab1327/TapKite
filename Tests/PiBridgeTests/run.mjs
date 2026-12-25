#!/usr/bin/env node
// PiBridgeTests — Pi 的 ACP 转换脚本（Resources/pi-acp-bridge.mjs）的自检：用一个假的 pi（fake-pi.mjs）代替真的，不联网、不调模型。
//   node Tests/PiBridgeTests/run.mjs
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import { chmodSync } from "node:fs";

const here = dirname(fileURLToPath(import.meta.url));
const fake = join(here, "fake-pi.mjs");
chmodSync(fake, 0o755);
const bridge = spawn(process.execPath, [join(here, "../../Resources/pi-acp-bridge.mjs")], { env: { ...process.env, PI_BIN: fake }, stdio: ["pipe", "pipe", "inherit"] });

let failed = 0;
const check = (ok, what) => { console.log((ok ? "✓ " : "✗ ") + what); if (!ok) failed++; };

let buf = "", nextId = 1;
const waiters = new Map(), updates = [];
let onClientRequest = null;
bridge.stdout.on("data", (c) => {
  buf += c.toString("utf8");
  let i;
  while ((i = buf.indexOf("\n")) >= 0) {
    const m = JSON.parse(buf.slice(0, i)); buf = buf.slice(i + 1);
    if (m.method === "session/update") updates.push(m.params.update);
    else if (m.method && m.id !== undefined) onClientRequest?.(m);
    else if (waiters.has(m.id)) { waiters.get(m.id)(m); waiters.delete(m.id); }
  }
});
const send = (o) => bridge.stdin.write(JSON.stringify(o) + "\n");
const call = (method, params) => new Promise((res) => { const id = nextId++; waiters.set(id, res); send({ jsonrpc: "2.0", id, method, params }); });
const textOf = (from) => updates.slice(from).filter((u) => u.sessionUpdate === "agent_message_chunk").map((u) => u.content.text).join("");
const prompt = async (sessionId, text) => { const from = updates.length; const r = await call("session/prompt", { sessionId, prompt: [{ type: "text", text }] }); return { r, text: textOf(from), ups: updates.slice(from) }; };

const init = await call("initialize", { protocolVersion: 1 });
check(init.result?.protocolVersion === 1 && init.result.agentCapabilities?._meta?.tapkite?.systemPrompt?.append === true, "initialize：协议版本 1，声明了能追加系统提示");

const s1 = await call("session/new", { cwd: here, mcpServers: [], _meta: { tapkite: { systemPrompt: { append: "说明一二三" } } } });
const sid = s1.result?.sessionId;
const opts = s1.result?.configOptions || [];
check(!!sid && opts.find((o) => o.category === "model")?.currentValue === "fake/small" && opts.find((o) => o.category === "thought_level")?.options.length === 4,
      "session/new：有会话 id，模型和思考档位列出来了");

let a = await prompt(sid, "你好");
check(a.r.result?.stopReason === "end_turn" && a.text.startsWith("收到：你好"), "一问一答：回答是流出来的片段拼的，结束 end_turn");
check(a.text.includes(" "), "回答里的 U+2028 没被当成换行切坏");
check(a.text.includes("[append=5]") && a.text.includes("[lean=false]"), "系统提示追加给了 pi（--append-system-prompt），不是只出文字的会话");
check(a.ups.some((u) => u.sessionUpdate === "agent_thought_chunk"), "思考过程也报了");

a = await prompt(sid, "用工具");
const tc = a.ups.find((u) => u.sessionUpdate === "tool_call"), tu = a.ups.find((u) => u.sessionUpdate === "tool_call_update");
check(tc?.kind === "execute" && tc.title === "echo hi" && tu?.status === "completed" && tu.content?.[0]?.content?.text === "hi\n", "工具调用：开始（命令、类型）和结束（结果）都报了");

const set = await call("session/set_config_option", { sessionId: sid, configId: "model", value: "fake/big" });
check(set.result?.configOptions?.find((o) => o.category === "model")?.currentValue === "fake/big", "换模型：set_model，返回新的配置项");
await call("session/set_config_option", { sessionId: sid, configId: "thinking", value: "low" });
a = await prompt(sid, "再来");
check(a.text.includes("[model=big]") && a.text.includes("[level=low]"), "换的模型和思考档位生效了");

let asked = null;
onClientRequest = (m) => { asked = m; send({ jsonrpc: "2.0", id: m.id, result: { outcome: { outcome: "selected", optionId: m.params.options[0].optionId } } }); };
a = await prompt(sid, "要确认");
check(asked?.method === "session/request_permission" && asked.params.options.map((o) => o.kind).join() === "allow_once,reject_once", "扩展弹的选择框 → 一次权限确认（Allow 允许、Block 拒绝）");
check(a.text === "你选了 Allow", "选的结果交回了 pi");
onClientRequest = (m) => send({ jsonrpc: "2.0", id: m.id, result: { outcome: { outcome: "cancelled" } } });
a = await prompt(sid, "要确认");
check(a.text === "你没选", "不选（取消）→ pi 收到的是取消");

a = await prompt(sid, "出错");
check(a.r.error?.code === -32000 && /API key/.test(a.r.error.message), "模型报错、一个字没回 → 这一轮失败，没配密钥的报成没登录（-32000）");

const from = updates.length;
const slow = call("session/prompt", { sessionId: sid, prompt: [{ type: "text", text: "慢" }] });
await new Promise((r) => setTimeout(r, 200));
send({ jsonrpc: "2.0", method: "session/cancel", params: { sessionId: sid } });
check((await slow).result?.stopReason === "cancelled" && textOf(from) === "开始了", "停止：abort，结束 cancelled");

const s2 = await call("session/new", { cwd: here, mcpServers: [], _meta: { tapkite: { systemPrompt: { append: "规则" }, lean: true } } });
a = await prompt(s2.result.sessionId, "改写");
check(a.text.includes("[lean=true]"), "只出文字的会话（lean）：不给工具");
const normal = await prompt(s2.result.sessionId, "练习参数");
check(!normal.text.includes("--no-extensions"), "普通改写可继续使用提供模型的扩展");
const practice = await call("session/new", { cwd: here, mcpServers: [], _meta: { tapkite: { lean: true, practice: true } } });
const sample = await prompt(practice.result.sessionId, "练习参数");
check(init.result.agentCapabilities._meta.tapkite.practice && ["session","tools","extensions","skills","context-files","prompt-templates","mcp"]
    .every((x) => sample.text.includes("--no-" + x)), "练习禁用扩展、工具、项目上下文、模板、MCP 和持久会话");
const invalid = await call("session/new", { cwd: here, _meta: { tapkite: { practice: true } } });
check(invalid.error?.code === -32602, "拒绝非精简模式的练习会话");
await call("session/close", { sessionId: practice.result.sessionId });

const running = (pid) => {
  try { process.kill(pid, 0); return true; }
  catch (e) { if (e.code === "ESRCH") return false; throw e; }
};
async function practiceChild(mode) {
  const result = await call("session/new", { cwd: here, _meta: { tapkite: { lean: true, practice: true } } });
  const sessionId = result.result.sessionId;
  const pid = Number((await prompt(sessionId, "退出检查/" + mode)).text);
  if (!Number.isSafeInteger(pid) || pid <= 1 || !running(pid)) throw new Error("无法识别本次练习替身");
  return { sessionId, pid };
}
for (const [mode, earliest] of [["slow-eof", 80], ["ignore-eof", 250], ["ignore-term", 650]]) {
  const { sessionId, pid } = await practiceChild(mode);
  const start = performance.now();
  const response = await call("session/close", { sessionId });
  const duration = performance.now() - start;
  check(response.result && !running(pid) && duration >= earliest && duration < 1000,
        `练习 ${mode} 在关闭确认前已退出，耗时 ${Math.round(duration)} ms`);
}
check((await prompt(sid, "暗号")).text === "第一句是：你好", "关闭练习后，普通会话继续可用且保留历史");

const s3 = await call("session/new", { cwd: here, mcpServers: [], _meta: { tapkite: { systemPrompt: { append: "说明一二三" } } } });
check(!!s3.result?.sessionId && s3.result.sessionId !== sid, "条件一样的下一个会话（用的是备好的那个进程）是另一个会话");
a = await prompt(s3.result.sessionId, "你好");
check(a.text.includes("[model=small]"), "备好的进程是全新的（没带上前一个会话换的模型）");

// 接回以前的会话：关掉再用同一个 id 接回来，之前说过的还在；不存在的 id 接不回来
await call("session/close", { sessionId: s3.result.sessionId });
await new Promise((r) => setTimeout(r, 300));
const back = await call("session/resume", { sessionId: s3.result.sessionId, cwd: here, mcpServers: [], _meta: { tapkite: { systemPrompt: { append: "说明一二三" } } } });
check(!!back.result && init.result.agentCapabilities.sessionCapabilities.resume !== undefined, "session/resume：关掉的会话接回来了");
a = await prompt(s3.result.sessionId, "暗号");
check(a.text === "第一句是：你好", "接回来的会话记得之前说过的话");
const missing = await call("session/resume", { sessionId: "00000000-0000-4000-8000-000000000000", cwd: here, mcpServers: [] });
check(!!missing.error, "已经不在了的会话：接不回来，报错（客户端另开新的）");

const closed = await call("session/close", { sessionId: sid });
const gone = await call("session/prompt", { sessionId: sid, prompt: [{ type: "text", text: "还在吗" }] });
check(closed.result && gone.error, "关掉的会话不能再用");

// 同时覆盖未显式 close、已经从 sessions 删除但还在等进程退出的两个练习。
const openPractice = await practiceChild("ignore-term");
const closingPractice = await practiceChild("ignore-term");
send({ jsonrpc: "2.0", id: nextId++, method: "session/close", params: { sessionId: closingPractice.sessionId } });
const stillOpen = await prompt(closingPractice.sessionId, "还在吗");
check(!!stillOpen.r.error, "等待子进程退出期间已拒绝新请求");
const exited = new Promise((resolve) => bridge.once("exit", resolve));
bridge.stdin.end();
bridge.kill("SIGTERM");
const code = await exited;
check(code === 0 && !running(openPractice.pid) && !running(closingPractice.pid), "桥收到 EOF 和 SIGTERM 后回收两个不配合退出的练习子进程");
console.log(failed ? `${failed} 项没通过` : "全部通过");
process.exit(failed ? 1 : 0);
