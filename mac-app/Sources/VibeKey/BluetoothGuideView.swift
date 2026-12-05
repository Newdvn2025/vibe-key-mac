import SwiftUI

/// Shared instructions remain visible even while USB is connected.
struct BluetoothGuideView: View {
    var body: some View {
        HStack(spacing:16) {
            Label("开机",systemImage:"power")
            Image(systemName:"chevron.right").foregroundStyle(.secondary)
            Label("寻找",systemImage:"dot.radiowaves.left.and.right")
            Image(systemName:"chevron.right").foregroundStyle(.secondary)
            Label("连接",systemImage:"link")
        }.font(.system(size:12)).foregroundStyle(VibeStyle.mint)
    }
}
