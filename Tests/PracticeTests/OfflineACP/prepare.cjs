#!/usr/bin/env node
// The offline preparation test supplies only this stand-in as npm and npx.
const fs = require("node:fs")
const root = process.env.TAPKITE_PRACTICE_SANDBOX
if (!root || process.env.HOME !== root || !__filename.startsWith(root + "/.local/bin/")) process.exit(2)
const args = process.argv.slice(2)
const mode = fs.readFileSync(root + "/prepare-mode", "utf8")
const snapshot = JSON.stringify({cwd:process.cwd(),env:Object.entries(process.env).sort()})
const queries = root + "/cache-queries"
if (__filename.endsWith("/npm")) {
  if (args.join(" ") !== "config get cache") process.exit(3)
  fs.writeFileSync(queries, snapshot)
  if (mode === "probe-failure") process.exit(5)
  if (mode === "probe-cancel") {
    process.on("SIGTERM", () => {})
    fs.writeFileSync(root + "/probe-started", String(process.pid))
    setTimeout(() => process.exit(4), 3500)
  } else {
    console.log(root + "/nonstandard-cache")
  }
  return
}
if (!__filename.endsWith("/npx") || fs.readFileSync(queries, "utf8") !== snapshot) process.exit(6)
if (args.length !== 3 || args[0] !== "--yes" || args[1] !== "@agentclientprotocol/codex-acp@2.6.0" || args[2] !== "--version") process.exit(3)
if (mode === "cancel") process.on("SIGTERM", () => {})
fs.writeFileSync(root + "/prepare-started", String(process.pid))
if (mode === "cancel") {
  setTimeout(() => process.exit(4), 3500)
} else if (mode === "success") {
  const adapter = root + "/.npm/_npx/offline/node_modules/@agentclientprotocol/codex-acp/adapter.cjs"
  fs.copyFileSync(adapter + ".disabled", adapter)
} else {
  process.exit(5)
}
