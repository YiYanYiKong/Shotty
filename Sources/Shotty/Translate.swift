import AppKit
import NaturalLanguage
import SwiftUI
import Translation

// MARK: - 翻译（系统 Translation 框架，离线；macOS 15+）

/// 可选的目标语言；「自动」= 原文主要是中文就译成英文，否则译成简体中文
enum TranslateTarget: String, CaseIterable {
    case auto, zhHans = "zh-Hans", en, ja, ko, zhHant = "zh-Hant"

    var title: String {
        switch self {
        case .auto: "自动"
        case .zhHans: "简体中文"
        case .en: "English"
        case .ja: "日本語"
        case .ko: "한국어"
        case .zhHant: "繁體中文"
        }
    }

    static var saved: TranslateTarget {
        get { TranslateTarget(rawValue: UserDefaults.standard.string(forKey: "ocr.target") ?? "") ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "ocr.target") }
    }

    /// 实际要译成的语言（BCP-47）
    func resolved(source: NLLanguage?) -> String {
        guard self == .auto else { return rawValue }
        return [.simplifiedChinese, .traditionalChinese].contains(source) ? "en" : "zh-Hans"
    }

    static func name(of id: String) -> String {
        TranslateTarget(rawValue: id)?.title ?? id
    }
}

enum TranslateError: Error {
    case unavailable          // 系统低于 macOS 15
    case sameLanguage
    case failed(String)

    var message: String {
        switch self {
        case .unavailable: "翻译需要 macOS 15 或更新版本"
        case .sameLanguage: "原文已经是目标语言，换一个目标语言试试"
        case .failed(let s): s
        }
    }
}

/// 把 SwiftUI 的 translationTask 包成普通回调：挂一个看不见的 SwiftUI 视图在窗口里，
/// 语言包没下载时系统会弹自己的下载提示（附在这个窗口上），下载完再翻译。
@MainActor
final class TranslatorHost {
    let view: NSView
    private let impl: AnyObject?

    init() {
        if #available(macOS 15.0, *) {
            let b = TranslationBridge()
            impl = b
            view = NSHostingView(rootView: TranslationHostView(bridge: b))
        } else {
            impl = nil
            view = NSView()
        }
    }

    static var isAvailable: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    /// 逐行翻译（保留换行和空行），完成后在主线程回调
    func translate(_ text: String, source: NLLanguage?, target: String,
                   completion: @escaping (Result<String, TranslateError>) -> Void) {
        guard #available(macOS 15.0, *), let b = impl as? TranslationBridge else {
            completion(.failure(.unavailable)); return
        }
        let src = source.map { Self.localeID($0) }
        if let src, src == target { completion(.failure(.sameLanguage)); return }
        b.run(source: src.map { Locale.Language(identifier: $0) }, target: Locale.Language(identifier: target),
              text: text, completion: completion)
    }

    func cancel() {
        if #available(macOS 15.0, *) { (impl as? TranslationBridge)?.cancel() }
    }

    private static func localeID(_ l: NLLanguage) -> String {
        switch l {
        case .simplifiedChinese: "zh-Hans"
        case .traditionalChinese: "zh-Hant"
        default: l.rawValue
        }
    }
}

@available(macOS 15.0, *)
@MainActor
private final class TranslationBridge: ObservableObject {
    @Published var config: TranslationSession.Configuration?
    private var job: (text: String, completion: (Result<String, TranslateError>) -> Void)?
    private var generation = 0

    func run(source: Locale.Language?, target: Locale.Language, text: String,
             completion: @escaping (Result<String, TranslateError>) -> Void) {
        generation += 1
        job = (text, completion)
        // 配置变了 SwiftUI 会重新跑 translationTask；配置没变就 invalidate 触发重跑
        if var c = config, c.source == source, c.target == target {
            c.invalidate()
            config = c
        } else {
            config = TranslationSession.Configuration(source: source, target: target)
        }
    }

    func cancel() {
        generation += 1
        job = nil
    }

    func perform(_ session: TranslationSession) async {
        guard let job else { return }
        self.job = nil
        let gen = generation
        let lines = job.text.components(separatedBy: "\n")
        var requests: [TranslationSession.Request] = []
        for (i, l) in lines.enumerated() where !l.trimmingCharacters(in: .whitespaces).isEmpty {
            requests.append(.init(sourceText: l, clientIdentifier: String(i)))
        }
        let result: Result<String, TranslateError>
        if requests.isEmpty {
            result = .success(job.text)
        } else {
            do {
                let responses = try await session.translations(from: requests)
                var out = lines
                for r in responses {
                    if let id = r.clientIdentifier, let i = Int(id) { out[i] = r.targetText }
                }
                result = .success(out.joined(separator: "\n"))
            } catch {
                result = .failure(.failed(Self.describe(error)))
            }
        }
        guard gen == generation else { return }   // 期间又发起了新的翻译或取消了
        job.completion(result)
    }

    private static func describe(_ e: Error) -> String {
        if TranslationError.unsupportedLanguagePairing ~= e || TranslationError.unsupportedSourceLanguage ~= e
            || TranslationError.unsupportedTargetLanguage ~= e {
            return "系统翻译不支持这对语言"
        }
        if TranslationError.unableToIdentifyLanguage ~= e { return "认不出原文是什么语言" }
        if #available(macOS 26.0, *), TranslationError.notInstalled ~= e || TranslationError.alreadyCancelled ~= e {
            return "语言包没下载：可在 系统设置 → 通用 → 语言与地区 → 翻译语言 里下载"
        }
        if e is CancellationError { return "已取消（语言包没下载）" }
        return "翻译失败：\(e.localizedDescription)"
    }
}

@available(macOS 15.0, *)
private struct TranslationHostView: View {
    @ObservedObject var bridge: TranslationBridge
    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(bridge.config) { session in
                await bridge.perform(session)
            }
    }
}
