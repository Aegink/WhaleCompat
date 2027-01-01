import Foundation

public struct EnginePackManifest: Codable, Equatable {
    public var schemaVersion: Int
    public var engineId: String
    public var version: String
    public var upstreamCommit: String
    public var debVersion: String
    public var debSHA256: String
    public var arch: String
    public var helperApiMin: Int
    public var helperApiMax: Int
    public var files: [String: String]

    public init(
        schemaVersion: Int = 1,
        engineId: String = "",
        version: String = "",
        upstreamCommit: String = "",
        debVersion: String = "",
        debSHA256: String = "",
        arch: String = "iphoneos-arm64",
        helperApiMin: Int = 1,
        helperApiMax: Int = 1,
        files: [String: String] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.engineId = engineId
        self.version = version
        self.upstreamCommit = upstreamCommit
        self.debVersion = debVersion
        self.debSHA256 = debSHA256
        self.arch = arch
        self.helperApiMin = helperApiMin
        self.helperApiMax = helperApiMax
        self.files = files
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        engineId = try c.decodeIfPresent(String.self, forKey: .engineId) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        upstreamCommit = try c.decodeIfPresent(String.self, forKey: .upstreamCommit) ?? ""
        debVersion = try c.decodeIfPresent(String.self, forKey: .debVersion) ?? ""
        debSHA256 = try c.decodeIfPresent(String.self, forKey: .debSHA256) ?? ""
        arch = try c.decodeIfPresent(String.self, forKey: .arch) ?? "iphoneos-arm64"
        helperApiMin = try c.decodeIfPresent(Int.self, forKey: .helperApiMin) ?? 1
        helperApiMax = try c.decodeIfPresent(Int.self, forKey: .helperApiMax) ?? 1
        files = try c.decodeIfPresent([String: String].self, forKey: .files) ?? [:]
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, engineId, version, upstreamCommit, debVersion, debSHA256
        case arch, helperApiMin, helperApiMax, files
    }
}

public struct EnginePackValidationResult: Codable, Equatable {
    public var valid: Bool
    public var errors: [String]
    public var warnings: [String]
    public var checkedFiles: Int

    public init(valid: Bool, errors: [String] = [], warnings: [String] = [], checkedFiles: Int = 0) {
        self.valid = valid
        self.errors = errors
        self.warnings = warnings
        self.checkedFiles = checkedFiles
    }
}

public enum EnginePackValidator {
    public static let requiredFiles = [
        "libraries/EncoreApps16.dylib"
    ]

    /// 校验 manifest 与文件哈希。
    /// - Parameters:
    ///   - manifestPath: manifest.json 绝对路径
    ///   - helperApiVersion: 当前 patch-helper 上报的 helperApi
    ///   - shouldCancel: 可选取消闭包；返回 true 时尽快停止并返回失败结果。
    public static func validate(
        manifestPath: String,
        helperApiVersion: Int,
        shouldCancel: (() -> Bool)? = nil
    ) -> EnginePackValidationResult {
        var errors: [String] = []
        var warnings: [String] = []
        var checkedFiles = 0

        let manifestURL = URL(fileURLWithPath: manifestPath)
        let packDir = manifestURL.deletingLastPathComponent()

        guard FileManager.default.fileExists(atPath: manifestPath) else {
            return EnginePackValidationResult(
                valid: false,
                errors: ["manifest.json 不存在：\(manifestPath)"],
                checkedFiles: 0
            )
        }

        let manifest: EnginePackManifest
        do {
            let data = try Data(contentsOf: manifestURL)
            manifest = try JSONDecoder().decode(EnginePackManifest.self, from: data)
        } catch {
            return EnginePackValidationResult(
                valid: false,
                errors: ["manifest.json 无法解析：\(error.localizedDescription)"],
                checkedFiles: 0
            )
        }

        if manifest.schemaVersion != 1 {
            errors.append("schemaVersion 必须为 1，当前为 \(manifest.schemaVersion)")
        }
        if manifest.engineId.isEmpty {
            warnings.append("engineId 为空，建议在 manifest 中填写引擎标识")
        }
        if manifest.version.isEmpty {
            warnings.append("version 为空")
        }
        if manifest.debSHA256.isEmpty {
            warnings.append("debSHA256 为空；若使用本地导入包，建议记录原始 deb 哈希")
        }
        if manifest.helperApiMin > manifest.helperApiMax {
            errors.append("helperApiMin(\(manifest.helperApiMin)) 大于 helperApiMax(\(manifest.helperApiMax))")
        } else if helperApiVersion < manifest.helperApiMin || helperApiVersion > manifest.helperApiMax {
            errors.append("当前 helperApi=\(helperApiVersion) 不在支持区间 [\(manifest.helperApiMin), \(manifest.helperApiMax)]")
        }

        for required in requiredFiles {
            let url = packDir.appendingPathComponent(required)
            if !FileManager.default.fileExists(atPath: url.path) {
                errors.append("缺少必需文件：\(required)")
            }
        }

        for (relativePath, expectedSHA) in manifest.files.sorted(by: { $0.key < $1.key }) {
            if shouldCancel?() == true {
                errors.append("校验被取消")
                return EnginePackValidationResult(valid: false, errors: errors, warnings: warnings, checkedFiles: checkedFiles)
            }

            checkedFiles += 1
            let fileURL = packDir.appendingPathComponent(relativePath)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                errors.append("manifest 列出的文件不存在：\(relativePath)")
                continue
            }

            do {
                let actual = try PureSHA256.hexOfFile(at: fileURL.path)
                guard actual.lowercased() == expectedSHA.lowercased() else {
                    errors.append("SHA-256 不匹配：\(relativePath)，期望 \(expectedSHA)，实际 \(actual)")
                    continue
                }
            } catch {
                errors.append("无法读取文件计算哈希：\(relativePath)，\(error.localizedDescription)")
            }
        }

        if manifest.files.isEmpty {
            warnings.append("files 为空，无法逐文件校验完整性")
        }

        return EnginePackValidationResult(
            valid: errors.isEmpty,
            errors: errors,
            warnings: warnings,
            checkedFiles: checkedFiles
        )
    }
}
