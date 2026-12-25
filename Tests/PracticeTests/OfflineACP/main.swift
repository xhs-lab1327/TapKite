import Foundation

setvbuf(stdout,nil,_IOLBF,0)
if let phase = ProcessInfo.processInfo.environment["TAPKITE_TEST_CACHE"] {
    try verifyColdCache(phase)
    exit(0)
}
requireOfflineAdapters()
private let root = URL(fileURLWithPath:ProcessInfo.processInfo.environment["TAPKITE_PRACTICE_SANDBOX"]!)
private let script = root.appendingPathComponent("case")
private let log = root.appendingPathComponent("wire.jsonl")
private typealias Packet = [String:Any]
private var count = 0, failures = 0
private func check(_ condition: Bool,_ title: String) {
    count += 1
    if !condition { print("FAIL \(title)"); failures += 1 }
}
private func records(_ service: RewriteAgent,_ name: String) -> [Packet] {
    guard let text = try? String(contentsOf: log) else { return [] }
    return text.split(separator:"\n").compactMap { raw in
        guard let item = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? Packet,
              item["test"] as? String == name, item["service"] as? String == service.rawValue else { return nil }
        return item["packet"] as? Packet
    }
}
private func isPrompt(_ item:Packet) -> Bool {
    item["method"] as? String == "session/prompt" || item["type"] as? String == "prompt"
}
private func run(_ service: RewriteAgent,_ name: String) {
    let label = service.rawValue+"-"+name
    print("START \(label)")
    try! Data(name.utf8).write(to:script,options:.atomic)
    let selection = name=="selected" ? "offline/selected" : ""
    UserDefaults.standard.setVolatileDomain([ACPModelKeys.fast(.pi).model:selection,
                                             "agentCommand.pi":root.path+"/.local/bin/pi"],forName:UserDefaults.argumentDomain)
    let source = name == "summary" ? "新版日历定在下周一发布。设计组请在周三前交付图标，测试组周五完成最后一轮验收。" : "把会议纪要发我。"
    let instruction = name == "summary" ? "提取待办。仅返回 JSON 字符串数组，每项不超过 18 个字，保留时间。" : "改得更礼貌"
    let expected = name == "summary" ? #"["设计组周三前交图标","测试组周五验收","新版日历下周一发布"]"# : "能请您把会议纪要发给我吗？谢谢！"
    let client = ACPRewriter.makePracticeClient()
    var results: [Result<String,Error>] = []
    var cancelled = false
    let started = Date()
    client.rewrite(text:source,instruction:instruction,agent:service,timeout:name=="timeout" ? 1.25 : 4) { results.append($0) }
    while results.isEmpty && Date().timeIntervalSince(started)<6 {
        RunLoop.main.run(until:Date().addingTimeInterval(0.01))
        if name=="cancel", !cancelled, records(service,name).contains(where:isPrompt) {
            client.cancel()
            cancelled = true
        }
    }
    client.shutdown(grace:0.35)
    RunLoop.main.run(until:Date().addingTimeInterval(0.08))
    check(results.count==1,label+" completion count")
    guard let result = results.first else { return }
    switch result {
    case .success(let value):
        check((name=="summary" || name=="success") && value==expected,label+" actual output")
    case .failure(let error):
        guard let error = error as? ACPRewriteError else { check(false,label+" wrong error"); return }
        switch (name,error) {
        case ("fallback",.rpc), ("selected",.startFailed), ("no-model",.startFailed),
             ("unauthorized",.notLoggedIn), ("tool",.refused), ("tool-update",.refused), ("permission",.rpc),
             ("unsupported",.refused), ("cancel",.cancelled), ("timeout",.timeout): break
        default: check(false,label+" unexpected error "+error.localizedDescription)
        }
    }
    let events = records(service,name)
    if name=="unsupported" {
        check(events.isEmpty,label+" unsupported never launches")
        return
    }
    let launches = events.filter { $0["launch"] != nil }
    check(launches.count==1,label+" one process")
    guard let launch = launches.first else { return }
    let pi = service == .pi
    if pi {
        let arguments = launch["launch"] as? [String] ?? []
        for flag in ["--no-session","--no-tools","--no-skills","--no-mcp","--no-extensions","--no-context-files","--no-prompt-templates"] {
            check(arguments.contains(flag),label+" "+flag)
        }
    } else {
        let initParams = events.first { $0["method"] as? String == "initialize" }?["params"] as? Packet
        let caps = initParams?["clientCapabilities"] as? Packet
        let fs = caps?["fs"] as? [String:Bool]
        check(caps?["terminal"] as? Bool == false && fs?["readTextFile"]==false && fs?["writeTextFile"]==false,label+" deny file and terminal")
        let requests = events.filter { $0["method"] as? String == "session/new" }
        check(requests.count==1,label+" no prewarm/replenish")
        guard let params = requests.first?["params"] as? Packet else { return }
        check((params["cwd"] as? String)?.hasPrefix(root.path+"/")==true,label+" workspace")
        check((params["mcpServers"] as? [Any])?.isEmpty==true,label+" MCP")
        if service == .claude {
            let cfg = ((params["_meta"] as? Packet)?["claudeCode"] as? Packet)?["options"] as? Packet
            check((cfg?["tools"] as? [Any])?.isEmpty==true,label+" no tools")
            check((cfg?["settingSources"] as? [Any])?.isEmpty==true,label+" no ambient settings")
            check(cfg?["persistSession"] as? Bool==false && cfg?["maxTurns"] as? Int==1,label+" no persistence")
        } else {
            let cfg = launch["cfg"] as? Packet
            let features = cfg?["features"] as? [String:Bool] ?? [:]
            check(launch["mode"] as? String=="read-only",label+" read-only")
            check(cfg?["web_search"] as? String=="disabled" && (cfg?["mcp_servers"] as? Packet)?.isEmpty==true,label+" network tools")
            check(cfg?["project_doc_max_bytes"] as? Int==0 && (cfg?["history"] as? Packet)?["persistence"] as? String=="none",label+" no docs or history")
            for field in ["shell_tool","unified_exec","apps","plugins","computer_use","browser_use","image_generation","view_image","multi_agent","hooks","memories","js_repl"] {
                check(features[field]==false,label+" "+field)
            }
        }
    }
    let prompts = events.filter(isPrompt)
    if ["unauthorized","fallback","selected","no-model"].contains(name) {
        check(prompts.isEmpty,label+" unauthenticated no prompt")
        return
    }
    check(prompts.count==1,label+" one prompt")
    guard let prompt = prompts.first else { return }
    let blocks = (prompt["params"] as? Packet)?["prompt"] as? [Packet]
    let text = pi ? prompt["message"] as? String : blocks?.first?["text"] as? String
    check(pi ? prompt["images"]==nil : blocks?.count==1 && blocks?.first?["type"] as? String=="text",label+" text only")
    check(text==ACPRewriter.buildPrompt(text:source,instruction:instruction),label+" isolated prompt")
    check(text?.contains(Settings.shared.agentNotes)==false,label+" no personal notes")
    if ["tool","tool-update","cancel","timeout"].contains(name) {
        check(events.contains { $0["method"] as? String == "session/cancel" || $0["type"] as? String=="abort" },label+" cancellation on wire")
    }
    if name=="permission" {
        func response(_ id:Int) -> Packet? { events.first { $0["id"] as? Int==id } }
        let reject = (response(930)?["result"] as? Packet)?["outcome"] as? Packet
        let cancel = (response(931)?["result"] as? Packet)?["outcome"] as? Packet
        let onlyPermanent = (response(935)?["result"] as? Packet)?["outcome"] as? Packet
        check(onlyPermanent?["outcome"] as? String=="cancelled" && onlyPermanent?["optionId"] == nil,
              label+" no persistent permission decisions")
        check((response(936)?["error"] as? Packet)?["code"] as? Int == -32601,label+" unfamiliar provider request")
        check(reject?["optionId"] as? String=="reject" && cancel?["outcome"] as? String=="cancelled",label+" permission denied")
        for id in 932...934 { check((response(id)?["error"] as? Packet)?["code"] as? Int == -32601,label+" unsupported request \(id)") }
    }
}

for service in [RewriteAgent.kimi,.agy,.dsh] {
    check(!ACPRewriter.supportsPractice(service),"unsupported \(service)")
    run(service,"unsupported")
}
for service in [RewriteAgent.codex,.claude,.pi] {
    check(ACPRewriter.supportsPractice(service),"supported \(service)")
    for name in ["success","summary","unauthorized","tool","tool-update","cancel","timeout","permission"] {
        if service == .pi && name == "permission" { continue }
        run(service,name)
    }
}
for test in ["fallback","selected","no-model"] { run(.pi,test) }

// Exercise deletion exclusively against temporary, in-process-owned fake peers.
ACPRewriter.allowsAutomaticInstall = false
for scenario in ["success","error","unsupported","unavailable"] {
    let name = "forget-" + scenario
    let agent:RewriteAgent = scenario == "unavailable" ? .kimi : .codex
    if agent == .kimi {
        UserDefaults.standard.setVolatileDomain(["agentCommand.kimi": root.path+"/nonexistent"],forName:UserDefaults.argumentDomain)
        precondition(agent.executablePath == nil)
    }
    try! Data(name.utf8).write(to:script,options:.atomic)
    let start = Log.messages.count
    let client = ACPRewriter.makeDeletionTestClient()
    client.forgetSession(agent:agent, sessionId:"TAPKITE_PRACTICE_SECRET_SESSION")
    let diagnostic = ["success":"发起会话删除请求", "error":"服务未确认会话删除请求",
                      "unsupported":"服务不支持会话删除请求", "unavailable":"本机服务不可用"][scenario]!
    let end = Date().addingTimeInterval(4)
    while Date()<end && !Log.messages.dropFirst(start).contains(where:{$0.contains(diagnostic)}) {
        RunLoop.main.run(until:Date().addingTimeInterval(0.01))
    }
    RunLoop.main.run(until:Date().addingTimeInterval(0.1))
    client.shutdown(grace:0.5)
    let messages = Log.messages.dropFirst(start)
    let sent = scenario == "success" || scenario == "error"
    let packets = records(agent,name)
    check(messages.contains(where:{$0.contains(diagnostic)}),name+" generic status")
    check(!messages.contains(where:{$0.contains("也删掉") || $0.contains("已删除")}),name+" no promise of deletion")
    check(packets.filter{$0["method"] as? String == "session/delete"}.count == (sent ? 1 : 0),name+" best effort only once")
    check(!packets.contains(where:isPrompt),name+" no prompt")
    check(messages.filter{$0.contains("[ACP] 发起会话删除请求")}.count == (sent ? 1 : 0),name+" truthful attempt count")
    print("PASS: " + name)
}

// 命令行升级了（旧文件没了、链接指到新的）：下次用这条连接时空闲就换一条新的；没换掉的不动
do {
    let name = "forget-swap", fm = FileManager.default
    let bin = root.appendingPathComponent(".local/bin")
    let link = bin.appendingPathComponent("codex"), v1 = bin.appendingPathComponent("codex-v1"), v2 = bin.appendingPathComponent("codex-v2")
    try! fm.moveItem(at:link,to:v1)
    try! fm.createSymbolicLink(at:link,withDestinationURL:v1)
    try! Data(name.utf8).write(to:script,options:.atomic)
    let start = Log.messages.count
    let client = ACPRewriter.makeDeletionTestClient()
    func deletes() -> Int { records(.codex,name).filter{$0["method"] as? String == "session/delete"}.count }
    func forget(_ n:Int) {
        client.forgetSession(agent:.codex, sessionId:"TAPKITE_PRACTICE_SWAP_\(n)")
        let end = Date().addingTimeInterval(6)
        while Date()<end && deletes()<n { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        RunLoop.main.run(until:Date().addingTimeInterval(0.05))
    }
    forget(1)
    let first = client.debugAgentProcessID(for:.codex)
    check(deletes()==1 && first != nil,name+" first request on the original CLI")
    forget(2)
    check(deletes()==2 && client.debugAgentProcessID(for:.codex)==first,name+" CLI still in place keeps the connection")
    try! fm.copyItem(at:v1,to:v2)
    try! fm.removeItem(at:link)
    try! fm.createSymbolicLink(at:link,withDestinationURL:v2)
    try! fm.removeItem(at:v1)
    forget(3)
    let second = client.debugAgentProcessID(for:.codex)
    check(deletes()==3,name+" request still served after the CLI was replaced")
    check(second != nil && second != first,name+" connection restarted on the new CLI")
    check(Log.messages.dropFirst(start).contains(where:{$0.contains("换一条新的连接")}),name+" says why it restarted")
    check(!Log.messages.dropFirst(start).contains(where:{$0.contains("反复退出") || $0.contains("秒后重启")}),name+" not treated as a crash")
    if let first {
        let end = Date().addingTimeInterval(2)
        while Date()<end && kill(first,0)==0 { RunLoop.main.run(until:Date().addingTimeInterval(0.02)) }
        check(kill(first,0) == -1,name+" old adapter gone")
    }
    forget(4)
    check(deletes()==4 && client.debugAgentProcessID(for:.codex)==second,name+" no further restart once on the new CLI")
    client.shutdown(grace:0.5)
    print("PASS: " + name)
}

let wire = (try? String(contentsOf:log)) ?? ""
check(!wire.contains(Settings.shared.agentNotes),"no personal preferences anywhere")
let children = Set(wire.split(separator:"\n").flatMap { row -> [Int32] in
    guard let item = try? JSONSerialization.jsonObject(with:Data(row.utf8)) as? Packet else { return [] }
    return ["pid","bridge"].compactMap { (item[$0] as? NSNumber)?.int32Value }
})
check(children.count==41,"16 practice adapters, 3 deletion adapters, 2 swap adapters and 10 Pi bridge + RPC process pairs")
let end = Date().addingTimeInterval(2)
while Date() < end && children.contains(where:{ kill($0,0)==0 }) {
    RunLoop.main.run(until:Date().addingTimeInterval(0.05))
}
for pid in children { check(kill(pid,0) == -1 && errno==ESRCH,"process \(pid) still alive") }
print("Observed \(children.count) fixture processes including Pi bridges")
print("TOTAL \(count) ACP checks · \(failures) failures")
if failures>0 { exit(1) }
