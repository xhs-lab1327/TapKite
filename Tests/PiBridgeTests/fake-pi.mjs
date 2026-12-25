#!/usr/bin/env node
// 假的 pi：照 Pi 的 RPC 协议（--mode rpc）回话，给 PiBridgeTests 用。不联网、不调模型。
// 说什么由 prompt 里的关键词决定：
//   「工具」   → 跑一次 bash 工具再回答
//   「确认」   → 先弹一个扩展的选择框（Allow / Block），按选的结果回答
//   「出错」   → 模型报错（没配密钥），一个字不回
//   「慢」     → 一直不结束，等 abort
//   其它       → 直接回答（先一段思考）
//   「暗号」   → 回这个会话里第一句话是什么（--session-id 的会话存在临时文件里，再起一个同 id 的能读回来）
import { StringDecoder } from "node:string_decoder";
import { readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
const args = process.argv.slice(2);
const sessionId = args.includes("--session-id") ? args[args.indexOf("--session-id") + 1] : null;
const store = sessionId ? join(tmpdir(), "fake-pi-" + sessionId + ".json") : null;
let history = [];
try { if (store) history = JSON.parse(readFileSync(store, "utf8")); } catch {}
const remember = (m) => { history.push(m); if (store) writeFileSync(store, JSON.stringify(history)); };
const out = (o) => process.stdout.write(JSON.stringify(o) + "\n");
const append = args.includes("--append-system-prompt") ? args[args.indexOf("--append-system-prompt") + 1] : "";
let model = { provider: "fake", id: "small", name: "Fake Small", input: ["text", "image"] };
let level = "medium";
let slow = false;
let exitMode = "";
const uiWaiters = new Map();
const text = (s) => out({ type: "message_update", usage: {}, assistantMessageEvent: { type: "text_delta", contentIndex: 0, delta: s } });
const settle = (aborted = false) => { out({ type: "agent_end", messages: [], willRetry: false }); out({ type: "agent_settled", aborted }); };

async function run(message) {
  remember(message);
  out({ type: "agent_start" });
  out({ type: "turn_start" });
  if (message.startsWith("退出检查/")) {
    exitMode = message.slice("退出检查/".length);
    if (exitMode === "ignore-term") process.on("SIGTERM", () => {});
    text(String(process.pid));
    return settle();
  }
  if (message.includes("出错")) {
    out({ type: "message_end", message: { role: "assistant", content: [], stopReason: "error", errorMessage: "No API key found for provider fake" } });
    return settle();
  }
  if (message.includes("慢")) { slow = true; text("开始了"); return; }
  if (message.includes("确认")) {
    const answer = await new Promise((res) => { uiWaiters.set("ui-1", res); out({ type: "extension_ui_request", id: "ui-1", method: "select", title: "Allow dangerous command?", options: ["Allow", "Block"] }); });
    text(answer.cancelled ? "你没选" : "你选了 " + answer.value);
    return settle();
  }
  if (message.includes("暗号")) { text("第一句是：" + history[0]); return settle(); }
  if (message.includes("工具")) {
    out({ type: "tool_execution_start", toolCallId: "t1", toolName: "bash", args: { command: "echo hi" } });
    out({ type: "tool_execution_end", toolCallId: "t1", toolName: "bash", result: { content: [{ type: "text", text: "hi\n" }], details: {} }, isError: false });
  }
  out({ type: "message_update", usage: {}, assistantMessageEvent: { type: "thinking_delta", contentIndex: 0, delta: "想一下" } });
  text("收到：");
  text(message.slice(0, 20) + "   ");     // U+2028：JSON 字符串里合法，不能被当成换行切开
  text(`[lean=${args.includes("--no-tools")}][append=${append.length}][model=${model.id}][level=${level}]`);
  if (message === "练习参数") text(args.filter((x) => x.startsWith("--no-")).join(","));
  out({ type: "message_end", message: { role: "assistant", content: [], stopReason: "stop" } });
  settle();
}

const dec = new StringDecoder("utf8");
let buf = "";
process.stdin.on("data", (c) => {
  buf += dec.write(c);
  let i;
  while ((i = buf.indexOf("\n")) >= 0) {
    const line = buf.slice(0, i); buf = buf.slice(i + 1);
    if (!line.trim()) continue;
    const m = JSON.parse(line);
    const ok = (data) => out({ id: m.id, type: "response", command: m.type, success: true, ...(data !== undefined ? { data } : {}) });
    switch (m.type) {
      case "get_state": ok({ model, thinkingLevel: level, isStreaming: false, messageCount: history.length }); break;
      case "get_available_models": ok({ models: [model, { provider: "fake", id: "big", name: "Fake Big", input: ["text"] }] }); break;
      case "get_available_thinking_levels": ok({ levels: ["off", "low", "medium", "high"] }); break;
      case "set_model": model = { provider: m.provider, id: m.modelId, name: m.modelId, input: ["text"] }; ok(model); break;
      case "set_thinking_level": level = m.level; ok(); break;
      case "prompt": ok({ disposition: "started" }); run(m.message); break;
      case "abort": if (slow) { slow = false; settle(true); } ok(); break;
      case "extension_ui_response": uiWaiters.get(m.id)?.(m); uiWaiters.delete(m.id); break;
      default: out({ id: m.id, type: "response", command: m.type, success: false, error: "unknown command" });
    }
  }
});
process.stdin.on("end", () => {
  if (!exitMode) return process.exit(0);
  // 兜底自退，防止回归失败时测试替身常驻。
  setTimeout(() => process.exit(0), exitMode === "slow-eof" ? 100 : 3000);
});
