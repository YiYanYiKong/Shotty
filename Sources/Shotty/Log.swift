import Foundation

/// 运行日志：~/Library/Logs/Shotty.log，排查「偶尔没弹缩略图」这类复现不了的问题。
/// 超过 512 KB 时只保留后一半。不记截图内容，只记事件、文件名和位置。
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Shotty.log")
    private static let queue = DispatchQueue(label: "shotty.log")
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// 自检不写真实日志
    private static let enabled = !CommandLine.arguments.contains { $0.hasPrefix("--selftest") }

    static func write(_ msg: String) {
        guard enabled else { return }
        let line = "\(fmt.string(from: Date()))  \(msg)\n"
        queue.async {
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 512 * 1024,
               let data = try? Data(contentsOf: url) {
                try? data.suffix(size / 2).write(to: url)
            }
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            h.seekToEndOfFile()
            h.write(line.data(using: .utf8)!)
            try? h.close()
        }
    }
}
