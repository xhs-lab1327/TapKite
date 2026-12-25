#!/usr/bin/env node
// Synthetic protocol peer, outside the application. No files outside the
// isolated build directory, no accounts, no model calls, no tool execution.
const fs = require("node:fs")
const readline = require("node:readline")
const root = process.env.TAPKITE_PRACTICE_SANDBOX
const pi = process.argv[1].endsWith("/pi.cjs")
const service = pi ? "pi" : process.argv[1].includes("claude-agent-acp") ? "claude" : "codex"
if (!root || !__filename.startsWith(root + "/") || !process.cwd().startsWith(root + "/")) process.exit(2)
const test = fs.readFileSync(root + "/case", "utf8")
const log = packet => fs.appendFileSync(root + "/wire.jsonl", JSON.stringify({test,service,pid:process.pid,bridge:pi?process.ppid:null,packet})+"\n")
const write = packet => console.log(JSON.stringify(packet))
const response = "能请您把会议纪要发给我吗？谢谢！"
const tasks = '["设计组周三前交图标","测试组周五验收","新版日历下周一发布"]'
const sid = "practice-only"
const send = (method,params,id=undefined) => write({jsonrpc:"2.0",id,method,params})
const reply = (id,result) => write({jsonrpc:"2.0",id,result})
const update = delta => send("session/update",{sessionId:sid,update:delta})
const fail = (id,code,message) => write({jsonrpc:"2.0",id,error:{code,message}})
let promptID, permissionCount = 0
const paused = () => test==="cancel" || test==="timeout" || test==="tool" || test==="tool-update" || test==="permission"
log({launch:process.argv.slice(2),cfg:JSON.parse(process.env.CODEX_CONFIG || "{}"),mode:process.env.INITIAL_AGENT_MODE})
if (pi && test==="fallback") console.error("Saved default offline/configured is unavailable")

function receiveACP(p) {
  const {id,method,params} = p
  switch(method) {
    case "initialize":
      if (test.startsWith("forget-")) return reply(id,{protocolVersion:1,agentCapabilities:{sessionCapabilities:test==="forget-unsupported"?{}:{delete:{}}}})
      return reply(id,{protocolVersion:1,agentInfo:{name:"TAPKITE_PRACTICE_SECRET_AGENT"},agentCapabilities:{sessionCapabilities:{close:{},delete:{},systemPrompt:{}}}})
    case "session/delete":
      if (test==="forget-error") return fail(id,-32000,"Authentication required: TAPKITE_PRACTICE_SECRET_SERVER " + params.sessionId)
      return reply(id,{})
    case "session/new":
      if (test==="unauthorized") return fail(id,-32000,"Authentication required")
      return reply(id,{sessionId:sid})
    case "session/prompt":
      promptID=id
      if (test==="tool" || test==="tool-update") {
        return update({sessionUpdate:test==="tool" ? "tool_call" : "tool_call_update",toolCallId:"marker",status:"pending"})
      }
      if (test==="permission") {
        console.error("TAPKITE_PRACTICE_SECRET_STDERR")
        console.log("TAPKITE_PRACTICE_SECRET_MALFORMED")
        const req = {sessionId:sid, toolCall:{title:"TAPKITE_PRACTICE_SECRET_TITLE"}}
        send("session/request_permission",{...req,options:[{kind:"allow_always",optionId:"allow"},{kind:"reject_once",optionId:"reject"}]},930)
        send("session/request_permission",{...req,options:[{kind:"allow_once",optionId:"allow"}]},931)
        send("fs/read_text_file",{sessionId:sid,path:"ignored"},932)
        send("terminal/create",{sessionId:sid,command:"ignored"},933)
        send("fs/write_text_file",{sessionId:sid,path:"ignored",content:"ignored"},934)
        send("session/request_permission",{...req,options:[{kind:"reject_always",optionId:"persistent"}]},935)
        send("TAPKITE_PRACTICE_SECRET_METHOD",{sessionId:sid},936)
        return
      }
      if (paused()) return
      update({sessionUpdate:"agent_message_chunk",content:{type:"text",text:test==="summary" ? tasks : response}})
      return reply(id,{stopReason:"end_turn"})
    case "session/cancel":
      if (promptID) reply(promptID,{stopReason:"cancelled"})
      return
    default:
      if (typeof id === "number" && id >= 930 && id <= 936) {
        if (++permissionCount===7) fail(promptID,-32603,"TAPKITE_PRACTICE_SECRET_ERROR")
      } else if (id !== undefined) reply(id,{})
  }
}

function receivePi(p) {
  const {id,type} = p
  if (type==="get_state" && test==="unauthorized")
    return write({id,type:"response",command:type,success:false,error:"Authentication required"})
  const data = type==="get_state" && test!=="no-model" ? {model:{provider:"offline",id:"practice"}} :
    (type==="get_available_models" && test==="no-model" ? {models:[{provider:"offline",id:"other"}]} : {})
  write({id,type:"response",command:type,success:true,data})
  if (type==="prompt") {
    if (test==="tool") return write({type:"tool_execution_start",toolName:"unknown",toolCallId:"marker",args:{}})
    if (test==="tool-update") return write({type:"tool_execution_end",toolName:"unknown",toolCallId:"marker",result:{}})
    if (paused()) return
    write({type:"message_update",assistantMessageEvent:{type:"text_delta",delta:test==="summary" ? tasks : response}})
    write({type:"agent_settled"})
  }
  if (type==="abort") write({type:"agent_settled",aborted:true})
}

readline.createInterface({input:process.stdin}).on("line",line=>{
  const p=JSON.parse(line)
  log(p)
  if (pi) receivePi(p)
  else receiveACP(p)
})
