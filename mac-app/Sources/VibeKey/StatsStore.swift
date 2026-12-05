import Foundation
import VibeKeyCore

/// 今日统计的本地持久化：~/Library/Application Support/VibeKey/stats.json，按本地日期分天。
final class StatsStore {
    private(set) var book: StatsBook
    private let url: URL
    private var saveWork: DispatchWorkItem?
    init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VibeKey", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("stats.json")
        if let data = try? Data(contentsOf: url), let restored = try? JSONDecoder().decode(StatsBook.self, from: data) {
            book = restored
        } else {
            book = StatsBook()
        }
    }
    func press(at date: Date = Date()) { book.press(at: date); scheduleSave() }
    func voice(seconds: Double, forced: Bool, at date: Date = Date()) { book.voice(seconds: seconds, forced: forced, at: date); scheduleSave() }
    func turn(_ id: String, at date: Date = Date()) { book.turn(id, at: date); scheduleSave() }
    var today: DailyStats { book.today }
    /// 退出前调用，立即落盘。
    func flush() {
        saveWork?.cancel(); saveWork = nil
        if let data = try? JSONEncoder().encode(book) { try? data.write(to: url, options: .atomic) }
    }
    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
}
