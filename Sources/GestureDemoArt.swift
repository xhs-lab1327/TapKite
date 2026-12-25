import SwiftUI

extension DS {
    /// 首次引导采用审阅稿的纸色与墨绿。指南和设置外框使用 Workspace。
    enum Lesson {
        static let paper = DS.Color.dynamic(light: 0xFFFEFA, dark: 0x121315)
        static let ink = DS.Color.dynamic(light: 0x192B25, dark: 0xF8F8F7)
        static let copy = DS.Color.dynamic(light: 0x4F6059, dark: 0xC6C7CD)
        static let muted = DS.Color.dynamic(light: 0x53675E, dark: 0xADB0B8)
        static let page = DS.Color.dynamic(light: 0x53655E, dark: 0xB4B4B9)
        static let panel = DS.Color.dynamic(light: 0xFFFEFA, dark: 0x26262C)
        static let outline = DS.Color.dynamic(light: 0x28573E, dark: 0xFFFFFF, alpha: 0.14)
        static let edge = DS.Color.dynamic(light: 0x17382B, dark: 0xFFFFFF, alpha: 0.25)
        static let mark = DS.Color.dynamic(light: 0xC47A18, dark: 0xEFB451)
        static let action = DS.Color.dynamic(light: 0x74410B, dark: 0xFFCE81)
        static let primary = DS.Color.dynamic(light: 0x135943, dark: 0xFFC16F)
        static let primaryInk = DS.Color.dynamic(light: 0xFFFFFF, dark: 0x291805)
        static let soft = DS.Color.dynamic(light: 0xEDF3EF, dark: 0x303135)
        static let green = DS.Color.dynamic(light: 0x155C48, dark: 0x94DFBA)
        static let tip = DS.Color.dynamic(light: 0x17382E, dark: 0x11121B, alpha: 0.96)
        static let menuInk = DS.Color.dynamic(light: 0x163629, dark: 0xDDDDE0)
        static let glow = DS.Color.dynamic(light: 0xBDDCCB, dark: 0x374351, alpha: 0.33)
        static let badge = DS.Color.dynamic(light: 0xC6D9CB, dark: 0x202025)
        static let heading = SwiftUI.Font.system(size: 28, weight: .semibold)

        static func rgb(_ n: Int) -> SwiftUI.Color {
            SwiftUI.Color(.sRGB, red: Double((n >> 16) & 255)/255, green: Double((n >> 8) & 255)/255, blue: Double(n & 255)/255)
        }
    }
}

/// 与审阅稿同一 800×400 坐标系的山峦、倒影和飞鸟，保持地平线与舞台相对位置。
struct GestureLandscape: View {
    enum Tone { case mist, sage, graphite }
    let tone: Tone

    private var colors: [Color] {
        let hex: [Int]
        switch tone {
        case .mist: hex = [0x788CAD,0xA6BAD7,0xE9E1D9,0xA9BCD2,0x8A9FBC,0x617DA6,0x485D87]
        case .sage: hex = [0x638C83,0xAEC7BA,0xFAF0D5,0x93B4AA,0x638D82,0x49756A,0x355B55]
        case .graphite: hex = [0x272732,0x494555,0xB59689,0x766770,0x544956,0x343142,0x232333]
        }
        return hex.map(DS.Lesson.rgb)
    }

    var body: some View {
        let c = colors
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width/800, y: size.height/400)
            let sky = Gradient(stops: [.init(color:c[0],location:0), .init(color:c[1],location:0.4),
                                       .init(color:c[2],location:0.66), .init(color:c[4],location:1)])
            ctx.fill(Path(CGRect(x: 0, y: 0, width: 800, height: 400)), with: .linearGradient(sky, startPoint: .zero, endPoint: CGPoint(x: 0,y: 400)))
            let sun = CGPoint(x: 672, y: 139)
            ctx.opacity = tone == .graphite ? 0.22 : 0.82
            ctx.fill(Path(ellipseIn: CGRect(x: 525, y: -8, width: 294, height: 294)),
                     with: .radialGradient(Gradient(colors: [DS.Lesson.rgb(0xFFF6B8).opacity(0.7), DS.Lesson.rgb(0xFFF9D6).opacity(0)]),
                                           center: sun, startRadius: 0, endRadius: 147))
            ctx.fill(Path(ellipseIn: CGRect(x: 651, y: 118, width: 42, height: 42)), with: .color(DS.Lesson.rgb(0xFFF8D5)))
            ctx.opacity = 1
            var p = Path()
            func move(_ x: CGFloat,_ y: CGFloat) { p.move(to: CGPoint(x:x,y:y)) }
            func line(_ x: CGFloat,_ y: CGFloat) { p.addLine(to: CGPoint(x:x,y:y)) }
            func q(_ cx: CGFloat,_ cy: CGFloat,_ x: CGFloat,_ y: CGFloat) {
                p.addQuadCurve(to: CGPoint(x:x,y:y), control: CGPoint(x:cx,y:cy))
            }
            move(0,199); q(128,229,182,196); q(236,163,279,188); line(348,230); q(415,218,485,186)
            q(555,154,591,211); q(636,220,666,205); q(696,190,800,163); line(800,266); line(0,266)
            ctx.fill(p, with: .color(c[3]))
            p = Path()
            move(0,138); q(69,155,108,181); q(147,207,239,209); q(293,193,353,228); line(444,267); line(0,267)
            move(800,171); q(748,174,720,193); q(692,212,647,225); line(533,266); line(800,266)
            ctx.fill(p, with: .color(c[4]))
            p = Path()
            move(0,198); q(48,177,114,219); q(150,240,241,252); line(315,279); line(0,279)
            move(800,203); q(742,234,691,239); q(640,244,564,277); line(515,281); line(800,281)
            ctx.fill(p, with: .color(c[5]))
            p = Path()
            move(0,217); q(52,216,111,256); q(170,296,265,306); q(318,314,428,360); line(542,400); line(0,400)
            move(800,238); q(736,248,695,278); q(654,308,571,317); q(462,327,325,400); line(800,400)
            ctx.fill(p, with: .linearGradient(Gradient(colors: [c[4],c[6]]), startPoint: CGPoint(x: 0,y: 217), endPoint: CGPoint(x: 13,y: 445)))
            p = Path()
            move(0,278); q(92,301,152,350); q(185,380,298,400); line(0,400)
            move(800,287); q(759,302,723,333); q(687,364,557,400); line(800,400)
            ctx.fill(p, with: .color(c[6]))
            p = Path()
            move(318,279); line(494,279); move(428,287); line(529,287); move(347,304); line(494,304)
            move(454,318); line(506,318); move(348,293); line(378,293)
            ctx.stroke(p, with: .color(DS.Lesson.rgb(0xFFF7D9).opacity(0.5)), lineWidth: 2)
            p = Path()
            move(102,127); q(110,126,114,133); q(118,125,126,125)
            move(136,112); q(142,112,145,117); q(147,111,153,111)
            ctx.stroke(p, with: .color(c[5]), lineWidth: 2.2)
        }
        .accessibilityHidden(true)
    }
}

struct OnboardingSpectrum: View {
    @Environment(\.colorScheme) private var scheme
    var active: Bool

    var body: some View {
        let colors = (scheme == .dark
                      ? [0xFFA755,0xED7FA5,0xAF76FD,0x9781E8,0x6A9CFF]
                      : [0xC68220,0xBD8A45,0x87AF7F,0x4E9E79,0x2B8666]).map(DS.Lesson.rgb)
        Canvas { ctx,size in
            let ribbon = GraphicsContext.Shading.linearGradient(Gradient(colors:colors),
                startPoint:.zero,endPoint:CGPoint(x:1060,y:0))
            ctx.scaleBy(x:size.width/1060,y:size.height/236)
            for i in 0..<17 {
                let y = CGFloat(i*6)
                var p = Path()
                p.move(to:CGPoint(x:-20,y:127+y/3))
                p.addQuadCurve(to:CGPoint(x:91,y:123-y*0.6),control:CGPoint(x:38,y:82+y*0.7))
                p.addQuadCurve(to:CGPoint(x:207,y:63+y),control:CGPoint(x:144,y:164-y*1.9))
                p.addLine(to:CGPoint(x:853,y:138-y))
                p.addQuadCurve(to:CGPoint(x:983,y:132-y*0.55),control:CGPoint(x:926,y:22+y*1.9))
                p.addQuadCurve(to:CGPoint(x:1080,y:99+y*0.6),control:CGPoint(x:1040,y:242-y*3))
                ctx.opacity = (0.42-Double(i)*0.018)*(active ? 0.64 : 0.27)
                ctx.stroke(p,with:ribbon,lineWidth:1.1)
            }
        }
        .frame(height: 236)
        .accessibilityHidden(true)
    }
}
