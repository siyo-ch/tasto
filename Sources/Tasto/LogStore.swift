import Foundation
import AppKit
import os.log

enum LogCategory: String {
    case system = "SYS"
    case hid = "HID"
    case hotkey = "KEY"
}

struct LogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let category: LogCategory
    let message: String

    private static let formatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    var formattedLine: String {
        "[\(Self.formatter.string(from: timestamp))] [\(category.rawValue)] \(message)"
    }
}

@MainActor
final class LogStore: ObservableObject {
    @Published private(set) var entries: [LogEntry] = []
    private let maxEntries = 500
    private let osLog = Logger(subsystem: "com.tasto.app", category: "Tasto")

    func log(_ category: LogCategory, _ message: String) {
        let entry = LogEntry(timestamp: Date(), category: category, message: message)
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        let isHighFrequencyPacket = category == .hid && (
            message.contains("] TX PSM ")
                || message.contains("] RX PSM ")
                || message.contains("] Write OK PSM ")
        )
        if isHighFrequencyPacket {
            osLog.info("\(entry.formattedLine, privacy: .public)")
        } else {
            osLog.notice("\(entry.formattedLine, privacy: .public)")
        }
    }

    nonisolated func logAsync(_ category: LogCategory, _ message: String) {
        Task { @MainActor [weak self] in
            self?.log(category, message)
        }
    }

    func clear() {
        entries.removeAll()
    }

    func copyAllToPasteboard() {
        let text = entries.map(\.formattedLine).joined(separator: "\n")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
