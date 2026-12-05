import SwiftUI

/// Schematic based on FoloToy's six-view hardware reference. Screen faces the user.
/// Hotspots select configuration only; they never send a device or keyboard event.
struct DeviceControlsView: View {
    @Binding var selected: String
    var connected: Bool
    private let accent = Color(red: 0.49, green: 0.88, blue: 0.66)
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: 310, height: 290)
            RoundedRectangle(cornerRadius: 24)
                .fill(LinearGradient(colors: [Color(white: 0.23), Color(white: 0.10)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.white.opacity(0.35), lineWidth: 2))
                .frame(width: 158, height: 264).offset(x: 76, y: 6)
            Capsule().fill(Color.black.opacity(0.8)).frame(width: 51, height: 10).offset(x: 130, y: 18)
            VStack(alignment: .leading, spacing: 10) {
                HStack { Circle().fill(connected ? accent : .gray).frame(width: 5, height: 5); Text(connected ? "已连接" : "未连接").font(.system(size: 9)); Spacer() }
                CompanionView(mood:connected ? .idle : .sleeping,compact:true).frame(width:42,height:48)
                Spacer()
                Text("小 V 在这里").font(.system(size:9)).foregroundStyle(accent)
                Text("按住录音键说话").font(.system(size: 8))
            }.padding(12).frame(width: 109, height: 168)
                .background(Color(red: 0.025, green: 0.075, blue: 0.08), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(accent.opacity(0.2)))
                .offset(x: 92, y: 42)
            Image(systemName: "speaker.wave.2.fill").font(.system(size: 19)).foregroundStyle(Color.white.opacity(0.22)).offset(x: 195, y: 229)
            Text("正面朝向你").font(.system(size: 10)).foregroundStyle(.secondary).offset(x: 120, y: 278)
            hotspot("power", symbol: "power", label: "电源", x: 21, y: 64, left: true)
            hotspot("buttonUp", symbol: "chevron.up", label: "① 上键", x: 224, y: 64)
            hotspot("buttonDown", symbol: "chevron.down", label: "② 下键", x: 224, y: 109)
            hotspot("buttonVoice", symbol: "mic.fill", label: "③ 录音", x: 224, y: 154)
        }.frame(width: 310, height: 290)
    }
    private func hotspot(_ key: String, symbol: String, label: String, x: CGFloat, y: CGFloat, left: Bool = false) -> some View {
        Button { selected = key } label: {
            HStack(spacing: 7) {
                if left { Text(label).font(.system(size: 11)) }
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                    .frame(width: 20, height: 31)
                    .background(selected == key ? accent : Color(white: 0.27), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected == key ? accent : Color.white.opacity(0.45)))
                    .foregroundStyle(selected == key ? Color.black : Color.white)
                if !left { Text(label).font(.system(size: 11)) }
            }.foregroundStyle(selected == key ? accent : Color.secondary)
        }.buttonStyle(.plain).accessibilityLabel(label + "，查看功能").offset(x: x, y: y)
    }
}
