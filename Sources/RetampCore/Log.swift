import Foundation

/// Журнал в файл: строка на событие, при 5 МБ старый файл становится retamp.log.1.
public final class Log: @unchecked Sendable {
    private let url: URL
    private var handle: FileHandle?
    private let lock = NSLock()
    private let df: DateFormatter
    public var echo = false

    public init(url: URL) {
        self.url = url
        df = DateFormatter()
        df.locale = Locale(identifier: "ru_RU")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    }

    public func write(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        let text = "\(df.string(from: Date()))  \(line)\n"
        if echo { FileHandle.standardError.write(Data(text.utf8)) }
        if handle == nil {
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            handle = try? FileHandle(forWritingTo: url)
            _ = try? handle?.seekToEnd()
        }
        try? handle?.write(contentsOf: Data(text.utf8))
        if let size = try? handle?.offset(), size > 5_000_000 {
            try? handle?.close(); handle = nil
            let old = url.appendingPathExtension("1")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
    }

    /// Последние строки — для окна; читаются с диска только когда их показывают.
    public func tail(_ n: Int) -> [String] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        let start = end > 64_000 ? end - 64_000 : 0
        try? h.seek(toOffset: start)
        let data = (try? h.readToEnd()) ?? Data()
        return Array(String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(n).map(String.init))
    }
}
