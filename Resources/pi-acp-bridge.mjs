#!/usr/bin/env node
// pi-acp-bridge — 把 Pi（pi --mode rpc）接成一个 ACP（Agent Client Protocol）服务，给 TapKite 用。
//
// Pi 没有 ACP，只有自己的 RPC：一个进程 = 一个会话，stdin 收命令、stdout 出响应和事件（JSONL）。
// 这个脚本在 stdio 上说 ACP：每个 ACP 会话起一个 pi 进程，把两边的消息翻译一下。
//
//   ACP                         Pi RPC
//   session/new            →    起 pi --mode rpc --no-session [--append-system-prompt …]，问一遍模型 / 思考档位
//   session/prompt         →    prompt；message_update / tool_execution_* 变成 session/update；agent_settled 时回 stopReason
//   session/cancel         →    abort
//   session/set_config_option → set_model / set_thinking_level
//   session/close          →    关掉那个 pi 进程
//   extension_ui_request（select / confirm）→ session/request_permission
//
// 环境变量：PI_BIN = pi 命令的路径（默认从 PATH 找 pi）。
// 只用 Node 自带的模块；诊断信息写 stderr，stdout 只出协议。
import { spawn } from "node:child_process";
import { StringDecoder } from "node:string_decoder";
import { randomUUID } from "node:crypto";

const PI_BIN = process.env.PI_BIN || "pi";
const log = (...a) => process.stderr.write("[pi-acp-bridge] " + a.join(" ") + "\n");

// ---------- JSONL：只按 LF 切（不用 readline：它会把 U+2028 / U+2029 也当成换行，而这两个字符在 JSON 字符串里是合法的）----------
function lineReader(stream, onLine) {
  const dec = new StringDecoder("utf8");
  let buf = "";
  stream.on("data", (chunk) => {
    buf += dec.write(chunk);
    let i;
    while ((i = buf.indexOf("\n")) >= 0) {
      let line = buf.slice(0, i);
      buf = buf.slice(i + 1);
      if (line.endsWith("\r")) line = line.slice(0, -1);
      if (line.length) onLine(line);
    }
  });
}

// ---------- ACP 这一侧 ----------
let shuttingDown = false;
const out = (obj) => { if (!shuttingDown) process.stdout.write(JSON.stringify(obj) + "\n"); };
const reply = (id, result) => out({ jsonrpc: "2.0", id, result });
const fail = (id, code, message) => out({ jsonrpc: "2.0", id, error: { code, message } });
const update = (sessionId, u) => out({ jsonrpc: "2.0", method: "session/update", params: { sessionId, update: u } });

let nextClientRequest = 1;
const clientWaiters = new Map();
function askClient(method, params) {
  const id = "b" + nextClientRequest++;
  return new Promise((resolve) => {
    clientWaiters.set(id, resolve);
    out({ jsonrpc: "2.0", id, method, params });
  });
}

/** 看起来是没登录 / 没配密钥：ACP 里用 -32000，TapKite 会提示去登录 */
const looksLikeAuth = (s) => /api key|apikey|unauthori[sz]ed|\b401\b|not logged in|no credentials|authentication|login required|oauth/i.test(String(s || ""));

const sessions = new Map();

// 练习用的是独立、无记录的子进程。session/close 会先从 sessions 移除会话，
// 因此另记正在结束的进程，避免客户端随即关闭管道时，桥先于清理定时器退出。
const closingPractice = new Set();
function waitForPracticeExit(child) {
  const running = () => child.pid && child.exitCode === null && child.signalCode === null;
  if (!running()) return;
  const wait = new Promise((resolve) => {
    // 只向本次 spawn 返回的 ChildProcess 发信号，保留正常 EOF 退出机会。
    const signal = (name) => { if (running()) child.kill(name); };
    const term = setTimeout(() => signal("SIGTERM"), 300);
    const kill = setTimeout(() => signal("SIGKILL"), 700);
    child.once("exit", () => {
      clearTimeout(term);
      clearTimeout(kill);
      resolve();
    });
  });
  closingPractice.add(wait);
  wait.then(() => closingPractice.delete(wait));
  return wait;
}

// 备用的一个 pi 进程：Pi 带着用户自己的扩展、MCP 启动要好几秒到十几秒。建过一个会话后，按同样的目录和说明先起好下一个，
// 下次再建同样的会话直接拿来用。只留一个，放 30 分钟没用上就关掉；只出文字的会话（lean）TapKite 自己会预先建好下一个，这里不再备
let spare = null; // { key, session, ready: Promise<boolean>, timer }
const spareKey = (cwd, meta) => JSON.stringify([cwd, meta?.systemPrompt?.append || "", !!meta?.lean, !!meta?.practice]);
function dropSpare() {
  if (!spare) return;
  clearTimeout(spare.timer);
  spare.session.close();
  spare = null;
}
function prepareSpare(cwd, meta) {
  if (meta?.lean) return;
  const key = spareKey(cwd, meta);
  if (spare && spare.key === key && !spare.session.closed) return;
  dropSpare();
  const session = new PiSession(randomUUID(), cwd, meta);
  const ready = session.describe().then(() => true, () => false);
  const mine = { key, session, ready, timer: setTimeout(() => { if (spare === mine) dropSpare(); }, 30 * 60 * 1000) };
  mine.timer.unref();
  spare = mine;
}

class PiSession {
  constructor(id, cwd, meta) {
    this.id = id;
    this.nextId = 1;
    this.waiters = new Map();
    this.models = [];
    this.levels = [];
    this.model = null;
    this.level = null;
    this.run = null; // { rpcId, sawText, error }
    this.closed = false;
    this.practice = meta?.lean === true && meta?.practice === true;
    this.stderrTail = [];

    // 正常的会话落盘（--session-id：这个目录下有这个 id 的会话就接着用，没有就新建），下次还能接回来；只出文字的不留
    const args = ["--mode", "rpc", ...(meta?.lean ? ["--no-session"] : ["--session-id", id])];
    const append = meta?.systemPrompt?.append;
    if (typeof append === "string" && append.trim()) args.push("--append-system-prompt", append);
    // lean：只要它出文字（改写、意图判断）—— 不给工具，不加载技能、项目说明、MCP，上下文小、不会动手。
    // 扩展要留着：用户自己配的模型提供方多半是扩展加进来的，关了扩展那些模型就没了
    if (meta?.lean) args.push("--no-tools", "--no-skills", "--no-context-files", "--no-prompt-templates", "--no-mcp");
    if (meta?.practice) args.push("--no-extensions");
    this.proc = spawn(PI_BIN, args, { cwd, stdio: ["pipe", "pipe", "pipe"], env: process.env });
    this.proc.on("error", (e) => this.died("起不来 pi：" + e.message));
    this.proc.on("exit", (code, sig) => this.died(`pi 进程结束（${sig ? "信号 " + sig : "退出码 " + code}）` + (this.stderrTail.length ? "：" + this.stderrTail.slice(-2).join(" | ") : "")));
    this.proc.stdin.on("error", () => {});
    lineReader(this.proc.stdout, (line) => {
      let rec;
      try { rec = JSON.parse(line); } catch { return; }
      this.onRecord(rec);
    });
    lineReader(this.proc.stderr, (line) => {
      const m = /Saved default (\S+\/\S+) is unavailable/.exec(line);
      if (m) this.savedDefault = m[1];
      this.stderrTail.push(line.slice(0, 300));
      if (this.stderrTail.length > 6) this.stderrTail.shift();
    });
  }

  send(rec) {
    if (this.closed) return;
    try { this.proc.stdin.write(JSON.stringify(rec) + "\n"); } catch {}
  }

  /** 发一条命令、等它的 response；失败时 reject(Error) */
  cmd(type, extra = {}, timeoutMs = 60000) {
    return new Promise((resolve, reject) => {
      if (this.closed) return reject(new Error(this.deathReason || "pi 已经退出"));
      const id = "c" + this.nextId++;
      const timer = setTimeout(() => { this.waiters.delete(id); reject(new Error(`pi 没在 ${timeoutMs / 1000} 秒内回应 ${type}`)); }, timeoutMs);
      this.waiters.set(id, (rec) => {
        clearTimeout(timer);
        rec.success ? resolve(rec.data) : reject(new Error(rec.error || type + " 失败"));
      });
      this.send({ id, type, ...extra });
    });
  }

  died(why) {
    if (this.closed) return;
    this.closed = true;
    this.deathReason = why;
    for (const w of this.waiters.values()) w({ success: false, error: why });
    this.waiters.clear();
    if (this.run) { const r = this.run; this.run = null; fail(r.rpcId, looksLikeAuth(why) ? -32000 : -32603, why); }
    sessions.delete(this.id);
    if (spare?.session === this) { clearTimeout(spare.timer); spare = null; }
    log(this.id.slice(0, 8), why);
  }

  close() {
    if (this.closing) return this.closing;
    if (this.closed) return;
    try { this.proc.stdin.end(); } catch {}
    const p = this.proc;
    if (this.practice) {
      this.closing = waitForPracticeExit(p);
      return this.closing;
    }
    setTimeout(() => { try { p.kill("SIGTERM"); } catch {} }, 1500).unref();
  }

  /// 问一遍现在的模型、可选的模型和思考档位。刚起来时模型可能还没定下来（提供方是扩展异步加进来的，
  /// 这时回的是没有模型或者 unknown/unknown，马上发话会失败）：等它定下来，最多等 12 秒
  async describe() {
    const deadline = Date.now() + 12000;
    const unsettled = () => !this.model || /^unknown\//i.test(this.model) || /\/unknown$/i.test(this.model);
    for (;;) {
      await this.describeOnce();
      if (!unsettled() || this.closed) return;
      // 模型列表已经有了、当前模型却没定下来：它启动时去找保存的默认模型，那会儿提供方还没加载完，就放弃了（stderr 里说了是哪个）。
      // 现在列表里有它了：替它选上，照样是「跟随它自己的配置」
      if (this.models.length) {
        const want = this.savedDefault;
        if (want && this.models.some((m) => m.value === want)) {
          try {
            const i = want.indexOf("/");
            await this.cmd("set_model", { provider: want.slice(0, i), modelId: want.slice(i + 1) });
            await this.describeOnce();
            log(this.id.slice(0, 8), "启动时没选上保存的默认模型，已替它选上 " + want);
          } catch (e) { log(this.id.slice(0, 8), "选保存的默认模型失败：" + e.message); }
        }
        break;
      }
      if (Date.now() > deadline) break;
      await new Promise((r) => setTimeout(r, 400));
    }
    if (unsettled()) this.model = null;
  }

  async describeOnce() {
    const [state, models, levels] = await Promise.all([
      this.cmd("get_state"),
      this.cmd("get_available_models").catch(() => ({ models: [] })),
      this.cmd("get_available_thinking_levels").catch(() => ({ levels: [] })),
    ]);
    this.model = state?.model ? state.model.provider + "/" + state.model.id : null;
    this.level = state?.thinkingLevel ?? null;
    this.messageCount = state?.messageCount ?? 0;
    this.models = (models?.models || []).map((m) => ({ value: m.provider + "/" + m.id, name: m.name || m.id, description: m.provider, images: (m.input || []).includes("image") }));
    this.levels = levels?.levels || [];
  }

  configOptions() {
    const opts = [];
    if (this.models.length || this.model) {
      const list = this.models.some((m) => m.value === this.model) || !this.model ? this.models : [{ value: this.model, name: this.model }, ...this.models];
      opts.push({ id: "model", name: "Model", category: "model", type: "select", currentValue: this.model || "",
                  options: list.map(({ value, name, description }) => ({ value, name, description })) });
    }
    if (this.levels.length > 1) {
      opts.push({ id: "thinking", name: "Thinking", category: "thought_level", type: "select", currentValue: this.level || this.levels[0],
                  options: this.levels.map((l) => ({ value: l, name: l })) });
    }
    return opts;
  }

  async setOption(configId, value) {
    if (configId === "model") {
      const i = String(value).indexOf("/");
      if (i <= 0) throw new Error("模型要写成 provider/id");
      await this.cmd("set_model", { provider: value.slice(0, i), modelId: value.slice(i + 1) });
    } else if (configId === "thinking") {
      await this.cmd("set_thinking_level", { level: value });
    } else {
      throw new Error("没有这个配置项：" + configId);
    }
    await this.describeOnce(); // 换了模型，可选的思考档位会变
  }

  async prompt(rpcId, blocks) {
    if (this.run) return fail(rpcId, -32600, "上一轮还没结束");
    const text = blocks.filter((b) => b.type === "text").map((b) => b.text).join("\n\n");
    const images = blocks.filter((b) => b.type === "image" && b.data).map((b) => ({ type: "image", data: b.data, mimeType: b.mimeType || "image/png" }));
    this.run = { rpcId, sawText: false, error: null, tools: new Map() };
    try {
      const data = await this.cmd("prompt", images.length ? { message: text, images } : { message: text });
      // handled：扩展命令之类直接处理掉了，不会有 agent_settled
      if (data?.disposition === "handled" && this.run?.rpcId === rpcId) { this.run = null; reply(rpcId, { stopReason: "end_turn" }); }
    } catch (e) {
      if (this.run?.rpcId === rpcId) { this.run = null; fail(rpcId, looksLikeAuth(e.message) ? -32000 : -32603, e.message); }
    }
  }

  cancel() {
    if (this.run) this.cmd("abort", {}, 30000).catch(() => {});
  }

  onRecord(rec) {
    if (rec.type === "response") {
      const w = rec.id && this.waiters.get(rec.id);
      if (w) { this.waiters.delete(rec.id); w(rec); }
      return;
    }
    if (rec.type === "extension_ui_request") return void this.onExtensionUI(rec);
    const run = this.run;
    if (!run) return;
    switch (rec.type) {
      case "message_update": {
        const e = rec.assistantMessageEvent || {};
        if (e.type === "text_delta" && e.delta) {
          run.sawText = true;
          update(this.id, { sessionUpdate: "agent_message_chunk", content: { type: "text", text: e.delta } });
        } else if (e.type === "thinking_delta" && e.delta) {
          update(this.id, { sessionUpdate: "agent_thought_chunk", content: { type: "text", text: e.delta } });
        }
        break;
      }
      case "message_end": {
        const m = rec.message || {};
        if (m.role === "assistant" && (m.stopReason === "error" || m.errorMessage)) run.error = m.errorMessage || "模型返回了错误";
        else if (m.role === "assistant") run.error = null; // 重试成功了
        break;
      }
      case "tool_execution_start":
        run.tools.set(rec.toolCallId, rec.toolName);
        update(this.id, { sessionUpdate: "tool_call", toolCallId: rec.toolCallId, status: "in_progress", ...describeTool(rec.toolName, rec.args) });
        break;
      case "tool_execution_end": {
        const text = resultText(rec.result);
        update(this.id, { sessionUpdate: "tool_call_update", toolCallId: rec.toolCallId, status: rec.isError ? "failed" : "completed",
                          ...(text ? { content: [{ type: "content", content: { type: "text", text } }] } : {}) });
        break;
      }
      case "auto_retry_end":
        if (rec.success === false && rec.finalError) run.error = rec.finalError;
        break;
      case "agent_settled": {
        this.run = null;
        if (rec.aborted) return reply(run.rpcId, { stopReason: "cancelled" });
        // 出了错、一个字都没回：当成这一轮失败（没配密钥、额度用完之类），把原因交回去
        if (run.error && !run.sawText) return fail(run.rpcId, looksLikeAuth(run.error) ? -32000 : -32603, run.error);
        reply(run.rpcId, { stopReason: "end_turn" });
        break;
      }
    }
  }

  /** 扩展弹的对话框：选一个 / 是否 → 交给客户端当成一次权限确认；要打字的（input / editor）没法转，直接取消。通知类的不用回 */
  async onExtensionUI(rec) {
    const answer = (body) => this.send({ type: "extension_ui_response", id: rec.id, ...body });
    if (rec.method === "select" || rec.method === "confirm") {
      const labels = rec.method === "confirm" ? ["确定", "取消"] : (rec.options || []).map(String);
      const options = labels.map((name, i) => ({ optionId: "o" + i, name, kind: /block|deny|reject|cancel|no|取消|拒绝/i.test(name) ? "reject_once" : "allow_once" }));
      const title = [rec.title, rec.message].filter(Boolean).join(" · ") || "需要你确认";
      const res = await askClient("session/request_permission", {
        sessionId: this.id, options,
        toolCall: { toolCallId: "ui-" + rec.id, title, kind: "other", status: "pending" },
      });
      const picked = res?.result?.outcome?.outcome === "selected" ? options.findIndex((o) => o.optionId === res.result.outcome.optionId) : -1;
      if (picked < 0) return answer({ cancelled: true });
      return rec.method === "confirm" ? answer({ confirmed: picked === 0 }) : answer({ value: labels[picked] });
    }
    if (rec.method === "input" || rec.method === "editor") answer({ cancelled: true });
  }
}

function resultText(result) {
  const parts = (result?.content || []).filter((c) => c.type === "text" && c.text).map((c) => c.text);
  const s = parts.join("\n");
  return s.length > 6000 ? s.slice(0, 6000) + "\n…" : s;
}

/** Pi 的工具 → ACP 的工具调用（kind、标题、涉及的文件）。不认识的工具照名字原样报 */
function describeTool(name, args = {}) {
  const path = args.path || args.file_path || args.file;
  const one = (s) => String(s ?? "").split("\n")[0].slice(0, 120);
  const base = { rawInput: args, ...(path ? { locations: [{ path: String(path) }] } : {}) };
  switch (name) {
    case "bash": return { ...base, kind: "execute", title: one(args.command) || "bash" };
    case "read": return { ...base, kind: "read", title: "Read " + one(path) };
    case "write": return { ...base, kind: "edit", title: "Write " + one(path) };
    case "edit": return { ...base, kind: "edit", title: "Edit " + one(path) };
    case "grep": return { ...base, kind: "search", title: "grep " + one(args.pattern) };
    case "find": return { ...base, kind: "search", title: "find " + one(args.pattern || args.glob || path) };
    case "ls": return { ...base, kind: "read", title: "ls " + one(path || ".") };
    default:
      if (/search/i.test(name)) return { ...base, kind: "search", title: name + (args.query ? " " + one(args.query) : "") };
      if (/fetch|browse|web/i.test(name)) return { ...base, kind: "fetch", title: name + (args.url ? " " + one(args.url) : "") };
      return { ...base, kind: "other", title: name };
  }
}

// ---------- ACP 请求 ----------
async function handle(msg) {
  const { id, method, params = {} } = msg;
  // 客户端对我们发的请求（权限确认）的回答
  if (method === undefined && id !== undefined) {
    const w = clientWaiters.get(id);
    if (w) { clientWaiters.delete(id); w(msg); }
    return;
  }
  const isRequest = id !== undefined;
  try {
    switch (method) {
      case "initialize":
        return reply(id, {
          protocolVersion: 1,
          agentInfo: { name: "pi-acp-bridge", title: "Pi", version: "1" },
          agentCapabilities: {
            promptCapabilities: { image: true, audio: false, embeddedContext: false },
            sessionCapabilities: { close: {}, resume: {} },
            // 建会话时可以追加系统提示（_meta.tapkite.systemPrompt.append）、可以要「只出文字」的会话（_meta.tapkite.lean）
            _meta: { tapkite: { systemPrompt: { append: true }, lean: true, practice: true } },
          },
          authMethods: [],
        });
      case "session/new": {
        const cwd = params.cwd || process.cwd(), meta = params._meta?.tapkite;
        if (meta?.practice && !meta?.lean) return fail(id, -32602, "练习仅支持无工具的精简会话");
        let s = null;
        // 有备好的、条件一样的就用它
        if (spare && spare.key === spareKey(cwd, meta)) {
          const mine = spare;
          spare = null;
          clearTimeout(mine.timer);
          if ((await mine.ready) && !mine.session.closed) s = mine.session; else mine.session.close();
        }
        const sid = s ? s.id : randomUUID();
        if (s) {
          sessions.set(sid, s);
        } else {
          s = new PiSession(sid, cwd, meta);
          sessions.set(sid, s);
          try {
            await s.describe();
          } catch (e) {
            s.close();
            sessions.delete(sid);
            return fail(id, looksLikeAuth(e.message) ? -32000 : -32603, "Pi 没起来：" + e.message);
          }
        }
        if (meta?.practice && s.savedDefault && s.model !== s.savedDefault) {
          s.close();
          sessions.delete(sid);
          return fail(id, -32603, "练习不加载 Pi 扩展，原来的模型不可用。请更换服务或跳过");
        }
        // 一个模型都没配（没登录任何提供方）：现在就说，别等到发了话才报错
        if (!s.model && !s.models.length) {
          s.close();
          sessions.delete(sid);
          return fail(id, -32000, "Authentication required: Pi 还没有可用的模型（先在终端运行 pi 登录或配好密钥）");
        }
        reply(id, { sessionId: sid, configOptions: s.configOptions() });
        prepareSpare(cwd, meta);
        return;
      }
      case "session/resume": {
        // 接回以前的会话：用同一个 id 再起一个 pi，它会从自己的会话文件里把之前的对话读回来
        const sid = params.sessionId;
        if (!sid) return fail(id, -32602, "缺 sessionId");
        let s = sessions.get(sid);
        if (!s) {
          s = new PiSession(sid, params.cwd || process.cwd(), params._meta?.tapkite);
          sessions.set(sid, s);
          try {
            await s.describe();
          } catch (e) {
            s.close();
            sessions.delete(sid);
            return fail(id, looksLikeAuth(e.message) ? -32000 : -32603, "Pi 没起来：" + e.message);
          }
          // 一条消息都没有：那个会话文件已经不在了，起来的是个空会话 —— 当成接不回来，让客户端另想办法
          if (!s.messageCount) {
            s.close();
            sessions.delete(sid);
            return fail(id, -32002, "这个会话已经不在了");
          }
        }
        return reply(id, { configOptions: s.configOptions() });
      }
      case "session/prompt": {
        const s = sessions.get(params.sessionId);
        if (!s) return fail(id, -32602, "没有这个会话");
        return void s.prompt(id, params.prompt || []);
      }
      case "session/cancel":
        sessions.get(params.sessionId)?.cancel();
        return;
      case "session/set_config_option": {
        const s = sessions.get(params.sessionId);
        if (!s) return fail(id, -32602, "没有这个会话");
        await s.setOption(params.configId, params.value);
        return reply(id, { configOptions: s.configOptions() });
      }
      case "session/close": {
        const closing = sessions.get(params.sessionId)?.close();
        sessions.delete(params.sessionId);
        if (closing) await closing;
        return reply(id, {});
      }
      default:
        if (isRequest) fail(id, -32601, "pi-acp-bridge 不提供 " + method);
    }
  } catch (e) {
    if (isRequest) fail(id, -32603, e?.message || String(e));
  }
}

lineReader(process.stdin, (line) => {
  if (shuttingDown) return;
  let msg;
  try { msg = JSON.parse(line); } catch { return; }
  handle(msg);
});
const shutdown = () => {
  if (shuttingDown) return;
  shuttingDown = true;
  dropSpare();
  for (const s of sessions.values()) s.close();
  const grace = new Promise((resolve) => setTimeout(resolve, 300).unref());
  Promise.all([grace, ...closingPractice]).then(() => process.exit(0));
  // Swift 的练习客户端为 session/close 留 1 秒。即使系统没有报告 exit，桥也有退出上限。
  if (closingPractice.size) setTimeout(() => process.exit(0), 1000).unref();
};
process.stdin.on("end", shutdown);
process.stdout.on("error", (e) => { if (e.code === "EPIPE") shutdown(); else throw e; });
process.on("SIGTERM", shutdown);
process.on("SIGINT", shutdown);
