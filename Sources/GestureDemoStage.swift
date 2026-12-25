import SwiftUI

/// 示范舞台上那条反馈画成什么
enum GestureFeedback { case caption, listening, processing, failure }

/// 首次引导和手势预览共享绘制。compact 仅供手感演示，永远不接收真实语音。
struct GestureDemoStage: View {
    let layout: GestureLayout
    let motion: GestureMotion
    let delay: TimeInterval
    var result: PracticeResult?
    var feedback = ""
    /// feedback 画成什么：小字提示（还没按够、试手感的读数）/ 真胶囊在听 / 在处理 / 失败
    var feedbackStyle = GestureFeedback.listening
    var inputLevel: Float?
    var covered = false
    var undo: (() -> Void)?
    var reduceAnimation = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @StateObject private var ticker = GestureTicker()
    @State private var checked = Set<Int>()

    private typealias Style = DS.Lesson
    private var compact: Bool { layout.compact }
    private var scene: PracticeScene { layout.scene }
    private var reduced: Bool { reduceMotion || reduceAnimation }
    private var dark: Bool { scheme == .dark }
    private var panel: Color { compact ? (dark ? Style.rgb(0x25252B) : .white).opacity(0.97) : Style.panel }
    private var ink: Color { compact ? DS.Workspace.ink : Style.ink }
    private var muted: Color { compact ? DS.Workspace.muted : Style.copy }
    private var soft: Color { dark ? Color.white.opacity(0.08) : compact ? Color.gray.opacity(0.11) : Style.rgb(0x1D5336).opacity(0.035) }
    private var hot: Color { dark || compact ? Style.rgb(0xECAA3A).opacity(0.15) : Style.rgb(0xFFEDCC) }
    private var mark: Color { compact ? Style.rgb(0xE99A23) : Style.mark }
    private var radius: CGFloat { compact ? 9 : 14 }

    var body: some View {
        let pose = GesturePose.frame(motion, at: ticker.elapsed(for:motion), layout: layout, delay: delay, reduced: reduced)
        let rect = layout.panel(progress: pose.progress)
        let size = layout.size
        ZStack(alignment:.topLeading) {
            desktop
            menu(pose)
            if !covered {
                if scene != .desktop || pose.progress > 0 {
                    window(pose, rect: rect)
                        .frame(width: rect.width, height: rect.height)
                        .background(panel)
                        .clipShape(RoundedRectangle(cornerRadius: radius))
                        .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Style.edge, lineWidth: 0.8))
                        .shadow(color: Style.rgb(0x0B1029).opacity(0.18), radius: 8, y: 4)
                        .shadow(color: Style.rgb(0x18172E).opacity(0.18), radius: 2, y: 1)
                        .scaleEffect(scene == .desktop ? 1-(1-pose.progress)*(compact ? 0.22 : 0.08) : 1)
                        .opacity(scene == .desktop ? pose.progress : 1)
                        .position(x:rect.midX, y:rect.midY+(scene == .desktop && !compact ? 22*(1-pose.progress) : 0))
                }
                if scene == .summary && pose.progress > 0 { summary(pose) }
                if pose.focus { highlight(pose, rect: rect) }
                if pose.aim != .none { aim(pose) }
                if let wave = pose.ripple { ripple(wave).position(pose.point) }
                if let fraction = pose.ring { ring(fraction).position(pose.point) }
                if let cursorPoint = pose.cursor { cursor(cursorPoint, pressed: pose.ring != nil) }
                if !pose.message.isEmpty || !feedback.isEmpty || pose.typed { message(pose) }
            }
        }
        .frame(width: size.width, height: size.height)
        .foregroundStyle(ink)
        .clipShape(RoundedRectangle(cornerRadius: compact ? 11 : 16))
        .overlay(RoundedRectangle(cornerRadius: compact ? 11 : 16).strokeBorder(Style.outline, lineWidth: compact ? 0 : 1))
        .onAppear { play() }
        .onChange(of: motion) { _,_ in play() }
        .onChange(of: reduced) { _,_ in play() }
        .onChange(of: result) { _,_ in checked = [] }
        .onDisappear { ticker.stop() }
    }

    private func play() { ticker.run(motion, compact: compact, delay: delay, reduced: reduced) }

    private var desktop: some View {
        ZStack {
            Style.badge
            GestureLandscape(tone: compact ? .mist : dark ? .graphite : .sage)
                .saturation(0.85)
                .opacity(compact ? 1 : dark ? 0.56 : 0.83)
        }
        .frame(width:layout.size.width,height:layout.size.height)
    }

    private func menu(_ pose: GesturePose) -> some View {
        HStack(spacing: compact ? 9 : 12) {
            Text(scene == .desktop && pose.progress > 0 ? "日历" : scene.app).bold()
            Text("文件　 编辑　 显示")
            Spacer()
            DS.menuMark(size: compact ? 11 : 15)
            Image(systemName:"magnifyingglass")
            Text("9:41")
        }
        .font(.system(size: compact ? 9 : 12,weight:.medium))
        .foregroundStyle(compact ? .white : Style.menuInk)
        .padding(.horizontal, layout.size.width*0.026)
        .frame(width:layout.size.width, height:layout.menuHeight)
        .background(dark || compact ? Style.rgb(0x0C1220).opacity(0.15) : Style.rgb(0xF5FFF6).opacity(0.45))
        .accessibilityHidden(true)
    }

    private func window(_ pose: GesturePose, rect: CGRect) -> some View {
        VStack(spacing:0) {
            bar(pose)
            switch scene {
            case .window: note
            case .desktop: calendar
            case .typing, .rewrite: messages(pose,rect:rect)
            case .summary: mail
            }
        }
    }

    private func bar(_ pose: GesturePose) -> some View {
        let holding = pose.ring != nil && !compact
        let active = scene == .window && (pose.aim == .target || holding)
        let header = scene == .desktop ? "日历" : (scene == .typing || scene == .rewrite) ? "林夏" : scene.app
        let titleShape = UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius)
        return ZStack {
            Text(header)
            HStack(spacing:compact ? 4 : 5) {
                ForEach(compact ? [0xFF635B,0xFFBC3A,0x33C64C] : [0xC27770,0xDEC082,0x6CB57A],id:\.self) { color in
                    Circle().fill(Style.rgb(color)).frame(width: compact ? 7 : 10, height: compact ? 7 : 10)
                }
                Spacer()
                Image(systemName:scene == .window ? "pencil" : "magnifyingglass")
                    .font(.system(size:compact ? 12 : 16))
            }
            .padding(.horizontal, compact ? 11 : 22)
        }
        .font(.system(size:compact ? 11 : 15,weight:.semibold))
        .frame(height:layout.barHeight)
        .opacity(active && holding ? 0 : 1)
        .background(active ? hot : soft)
        .overlay(alignment:.bottom) { if !active { Rectangle().fill(Style.outline).frame(height:0.7) } }
        .overlay { if active { titleShape.strokeBorder(mark, lineWidth:2) } }
        .accessibilityHidden(true)
    }

    private var note: some View {
        VStack(alignment:.leading,spacing:compact ? 5 : 8) {
            Text("周末徒步").font(.system(size:compact ? 14.5 : 19.5,weight:.semibold))
                .frame(height:compact ? 21 : 28)
            ForEach(["确认路线", "带上相机和水"],id:\.self) { item in
                HStack(spacing:compact ? 7 : 10) {
                    if item == "确认路线" {
                        Image(systemName:"checkmark.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.white,Style.rgb(compact ? 0xEDAA27 : 0xB18C40))
                    } else { Image(systemName:"circle").opacity(0.58) }
                    Text(item)
                }
                .lineLimit(1)
                .frame(height:compact ? 17 : 23)
            }
        }
        .font(.system(size:compact ? 12 : 16))
        .foregroundStyle(compact ? ink : Style.page)
        .padding(.top,compact ? 0 : 9)
        .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.leading)
        .padding(.horizontal,compact ? 17 : 35)
    }

    private var calendar: some View {
        VStack(alignment:.leading,spacing:compact ? 8 : 13) {
            HStack(spacing:10) {
                Text(compact ? "周五，12 月 11 日" : "周一")
                    .font(.system(size:compact ? 14 : 20,weight:.semibold))
                if !compact { Text("11 月 16 日").foregroundStyle(muted) }
            }
            appointment("10:00", compact ? "项目讨论" : "项目周会", 0x659ADB)
            if !compact { appointment("15:30", "设计评审", 0x3CAE87) }
        }
        .font(.system(size:compact ? 12 : 15))
        .padding(.horizontal, compact ? 17 : 33)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
    }

    private func appointment(_ time: String,_ title: String,_ hex: Int) -> some View {
        HStack(spacing:compact ? 9 : 15) {
            Text(time).monospacedDigit().fontWeight(.medium)
            Text(title)
            Spacer()
        }
        .padding(.horizontal,compact ? 9 : 14)
        .frame(height:compact ? 28 : 39)
        .background(Style.rgb(hex).opacity(0.10),in:RoundedRectangle(cornerRadius:4))
        .overlay(alignment:.leading) { Rectangle().fill(Style.rgb(hex)).frame(width:3) }
    }

    private func draft(_ progress: CGFloat) -> String {
        if compact {
            // 仅手势预览中的示范文字。语音练习分支只展示原稿或真实回包。
            if scene == .rewrite { return progress > 0 ? "麻烦今天把初稿发给我，谢谢！" : "今天发我初稿。" }
            return progress > 0 ? scene.prompt : "发消息…"
        }
        switch result {
        case .draft(let text), .rewritten(let text): return text
        default: return scene == .rewrite ? PracticeScene.draft : "输入信息"
        }
    }

    private func messages(_ pose: GesturePose, rect: CGRect) -> some View {
        let rewrite = scene == .rewrite
        let active = pose.aim == .target || pose.ring != nil
        let field = layout.target
        let text = draft(pose.progress)
        return ZStack(alignment:.topLeading) {
            Text(rewrite ? (compact ? "初稿什么时候要？" : "会议开完了，我整理一下。") : "明天几点见？")
                .font(.system(size:compact ? 12 : 15))
                .padding(.horizontal,compact ? 11 : 16)
                .frame(height:compact ? 29 : 42)
                .background(soft,in:UnevenRoundedRectangle(topLeadingRadius:18,bottomLeadingRadius:5,bottomTrailingRadius:18,topTrailingRadius:18))
                .padding(.top,compact ? 9 : 23)
                .padding(.leading,compact ? 14 : 25)
            if case .rewritten = result, let undo {
                HStack {
                    Text(PracticeScene.draft).strikethrough().foregroundStyle(muted)
                    Spacer()
                    Button(action:undo) {
                        Label("撤销",systemImage:"arrow.uturn.backward").padding(.horizontal,10).frame(height:31)
                            .background(soft,in:RoundedRectangle(cornerRadius:8))
                    }.buttonStyle(.plain)
                }
                .font(DS.Workspace.control)
                .padding(.leading,39).padding(.trailing,29)
                .padding(.top,(field.minY - rect.minY - layout.barHeight - 39).rounded())
            }
            HStack(spacing:3) {
                if !compact && text.count > 23 {
                    ScrollView(.vertical) {
                        Text(verbatim:text).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                    }.padding(.vertical,6)
                } else {
                    Text(verbatim:text).lineLimit(1).minimumScaleFactor(0.80)
                        .foregroundStyle(!rewrite && pose.progress == 0 ? muted : ink)
                    if !compact { Rectangle().fill(mark).frame(width:1.5,height:19) }
                    Spacer(minLength:2)
                }
                if compact {
                    Image(systemName:rewrite ? "arrow.up.circle.fill" : "mic")
                        .foregroundStyle(.blue)
                }
            }
            .font(.system(size:compact ? 12 : 16))
            .padding(.horizontal,compact ? 13 : 19)
            .frame(width:field.width,height:field.height)
            .background(active ? hot : compact ? .clear : soft,in:Capsule(style:.circular))
            .overlay(Capsule(style:.circular).strokeBorder(active ? mark : Style.edge,lineWidth:active ? 2 : 1))
            .position(x: field.midX-rect.minX, y: field.midY-rect.minY-layout.barHeight)
            if compact && rewrite && pose.progress > 0 {
                Label("示例已改写",systemImage:"checkmark").font(.caption).foregroundStyle(Style.green)
                    .padding(.top,110).padding(.leading,18)
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private var mail: some View {
        let excerpt = compact ? "设计组周三交图标，测试组周五验收，新版日历下周一发布。" : PracticeScene.mail
        var highlighted = AttributedString(excerpt)
        if result == nil { highlighted.backgroundColor = Style.rgb(0x5893FF).opacity(0.37) }
        return VStack(alignment:.leading,spacing:compact ? 8 : 21) {
            Text("新版日历发布计划")
                .font(.system(size:compact ? 14 : 18,weight:.semibold))
            Text(highlighted)
                .font(.system(size:compact ? 12 : 16))
                .lineSpacing(compact ? 3 : 5)
                .padding(.horizontal, compact ? 0 : 4)
                .fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
        }
        .padding(.top,compact ? 12 : 18)
        .padding(.horizontal,compact ? 17 : 26)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
    }

    @ViewBuilder private func summary(_ pose: GesturePose) -> some View {
        if compact {
            VStack(alignment:.leading,spacing:5) {
                Label("待办示例",systemImage:"checklist").foregroundStyle(Style.rgb(0xFFBD58)).bold()
                Text("· 周三交图标\n· 周五验收\n· 下周一发布新版日历")
            }
            .foregroundStyle(.white).font(.system(size:11.5))
            .padding(12).frame(width:164)
            .background(Style.rgb(0x191922),in:RoundedRectangle(cornerRadius:10))
            .offset(x:175,y:89+(1-pose.progress)*12).opacity(pose.progress)
        } else if case .tasks(let items) = result {
            VStack(alignment:.leading,spacing:8) {
                HStack(spacing:7) {
                    Image(systemName:"checklist")
                    Text("练习待办").font(DS.Workspace.section)
                    Spacer()
                    Text("已完成 \(checked.count)/\(items.count)").font(DS.Workspace.caption).foregroundStyle(muted)
                }
                .foregroundStyle(Style.action)
                ViewThatFits(in:.vertical) {
                    taskList(items)
                    ScrollView { taskList(items) }
                }
            }
            .padding(.horizontal,24).padding(.vertical,21)
            .frame(width:260)
            .frame(maxHeight:240,alignment:.top)
            .fixedSize(horizontal:false,vertical:true)
            .background(panel,in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(Style.edge,lineWidth:1))
            .shadow(color:.black.opacity(0.2),radius:11,y:6)
            .offset(x: min(453,layout.size.width - 275) + 16*(1-pose.progress),
                    y: min(items.count > 3 ? 80 : 112,layout.size.height - 249))
            .opacity(pose.progress)
        }
    }

    private func taskList(_ tasks: [String]) -> some View {
        VStack(alignment:.leading,spacing:0) {
            ForEach(tasks.indices,id:\.self) { i in
                Toggle(isOn:Binding(get:{ checked.contains(i) },set:{ marked in
                    if marked { checked.insert(i) } else { checked.remove(i) }
                })) {
                    Text(verbatim:tasks[i]).strikethrough(checked.contains(i))
                        .font(DS.Workspace.body).fixedSize(horizontal:false,vertical:true)
                }
                .toggleStyle(.checkbox).tint(Style.primary).frame(minHeight:33)
            }
        }
    }

    private func highlight(_ pose: GesturePose, rect: CGRect) -> some View {
        let target = scene == .desktop ? CGRect(origin:.zero,size:layout.size).insetBy(dx:3,dy:3)
                   : (scene == .rewrite || scene == .typing) ? layout.target : rect
        let colors = [0xA85CF5,0x3D87FF,0x3FB0FF,0x8A6CFF,0xF57BD8,0xFF5468,0xFFA24D,0xF57BD8,0xA85CF5].map(Style.rgb)
        let stroke = scene == .window ? AnyShapeStyle(Color.blue) :
            AnyShapeStyle(AngularGradient(colors:colors,center:.center,angle:.degrees(pose.angle)))
        return RoundedRectangle(cornerRadius: scene == .typing || scene == .rewrite ? 24 : 10)
            .stroke(stroke,lineWidth:2.5).shadow(color: .blue.opacity(0.5),radius:6)
            .frame(width:target.width,height:target.height)
            .position(x:target.midX,y:target.midY)
    }

    private func aim(_ pose: GesturePose) -> some View {
        let p = layout.marker
        let d: CGFloat = compact ? 14 : 21
        let outline = pose.aim == .outline
        return ZStack {
            if scene == .desktop && !compact {
                Capsule().fill(panel).frame(width:layout.device == .mouse ? 132 : 104,height:45)
                    .shadow(color:.black.opacity(0.18),radius:5,y:1)
                    .position(x:layout.center.x,y:p.y)
            }
            if let pulse = pose.pulse {
                Circle().strokeBorder(mark,lineWidth:1.5)
                    .frame(width:(d+8)*(0.78+pulse),height:(d+8)*(0.78+pulse))
                    .opacity(1-pulse).position(p)
            }
            if outline {
                Circle().strokeBorder(Style.muted,lineWidth:1).frame(width:d,height:d).position(p)
            } else {
                Circle().fill(LinearGradient(colors:[Style.rgb(0xFFBF4D),Style.rgb(0xEE8200)],startPoint:.top,endPoint:.bottom))
                    .frame(width:d,height:d)
                    .overlay(Circle().strokeBorder(.white,lineWidth:2))
                    .overlay(Circle().stroke(mark,lineWidth:1))
                    .shadow(color:mark.opacity(0.38),radius:4,y:2).position(p)
                if !compact {
                    Text(layout.device.hold(ai:scene.ai))
                        .font(.system(size:14,weight:.semibold)).foregroundStyle(Style.action)
                        .frame(width:80,alignment:.leading).position(x:p.x+61,y:p.y)
                }
            }
        }
        .frame(width:layout.size.width,height:layout.size.height)
        .accessibilityHidden(true)
    }

    /// 按住的进度：按下处一个被按住的光点，外面一圈细线慢慢走满；走满了就是真的长按触发的那一刻
    private func ring(_ fraction: CGFloat) -> some View {
        let d: CGFloat = compact ? 30 : 36
        return ZStack {
            Circle().fill(mark.opacity(0.22)).frame(width:d*0.62,height:d*0.62)
                .scaleEffect(0.82+0.18*fraction)
            Circle().stroke(.white.opacity(0.55),lineWidth:2)
            Circle().trim(from:0,to:fraction)
                .stroke(mark,style:StrokeStyle(lineWidth:2.6,lineCap:.round)).rotationEffect(.degrees(-90))
                .shadow(color:mark.opacity(0.55),radius:3)
        }
        .frame(width:d,height:d)
        .opacity(fraction >= 1 ? 0.55 : 1)
        .accessibilityHidden(true)
    }

    /// 按够了的那一下：和真的一样，从按下处放出两圈波纹（20 → 90 点，第二圈稍晚、稍淡），中间的光点鼓一下再淡掉
    private func ripple(_ progress: CGFloat) -> some View {
        let unit: CGFloat = compact ? 0.62 : 1
        func wave(_ start: CGFloat, _ end: CGFloat, _ alpha: CGFloat) -> some View {
            let p: CGFloat = min(1,max(0,(progress-start)/(1-start)))
            let eased: CGFloat = 1 - pow(1-p,3)
            let width: CGFloat = 4 - 2.8*eased
            let side: CGFloat = (20 + (end-20)*eased) * unit
            let shown: CGFloat = p <= 0 ? 0 : alpha*(1-p)
            return Circle().stroke(mark,lineWidth:width)
                .frame(width:side,height:side)
                .shadow(color:mark.opacity(0.7),radius:4)
                .opacity(shown)
        }
        let dot: CGFloat = min(1,progress/0.4)
        let dotScale: CGFloat = 0.45 + 0.6*dot
        let dotOpacity: CGFloat = progress < 0.5 ? 1 : max(0,2-2*progress)
        return ZStack {
            Circle().fill(mark.opacity(0.32)).frame(width:30*unit,height:30*unit)
                .scaleEffect(dotScale).opacity(dotOpacity)
            wave(0,90,0.95)
            wave(0.26,84,0.6)
        }
        .frame(width:96*unit,height:96*unit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func cursor(_ point: CGPoint, pressed: Bool) -> some View {
        let scale: CGFloat = compact ? (pressed ? 0.62 : 0.8) : 1
        let p = Path { path in
            path.move(to:CGPoint(x:2,y:2))
            for (x,y) in [(2,24),(8,18),(13,26),(17,24),(12,16),(21,16)] {
                path.addLine(to:CGPoint(x:x,y:y))
            }
            path.closeSubpath()
        }
        return p.fill(Style.rgb(0x1B1C22)).overlay(p.stroke(.white,style:StrokeStyle(lineWidth:1.8,lineJoin:.round)))
            .frame(width:24,height:28).shadow(color:.black.opacity(0.3),radius:2,y:1)
            .scaleEffect(scale,anchor:.topLeading)
            .offset(x:point.x,y:point.y)
            .accessibilityHidden(true)
    }

    private func message(_ pose: GesturePose) -> some View {
        let custom = !feedback.isEmpty
        let level = inputLevel.map(CGFloat.init) ?? pose.level
        let y: CGFloat
        if pose.ring == nil && !pose.typed || custom && compact {
            // 输入框下的等待或错误提示在小窗里靠近下边缘，避开草稿的边框。（打字的字条和收音条待在同一个位置）
            let extra = (scene == .typing || scene == .rewrite) ? (361 - layout.lessonHeight) / 2 : 0
            y = compact ? 190 : layout.size.height - 42 + extra
        }
        else if compact { y = pose.point.y > 116 ? pose.point.y-58 : pose.point.y+58 }
        else if scene == .desktop { y = pose.point.y > layout.size.height-96 ? pose.point.y-49 : pose.point.y+51 }
        else if scene == .typing || scene == .rewrite {
            // 小窗的输入框上移，收音条仍留在上一条消息和输入框之间。
            y = 199 + ((361 - layout.lessonHeight) * 0.18).rounded()
        }
        else if scene == .summary { y = layout.size.height - 42 }
        else { y = 147 }
        let shown = custom ? feedback : pose.message
        let margin: CGFloat = compact ? 100 : custom ? 275 : 148
        let x = pose.ring == nil && !pose.typed || compact && custom ? layout.center.x : min(layout.size.width-margin,max(margin,pose.point.x))
        // 小窗里胶囊照比例缩小；从按下处弹出来
        let scale: CGFloat = (compact ? 0.78 : 1) * (custom ? 1 : 0.6+0.4*pose.appear)
        let caption = custom ? feedbackStyle == .caption : ["按下","松手","回车"].contains(shown)
        return Group {
            if caption {
                // 小字提示：这时真的胶囊还没出来（还没按够），或者只是告诉你该松手 / 回车了
                Text(verbatim:shown).lineLimit(1).truncationMode(.head)
                    .font(.system(size: compact ? 12 : 14,weight:.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal,13)
                    .frame(minHeight:compact ? 28 : 32)
                    .background(Style.tip,in:Capsule())
                    .frame(maxWidth:compact ? 300 : 542)
            } else if pose.typed && !custom {
                GestureNote(text:shown).scaleEffect(scale).opacity(pose.appear)
            } else if custom {
                GestureCapsule(ai:scene.ai,phase:feedbackStyle == .failure ? .failure : feedbackStyle == .processing ? .processing : .listening,
                               text:shown,prompt:inputLevel != nil && shown.hasPrefix("请说话"),level:level)
                    .frame(maxWidth:(compact ? 300 : 542)/scale)
                    .scaleEffect(scale)
            } else {
                // 示范：还没开口时是真胶囊上的那行「应用名 · 按住说话」，开口了是说的话
                let waiting = shown == "聆听中"
                GestureCapsule(ai:scene.ai,text:waiting ? "\(scene.app) · 按住说话" : shown.trimmingCharacters(in:CharacterSet(charactersIn:"「」")),
                               prompt:waiting,level:level)
                    .scaleEffect(scale).opacity(pose.appear)
            }
        }
        .position(x:x,y:y)
        .allowsHitTesting(false)
    }
}
