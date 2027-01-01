import Foundation

public enum CrashCategory: String, Codable, Equatable {
    case missingLibrary = "missingLibrary"
    case missingSymbol = "missingSymbol"
    case amfiCodesign = "amfiCodesign"
    case swiftRuntime = "swiftRuntime"
    case encoreQueueNote = "encoreQueueNote"
    case watchdogTimeout = "watchdogTimeout"
    case jetsamMemory = "jetsamMemory"
    case unknown = "unknown"

    public var chineseName: String {
        switch self {
        case .missingLibrary: return "动态库缺失"
        case .missingSymbol: return "符号缺失/插件不兼容"
        case .amfiCodesign: return "代码签名或 AMFI 拦截"
        case .swiftRuntime: return "Swift 运行时不兼容"
        case .encoreQueueNote: return "Encore 队列异常"
        case .watchdogTimeout: return "看门狗超时"
        case .jetsamMemory: return "内存占用过高被 Jetsam 终止"
        case .unknown: return "未知崩溃"
        }
    }
}

public enum RepairAction: Codable, Equatable {
    case switchToHybrid
    case enableStrongerRPath
    case stripProblemPlugin(pluginHint: String)
    case cleanResignRetry
    case rollbackBaseline
    case switchEngineVersion
    case openJailbreakNote

    public var buttonTitle: String {
        switch self {
        case .switchToHybrid:
            return "切换混合模式并补兼容层"
        case .enableStrongerRPath:
            return "启用更强 rpath 修复"
        case .stripProblemPlugin(let hint):
            return hint.isEmpty ? "移除问题插件" : "移除问题插件：\(hint)"
        case .cleanResignRetry:
            return "清理旧签名并重新签名"
        case .rollbackBaseline:
            return "回退到稳定基线计划"
        case .switchEngineVersion:
            return "切换兼容引擎版本"
        case .openJailbreakNote:
            return "查看越狱依赖说明"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case pluginHint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        let hint = try c.decodeIfPresent(String.self, forKey: .pluginHint) ?? ""
        switch type {
        case "switchToHybrid": self = .switchToHybrid
        case "enableStrongerRPath": self = .enableStrongerRPath
        case "stripProblemPlugin": self = .stripProblemPlugin(pluginHint: hint)
        case "cleanResignRetry": self = .cleanResignRetry
        case "rollbackBaseline": self = .rollbackBaseline
        case "switchEngineVersion": self = .switchEngineVersion
        case "openJailbreakNote": self = .openJailbreakNote
        default: self = .rollbackBaseline
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .switchToHybrid: try c.encode("switchToHybrid", forKey: .type)
        case .enableStrongerRPath: try c.encode("enableStrongerRPath", forKey: .type)
        case .stripProblemPlugin(let hint):
            try c.encode("stripProblemPlugin", forKey: .type)
            try c.encode(hint, forKey: .pluginHint)
        case .cleanResignRetry: try c.encode("cleanResignRetry", forKey: .type)
        case .rollbackBaseline: try c.encode("rollbackBaseline", forKey: .type)
        case .switchEngineVersion: try c.encode("switchEngineVersion", forKey: .type)
        case .openJailbreakNote: try c.encode("openJailbreakNote", forKey: .type)
        }
    }
}

public struct CrashDiagnosis: Codable, Equatable {
    public var category: CrashCategory
    public var summaryZH: String
    public var detailZH: String
    public var matchedLibraryOrSymbol: String?
    public var suggestedRepair: RepairAction
    public var evidence: [String]
    public var terminationNamespace: String?
    public var exceptionType: String?

    public init(
        category: CrashCategory,
        summaryZH: String,
        detailZH: String,
        matchedLibraryOrSymbol: String? = nil,
        suggestedRepair: RepairAction,
        evidence: [String] = [],
        terminationNamespace: String? = nil,
        exceptionType: String? = nil
    ) {
        self.category = category
        self.summaryZH = summaryZH
        self.detailZH = detailZH
        self.matchedLibraryOrSymbol = matchedLibraryOrSymbol
        self.suggestedRepair = suggestedRepair
        self.evidence = evidence
        self.terminationNamespace = terminationNamespace
        self.exceptionType = exceptionType
    }
}

public enum DiagnosticRedactor {
    private static let patterns: [(String, String)] = [
        // /Users/<name>（保留 /Users 前缀，便于确认是用户目录）
        (#"/Users/[^/\s]+"#, "/Users/<USER>"),
        // 应用沙盒容器：同时兼容 UUID 与旧版路径
        (#"/(?:private/)?var/mobile/Containers/Data/Application/[0-9A-Fa-f-]{8,}"#, "/<APP_CONTAINER>"),
        (#"/(?:private/)?var/mobile/Containers/Bundle/Application/[0-9A-Fa-f-]{8,}"#, "/<BUNDLE_CONTAINER>"),
        // 邮箱
        (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "<EMAIL>"),
        // UUID
        (#"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b"#, "<UUID>"),
        // 手机号（中国大陆 11 位）
        (#"(?<!\d)1[3-9]\d{9}(?!\d)"#, "<PHONE>"),
        // IPv4
        (#"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, "<IP_ADDRESS>"),
        // 长 hex/base64 令牌（>=20 字符）
        (#"(?<![A-Za-z0-9+/=])[A-Za-z0-9+/=_-]{20,}(?![A-Za-z0-9+/=])"#, "<LONG_TOKEN>")
    ]

    public static func redact(_ text: String) -> String {
        var result = text
        for (pattern, replacement) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: replacement)
        }
        return result
    }

    public static func makeRedactedReport(originalText: String, diagnosis: CrashDiagnosis? = nil) -> String {
        var lines: [String] = []
        lines.append("# WhaleCompat 崩溃诊断脱敏报告")
        lines.append("生成时间：\(ISO8601DateFormatter().string(from: Date()))")
        lines.append("")
        if let d = diagnosis {
            lines.append("## 结论")
            lines.append("- 类别：\(d.category.chineseName) (\(d.category.rawValue))")
            lines.append("- 摘要：\(d.summaryZH)")
            lines.append("- 建议修复：\(d.suggestedRepair.buttonTitle)")
            if let matched = d.matchedLibraryOrSymbol {
                lines.append("- 匹配项：\(matched)")
            }
            if !d.evidence.isEmpty {
                lines.append("")
                lines.append("## 关键证据")
                for item in d.evidence.prefix(20) {
                    lines.append("- \(redact(item))")
                }
            }
        }
        lines.append("")
        lines.append("## 脱敏原始日志")
        lines.append(redact(originalText))
        return lines.joined(separator: "\n")
    }

    @discardableResult
    public static func writeRedactedFiles(sourceURL: URL, outputDirectory: URL, diagnosis: CrashDiagnosis? = nil) throws -> [URL] {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let raw = try String(contentsOf: sourceURL, encoding: .utf8)
        let report = makeRedactedReport(originalText: raw, diagnosis: diagnosis)

        let base = sourceURL.deletingPathExtension().lastPathComponent
        let textURL = outputDirectory.appendingPathComponent("\(base).redacted.txt")
        try AtomicFileWriter.write(Data(report.utf8), to: textURL)

        var urls = [textURL]
        if let diagnosis {
            let diagURL = outputDirectory.appendingPathComponent("\(base).diagnosis.json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try AtomicFileWriter.write(try encoder.encode(diagnosis), to: diagURL)
            urls.append(diagURL)
        }
        return urls
    }
}

public enum CrashIPSAnalyzer {
    public static func analyze(fileURL: URL) -> CrashDiagnosis {
        do {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            return analyze(text: text)
        } catch {
            return CrashDiagnosis(
                category: .unknown,
                summaryZH: "无法读取崩溃文件",
                detailZH: "文件读取失败：\(error.localizedDescription)。请确认文件未被系统回收或已正确导出。",
                suggestedRepair: .openJailbreakNote,
                evidence: [error.localizedDescription]
            )
        }
    }

    public static func analyze(text: String) -> CrashDiagnosis {
        let raw = text
        let lower = raw.lowercased()
        var body: [String: Any] = [:]

        if let firstNewline = raw.firstIndex(of: "\n") {
            let firstLine = String(raw[..<firstNewline])
            if let data = firstLine.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] != nil {
                let rest = String(raw[raw.index(after: firstNewline)...])
                if let restData = rest.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: restData) as? [String: Any] {
                    body = obj
                }
            } else if let data = raw.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                body = obj
            }
        } else if let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            body = obj
        }

        let termination = body["termination"] as? [String: Any]
        let exception = body["exception"] as? [String: Any]
        let namespace = stringValue(termination?["namespace"]) ??
            stringValue(body["terminationNamespace"])
        let reasons = arrayString(termination?["reasons"])
        let exceptionType = stringValue(exception?["type"])
        let exceptionSubtype = stringValue(exception?["subtype"])
        let signal = stringValue(exception?["signal"])
        let faultingIndex = intValue(body["faultingThread"])

        var evidence: [String] = []
        if let namespace { evidence.append("termination.namespace=\(namespace)") }
        if !reasons.isEmpty { evidence.append("termination.reasons=\(reasons.joined(separator: "; "))") }
        if let exceptionType { evidence.append("exception.type=\(exceptionType)\(exceptionSubtype.map { " (\($0))" } ?? "")") }
        if let signal { evidence.append("exception.signal=\(signal)") }

        let images = (body["usedImages"] as? [[String: Any]]) ?? []
        let threads = (body["threads"] as? [[String: Any]]) ?? []
        let faultThread = faultingIndex.flatMap { index in
            index >= 0 && index < threads.count ? threads[index] : nil
        }
        if let faultThread {
            if let queue = stringValue(faultThread["queue"]) ?? stringValue(faultThread["dispatch_queue_label"]) {
                evidence.append("faulting queue=\(queue)")
            }
            if let frames = faultThread["frames"] as? [[String: Any]] {
                for frame in frames.prefix(8) {
                    let imageIndex = intValue(frame["imageIndex"]) ?? -1
                    let imageName = imageIndex >= 0 && imageIndex < images.count
                        ? (stringValue(images[imageIndex]["name"]) ?? stringValue(images[imageIndex]["path"]) ?? "")
                        : ""
                    let symbol = stringValue(frame["symbol"]) ?? ""
                    let offset = intValue(frame["imageOffset"]).map { "+\($0)" } ?? ""
                    if !imageName.isEmpty || !symbol.isEmpty {
                        evidence.append("\(imageName)\(offset) \(symbol)")
                    }
                }
            }
        }

        let libraryMatch = firstMatch(pattern: #"Library not loaded:\s*([^\s\r\n]+)"#, in: raw)
        let symbolMatch = firstMatch(pattern: #"Symbol not found:\s*([^\s\r\n]+)"#, in: raw)
        let missingMatch = firstMatch(pattern: #"([^\s\r\n]*\.dylib|[^\s\r\n]*\.framework[^\s\r\n]*)?\s*could not be found"#, in: raw)
        let queueText = threads.compactMap {
            stringValue($0["queue"]) ?? stringValue($0["dispatch_queue_label"])
        }.joined(separator: "\n")
        let encoreQueue = queueText.lowercased().contains("encore") || lower.contains("encore:")

        if let library = libraryMatch ?? missingMatch {
            let isSwift = library.lowercased().contains("swift") || lower.contains("libswift")
            return CrashDiagnosis(
                category: .missingLibrary,
                summaryZH: isSwift ? "缺少 Swift 运行时动态库" : "启动时缺少动态库",
                detailZH: "系统或注入链路无法加载 \(library)。若它是 Swift 运行时库，单纯补 rpath 可能不够，应使用 Encore/混合模式携带兼容运行时；若是第三方插件依赖，应移除或更换该插件。",
                matchedLibraryOrSymbol: library,
                suggestedRepair: isSwift ? .switchToHybrid : .enableStrongerRPath,
                evidence: evidence + ["matched library: \(library)"],
                terminationNamespace: namespace,
                exceptionType: exceptionType
            )
        }

        if let symbol = symbolMatch {
            return CrashDiagnosis(
                category: .missingSymbol,
                summaryZH: "插件引用了不存在的符号",
                detailZH: "动态链接器报告 Symbol not found: \(symbol)。这通常表示插件版本、目标系统 SDK 或 Hook 方法签名与当前 App/系统不匹配；优先禁用/移除对应问题插件，再重试。",
                matchedLibraryOrSymbol: symbol,
                suggestedRepair: .stripProblemPlugin(pluginHint: symbol),
                evidence: evidence + ["matched symbol: \(symbol)"],
                terminationNamespace: namespace,
                exceptionType: exceptionType
            )
        }

        if namespace?.uppercased().contains("CODESIGN") == true ||
            lower.contains("amfi") || lower.contains("code signature") ||
            lower.contains("code signing") || lower.contains("invalid signature") ||
            lower.contains("codesigning") {
            return CrashDiagnosis(
                category: .amfiCodesign,
                summaryZH: "AMFI/代码签名校验失败",
                detailZH: "进程在签名、entitlements 或描述文件校验阶段被系统终止。建议清理旧 _CodeSignature、SC_Info、mobileprovision 后按“先内后外”顺序重新签名；若使用了开发者模式限制，应按 RootBridge 提示处理。",
                matchedLibraryOrSymbol: namespace,
                suggestedRepair: .cleanResignRetry,
                evidence: evidence,
                terminationNamespace: namespace,
                exceptionType: exceptionType
            )
        }

        if lower.contains("fatal error") || lower.contains("swift_") || exceptionType?.lowercased().contains("swift") == true {
            return CrashDiagnosis(
                category: .swiftRuntime,
                summaryZH: "Swift 运行时或强制解包崩溃",
                detailZH: "日志包含 Swift fatal error 或 swift_ 运行时符号。若发生在新系统 API 调用路径，版本模拟不能替代真实框架；建议切换 Encore/混合模式，并保留自包含 Swift 兼容垫片。",
                matchedLibraryOrSymbol: firstMatch(pattern: #"Fatal error:\s*([^\n\r]+)"#, in: raw),
                suggestedRepair: .switchToHybrid,
                evidence: evidence,
                terminationNamespace: namespace,
                exceptionType: exceptionType
            )
        }

        if encoreQueue {
            return CrashDiagnosis(
                category: .encoreQueueNote,
                summaryZH: "Encore 兼容队列出现异常",
                detailZH: "崩溃线程队列或日志中包含 encore 标记。可能是 Encore-Lite 版本与宿主 iOS、引擎资源布局或注入顺序不匹配；建议切换经过验证的引擎版本，或回退到不依赖 Encore 的轻量直注计划。",
                matchedLibraryOrSymbol: "encore",
                suggestedRepair: .switchEngineVersion,
                evidence: evidence + ["encore queue/log detected"],
                terminationNamespace: namespace,
                exceptionType: exceptionType
            )
        }

        if namespace?.uppercased().contains("WATCHDOG") == true ||
            lower.contains("watchdog") || lower.contains("0x8badf00d") {
            return CrashDiagnosis(
                category: .watchdogTimeout,
                summaryZH: "看门狗超时：主线程启动过慢或被阻塞",
                detailZH: "系统在限定时间内未完成启动。过多插件、同步网络/文件初始化或 Encore 补丁失败都可能造成超时；建议减少自动插件数量、调整注入顺序并回退稳定基线。",
                suggestedRepair: .rollbackBaseline,
                evidence: evidence,
                terminationNamespace: namespace,
                exceptionType: exceptionType
            )
        }

        if namespace?.uppercased().contains("JETSAM") == true ||
            lower.contains("jetsam") || lower.contains("high memory") {
            return CrashDiagnosis(
                category: .jetsamMemory,
                summaryZH: "内存压力导致 Jetsam 终止",
                detailZH: "App 或注入插件占用内存过高。建议移除不必要的第三方插件、降低并发处理，并使用回退链中的精简计划重试。",
                suggestedRepair: .rollbackBaseline,
                evidence: evidence,
                terminationNamespace: namespace,
                exceptionType: exceptionType
            )
        }

        return CrashDiagnosis(
            category: .unknown,
            summaryZH: "未能自动归类的崩溃",
            detailZH: "已提取 termination/exception/线程帧信息，但未命中已知规则。建议先回退到最近成功的兼容计划；若日志包含越狱 Hook 框架依赖，再查看越狱依赖说明。",
            matchedLibraryOrSymbol: nil,
            suggestedRepair: .rollbackBaseline,
            evidence: evidence,
            terminationNamespace: namespace,
            exceptionType: exceptionType
        )
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let i = value as? Int { return i }
        return nil
    }

    private static func arrayString(_ value: Any?) -> [String] {
        guard let array = value as? [Any] else { return [] }
        return array.compactMap { stringValue($0) }
    }

    private static func firstMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        let value = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
