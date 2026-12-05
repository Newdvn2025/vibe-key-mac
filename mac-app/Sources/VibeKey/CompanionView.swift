import SwiftUI
import VibeKeyCore

enum VibeStyle {
    static let background = Color(red:0.065,green:0.08,blue:0.10)
    static let panel = Color(red:0.10,green:0.13,blue:0.15)
    static let mint = Color(red:0.72,green:0.84,blue:0.77)
    static let peach = Color(red:0.84,green:0.65,blue:0.55)
    static let ink = Color(red:0.88,green:0.92,blue:0.89)
    static let character = Color(red:0.72,green:0.84,blue:0.77)
}

/// Original pixel character, shared in silhouette and poses with the LVGL companion.
struct CompanionView: View {
    var mood: CompanionMood = .idle
    var level: Double = 0
    var compact = false
    var staticFrame = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || staticFrame)) { time in
            Canvas { context, size in
                let t = reduceMotion || staticFrame ? 0 : time.date.timeIntervalSinceReferenceDate
                draw(&context, size: size, t: t)
            }
        }
        .accessibilityLabel("小 V：" + mood.title)
        .accessibilityAddTraits(.isImage)
    }
    private func draw(_ context: inout GraphicsContext, size: CGSize, t: Double) {
        let scale=min(size.width,size.height)/64
        context.scaleBy(x:scale,y:scale)
        context.translateBy(x:(size.width/scale-64)/2,y:(size.height/scale-64)/2)
        let moving = !staticFrame && !reduceMotion
        let bob = moving ? floor(sin(t*1.8)) : 0
        context.translateBy(x:0,y:bob)
        let color=mood == .sleeping ? VibeStyle.mint.opacity(0.48) : VibeStyle.mint
        func block(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat) {
            context.fill(Path(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerRadius:1),with:.color(color))
        }
        func line(_ points:[CGPoint],width:CGFloat=2) {
            var path=Path();if let first=points.first { path.move(to:first) }
            for p in points.dropFirst() { path.addLine(to:p) }
            context.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:width,lineCap:.round,lineJoin:.round))
        }
        let blink=moving && t.truncatingRemainder(dividingBy:5.4)>5.15
        let closed=blink || mood == .sleeping
        let look:CGFloat=mood == .working && moving ? CGFloat(Int(t*1.5)%3-1) : 0
        for x:CGFloat in [29,47] {
            if mood == .done { line([.init(x:x-2,y:27),.init(x:x,y:25),.init(x:x+3,y:27)]) }
            else { block(x-2+look,closed ? 25 : 22,5,closed ? 1.8 : mood == .listening ? 6 : 5) }
        }
        var mouth=Path()
        if mood == .listening { block(36,36,4,2+CGFloat(min(1,max(0,level)))*5) }
        else {
            mouth.move(to:.init(x:32,y:mood == .concern ? 41 : 36))
            mouth.addQuadCurve(to:.init(x:44,y:mood == .concern ? 41 : 36),control:.init(x:38,y:mood == .concern ? 33 : 43))
            context.stroke(mouth,with:.color(color),style:StrokeStyle(lineWidth:2,lineCap:.round))
        }
        // One tiny waving hand; there is deliberately no full body, head frame or feet.
        let raise:CGFloat=mood == .waiting || mood == .done ? -4 : 0
        line([.init(x:23,y:39+raise),.init(x:17,y:34+raise),.init(x:14,y:35+raise),.init(x:18,y:41+raise),.init(x:14,y:43+raise),.init(x:18,y:48+raise),.init(x:25,y:49+raise)])
        if mood == .working { for i in 0..<3 { block(45+CGFloat(i)*5,11+CGFloat(moving ? (Int(t*3)+i)%2 : 0),2,2) } }
        if mood == .listening && level > 0.03 { line([.init(x:7,y:25),.init(x:5,y:28),.init(x:7,y:31)],width:1) }
    }

}

struct CompanionIconView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 150).fill(VibeStyle.background)
            CompanionView(mood:.idle,staticFrame:true).padding(75)
        }.frame(width:1024,height:1024)
    }
}
