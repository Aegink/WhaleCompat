import Foundation

public enum TaskState: String, Codable, CaseIterable, Equatable, Sendable {
    case idle = "IDLE"
    case imported = "IMPORTED"
    case preflight = "PREFLIGHT"
    case planReady = "PLAN_READY"
    case queued = "QUEUED"
    case unpack = "UNPACK"
    case encorePatch = "ENCORE_PATCH"
    case pluginInject = "PLUGIN_INJECT"
    case minosSync = "MINOS_SYNC"
    case cleanOldSig = "CLEAN_OLD_SIG"
    case sign = "SIGN"
    case verifySig = "VERIFY_SIG"
    case package = "PACKAGE"
    case packageReady = "PACKAGE_READY"
    case installing = "INSTALLING"
    case verifyingInstall = "VERIFYING_INSTALL"
    case succeeded = "SUCCEEDED"
    case cancelling = "CANCELLING"
    case cancelled = "CANCELLED"
    case failed = "FAILED"
    case interrupted = "INTERRUPTED"

    public var isTerminal: Bool {
        self == .succeeded || self == .cancelled || self == .failed
    }

    public var isRunning: Bool {
        switch self {
        case .queued, .unpack, .encorePatch, .pluginInject, .minosSync,
             .cleanOldSig, .sign, .verifySig, .package, .packageReady,
             .installing, .verifyingInstall, .cancelling:
            return true
        default:
            return false
        }
    }
}

public struct PersistedTaskState: Codable, Equatable {
    public var taskId: String
    public var state: TaskState
    public var stageHistory: [String]
    public var updatedAt: Date
    public var workDir: String
    public var inputIPA: String
    public var outputIPA: String
    public var planJSON: String?
    public var errorCode: Int?
    public var errorMessage: String?
    public var retryCount: Int

    public init(
        taskId: String = UUID().uuidString,
        state: TaskState = .idle,
        stageHistory: [String] = [],
        updatedAt: Date = Date(),
        workDir: String = "",
        inputIPA: String = "",
        outputIPA: String = "",
        planJSON: String? = nil,
        errorCode: Int? = nil,
        errorMessage: String? = nil,
        retryCount: Int = 0
    ) {
        self.taskId = taskId
        self.state = state
        self.stageHistory = stageHistory
        self.updatedAt = updatedAt
        self.workDir = workDir
        self.inputIPA = inputIPA
        self.outputIPA = outputIPA
        self.planJSON = planJSON
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.retryCount = retryCount
    }

    public mutating func transition(to next: TaskState, errorCode: Int? = nil, errorMessage: String? = nil) throws {
        try TaskStateMachine.transition(from: state, to: next)
        if !stageHistory.contains(state.rawValue) {
            stageHistory.append(state.rawValue)
        }
        if !stageHistory.contains(next.rawValue) {
            stageHistory.append(next.rawValue)
        }
        state = next
        updatedAt = Date()
        if let errorCode { self.errorCode = errorCode }
        if let errorMessage { self.errorMessage = errorMessage }
    }

    public func persistedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public func persist(to fileURL: URL) throws {
        try AtomicFileWriter.write(try persistedData(), to: fileURL)
    }

    public static func load(from fileURL: URL) throws -> PersistedTaskState {
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PersistedTaskState.self, from: data)
    }
}

public enum TaskStateMachine {
    public static let terminalStates: Set<TaskState> = [.succeeded, .cancelled, .failed]
    public static let retryableTerminalStates: Set<TaskState> = [.failed, .cancelled, .interrupted]

    private static let normalTransitions: [TaskState: Set<TaskState>] = [
        .idle: [.imported, .failed],
        .imported: [.preflight, .failed],
        .preflight: [.planReady, .queued, .failed],
        .planReady: [.queued, .failed],
        .queued: [.unpack, .cancelling, .failed],
        .unpack: [.encorePatch, .pluginInject, .minosSync, .cancelling, .failed],
        .encorePatch: [.pluginInject, .minosSync, .cancelling, .failed],
        .pluginInject: [.minosSync, .cleanOldSig, .cancelling, .failed],
        .minosSync: [.cleanOldSig, .sign, .cancelling, .failed],
        .cleanOldSig: [.sign, .cancelling, .failed],
        .sign: [.verifySig, .cancelling, .failed],
        .verifySig: [.package, .cancelling, .failed],
        .package: [.packageReady, .cancelling, .failed],
        .packageReady: [.installing, .cancelling, .failed],
        .installing: [.verifyingInstall, .cancelling, .failed],
        .verifyingInstall: [.succeeded, .cancelling, .failed],
        .cancelling: [.cancelled, .failed],
        .interrupted: [.queued, .failed],
        .failed: [.queued],
        .cancelled: [.queued],
        .succeeded: []
    ]

    public static func canTransition(from current: TaskState, to next: TaskState) -> Bool {
        if current == next { return false }

        // 任意非终态都允许进入 FAILED；终态只能通过显式重试进入 QUEUED。
        if next == .failed && !terminalStates.contains(current) { return true }

        // 任意运行态/排队态允许取消。
        if next == .cancelling && current.isRunning { return true }

        // 启动恢复后的 INTERRUPTED 可重试；FAILED/CANCELLED 可重新排队。
        if next == .queued && retryableTerminalStates.contains(current) { return true }

        return normalTransitions[current]?.contains(next) ?? false
    }

    public static func transition(from current: TaskState, to next: TaskState) throws {
        guard canTransition(from: current, to: next) else {
            throw EngineError.invalidStateTransition(from: current.rawValue, to: next.rawValue)
        }
    }

    /// 扫描任务根目录下所有 state.json，将非终态批量恢复为 INTERRUPTED。
    /// 若传入的是单个任务目录，也兼容直接读取该目录的 state.json。
    @discardableResult
    public static func recoverAtLaunch(inDirectory root: URL) throws -> [PersistedTaskState] {
        let fm = FileManager.default
        var stateFiles: [URL] = []

        if fm.fileExists(atPath: root.appendingPathComponent("state.json").path) {
            stateFiles.append(root.appendingPathComponent("state.json"))
        } else if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in enumerator {
                guard url.lastPathComponent == "state.json" else { continue }
                stateFiles.append(url)
            }
        }

        var recovered: [PersistedTaskState] = []
        for fileURL in stateFiles {
            do {
                var state = try PersistedTaskState.load(from: fileURL)
                guard !state.state.isTerminal else { continue }

                if state.state != .interrupted {
                    if !state.stageHistory.contains(TaskState.interrupted.rawValue) {
                        state.stageHistory.append(TaskState.interrupted.rawValue)
                    }
                    state.state = .interrupted
                    state.updatedAt = Date()
                    try state.persist(to: fileURL)
                }
                recovered.append(state)
            } catch {
                // 损坏的单个 state.json 不应阻断其他任务恢复；上层可记录日志并隔离坏文件。
                continue
            }
        }
        return recovered
    }
}
