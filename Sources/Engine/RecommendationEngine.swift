import Foundation

public enum RecommendationEngine {
    /// INTERFACES.md §6 中提到的 iOS 17 宿主特殊兼容路径常量。
    public static let kSystem17 = "17.0"
    public static let uikitAvailable = false
    public static let packsAvailable = false

    public static func recommend(
        report: IPAProbeReport,
        plugins: [PluginItem],
        preferences: UserPreferences,
        archive: CompatibilityArchive
    ) -> CompatibilityPlan {
        let host = preferences.hostOSVersion
        let rawEffective = report.effectiveMinOS
        let effective = rawEffective.isEmpty ? host : rawEffective

        var reasons: [PlanReason] = []
        var warnings: [String] = []

        let plistHigher = VersionComparator.compare(report.minOSPlist, report.minOSMachOMax) == .orderedDescending
        let targetMinOS = resolvedTargetMinOS(
            host: host,
            effective: effective,
            override: preferences.targetMinOSOverride
        )

        // 硬拒绝：FairPlay 加密。即使 mode 给 directInject，也只允许导出/合法解密来源。
        if report.cryptidCount > 0 {
            warnings.insert("检测到 \(report.cryptidCount) 个仍被 FairPlay 加密的 Mach-O 文件；直接注入无法稳定工作，且可能违反合法解密来源要求。请使用未加密 IPA 或合法取得的解密产物。", at: 0)
            reasons.append(PlanReason(
                title: "加密 IPA 已阻止自动转换",
                detail: "cryptidCount=\(report.cryptidCount)。引擎不会绕过 DRM；建议先导出或使用合法解密来源，再重新探测。",
                confidence: 0.05,
                severity: "risk"
            ))
            return makePlan(
                mode: .directInject,
                targetMinOS: targetMinOS,
                preferences: preferences,
                plugins: [],
                rpathAdds: [],
                bundleIdMode: "keep",
                siblingBundleId: nil,
                strategy: "exportOnly",
                reasons: reasons,
                warnings: warnings,
                fallback: [],
                confidence: 0.05,
                report: report,
                hybridLibrarySize: false
            )
        }

        // Apple 自家 App：不提供修改/注入建议。
        if report.isAppleApp {
            warnings.insert("检测到 Apple 自家系统 App；为避免系统组件签名、沙盒和私有接口风险，已拒绝自动修改建议。", at: 0)
            reasons.append(PlanReason(
                title: "Apple 自家 App 不建议修改",
                detail: "isAppleApp=true。系统 App 与宿主版本、 entitlements 和系统服务强绑定，自动重签或注入可能导致无法启动。",
                confidence: 0.05,
                severity: "risk"
            ))
            return makePlan(
                mode: .directInject,
                targetMinOS: targetMinOS,
                preferences: preferences,
                plugins: [],
                rpathAdds: [],
                bundleIdMode: "keep",
                siblingBundleId: nil,
                strategy: "exportOnly",
                reasons: reasons,
                warnings: warnings,
                fallback: [],
                confidence: 0.05,
                report: report,
                hybridLibrarySize: false
            )
        }

        // TrollStore 本体及受保护标识：拒绝注入/覆盖建议。
        let lowerBid = report.bundleId.lowercased()
        if lowerBid == "com.opa334.trollstore" || lowerBid.hasPrefix("com.opa334.trollstore.") {
            warnings.insert("目标是 TrollStore 本体或受保护安装器标识；为避免破坏安装环境已拒绝自动修改建议。", at: 0)
            return makePlan(
                mode: .directInject,
                targetMinOS: targetMinOS,
                preferences: preferences,
                plugins: [],
                rpathAdds: [],
                bundleIdMode: "keep",
                siblingBundleId: nil,
                strategy: "exportOnly",
                reasons: reasons,
                warnings: warnings,
                fallback: [],
                confidence: 0.05,
                report: report,
                hybridLibrarySize: false
            )
        }

        let flags = report.featureFlags
        let highFrameworkDeps = ["observation", "synchronization", "appIntents", "swiftui"].contains { flags[$0] == true }
        let eventKitHover = flags["eventKit"] == true || flags["hoverStyle"] == true
        let veryHighMinOS = VersionComparator.isAtLeast(effective, "26.0") ||
            VersionComparator.isAtLeast(report.sdkVersion, "26.0")
        let versionSelfCheck = eventKitHover ||
            report.highRiskSymbols.joined(separator: " ").lowercased().contains("operatingsystemversion") ||
            report.highRiskSymbols.joined(separator: " ").lowercased().contains("systemversion")

        let profile = archive.profile(forBundleId: report.bundleId, minOS: effective)
        let matchedRules = archive.matchedRules(
            forBundleId: report.bundleId,
            featureFlags: flags,
            minOS: effective
        )
        for rule in matchedRules.prefix(3) {
            reasons.append(PlanReason(
                title: "档案规则：\(rule.title)",
                detail: rule.detail,
                confidence: rule.confidence,
                severity: rule.recommendedMode == .hybrid ? "warn" : "info"
            ))
        }

        // 插件资格过滤。
        var eligible: [PluginItem] = []
        for plugin in plugins {
            if plugin.requiresJailbreak || plugin.usesSubstrate || plugin.usesElleKit {
                warnings.append("插件 \(plugin.name) 依赖越狱 Hook 框架（requiresJailbreak/Substrate/ElleKit），已自动排除；请使用自包含兼容插件。")
                continue
            }

            if !plugin.minOS.isEmpty, VersionComparator.compare(plugin.minOS, targetMinOS) == .orderedDescending {
                warnings.append("插件 \(plugin.name) 的最低系统版本 \(plugin.minOS) 高于计划目标 \(targetMinOS)，已阻止自动选入；请使用兼容切片或调低插件部署版本。")
                continue
            }

            if !report.archs.isEmpty, !plugin.archs.isEmpty {
                let reportSet = Set(report.archs.map { $0.lowercased() })
                let pluginSet = Set(plugin.archs.map { $0.lowercased() })
                if reportSet.isDisjoint(with: pluginSet) {
                    warnings.append("插件 \(plugin.name) 的架构 \(plugin.archs.joined(separator: "/")) 与 App 架构 \(report.archs.joined(separator: "/")) 无交集，已排除；若主程序以 arm64e 运行，不能混入仅 arm64 的切片。")
                    continue
                }
                if reportSet.contains("arm64e"), pluginSet == ["arm64"] {
                    warnings.append("插件 \(plugin.name) 仅含 arm64 切片；若转换后的主程序仍以 arm64e 进程运行，可能架构不匹配。建议统一为转换后的 arm64 切片或提供 arm64e 版本。")
                }
            }

            eligible.append(plugin)
        }

        // 初步模式判断。
        let effectiveAboveHost = VersionComparator.compare(effective, host) == .orderedDescending
        let needsEncore = effectiveAboveHost && (highFrameworkDeps || veryHighMinOS)
        var wantsVersionSim = effectiveAboveHost || versionSelfCheck

        // 先识别版本模拟插件，供模式/置信度和去重使用。
        var simPlugins = eligible.filter { isVersionSimPlugin($0) }
        if wantsVersionSim && simPlugins.isEmpty {
            let builtin = PluginItem(
                id: "builtin-whalesim",
                name: "WhaleSim",
                filePath: "BuiltinPlugins/WhaleSim/WhaleSim.dylib",
                kind: "dylib",
                archs: ["arm64", "arm64e"],
                minOS: "15.0",
                behaviorTags: ["versionSimulation"],
                isBuiltin: true,
                notes: "内置版本模拟插件；默认仅替换主进程系统版本查询。"
            )
            eligible.append(builtin)
            simPlugins = [builtin]
        }

        let shimPlugins = eligible.filter { isCompatShimPlugin($0) }
        var mode: ConversionMode = .directInject
        if needsEncore {
            mode = shimPlugins.isEmpty ? .encore : .hybrid
        }

        // 低置信度时增强版本模拟（具体置信度在下面计算后可能再次触发）。
        let preliminaryConfidence: Double = {
            if veryHighMinOS && !preferences.allowExperimentalHighMinOS { return 0.22 }
            if needsEncore && mode == .hybrid { return 0.74 }
            if needsEncore { return 0.64 }
            if versionSelfCheck { return 0.68 }
            return 0.78
        }()
        if preliminaryConfidence < 0.65 {
            wantsVersionSim = true
            if simPlugins.isEmpty {
                let builtin = PluginItem(
                    id: "builtin-whalesim",
                    name: "WhaleSim",
                    filePath: "BuiltinPlugins/WhaleSim/WhaleSim.dylib",
                    kind: "dylib",
                    archs: ["arm64", "arm64e"],
                    minOS: "15.0",
                    behaviorTags: ["versionSimulation"],
                    isBuiltin: true,
                    notes: "低置信度增强：版本自检模拟。"
                )
                eligible.append(builtin)
                simPlugins = [builtin]
            }
        }

        // 插件去重：行为标签或方法目标重叠时，只保留优先级更高的一个。
        let selected = dedupePlugins(eligible, warnings: &warnings)
        var planned = selected.enumerated().map { index, item in
            makePlannedPlugin(item, order: pluginOrderRank(item) * 10 + index, report: report)
        }

        // Swift 兼容垫片覆盖通知服务/分享扩展，并补扩展 rpath。
        var rpathAdds = ["@executable_path/Frameworks"]
        let relevantExtensionKinds: Set<String> = ["notification-service", "share"]
        let relevantExtensions = report.extensions.filter { relevantExtensionKinds.contains($0.kind.lowercased()) }
        let hasSwiftCompatExtension = selected.contains {
            $0.behaviorTags.contains("swiftCompat") && !relevantExtensions.isEmpty
        }
        if hasSwiftCompatExtension {
            for index in planned.indices {
                guard selected[index].behaviorTags.contains("swiftCompat") else { continue }
                for ext in relevantExtensions {
                    let target = "appex:\(relativeAppPath(ext.path))"
                    if !planned[index].targets.contains(target) {
                        planned[index].targets.append(target)
                    }
                }
            }
            rpathAdds.append("@executable_path/../../Frameworks")
            reasons.append(PlanReason(
                title: "扩展兼容注入与 rpath 已补齐",
                detail: "检测到通知服务/分享扩展，Swift 兼容垫片会同步注入对应 appex，并为扩展添加 @executable_path/../../Frameworks。",
                confidence: 0.72,
                severity: "good"
            ))
        } else if !report.extensions.isEmpty {
            rpathAdds.append("@executable_path/../../Frameworks")
        }
        rpathAdds = Array(NSOrderedSet(array: rpathAdds)).compactMap { $0 as? String }

        // 自动插件数量上限。
        if planned.count > preferences.maxAutoPlugins {
            let removed = planned.suffix(planned.count - preferences.maxAutoPlugins)
            warnings.append("自动选择插件数超过上限 \(preferences.maxAutoPlugins)，已保留优先级最高的 \(preferences.maxAutoPlugins) 个；可在 UI 中手动调整。")
            planned = Array(planned.prefix(preferences.maxAutoPlugins))
            _ = removed
        }

        // 版本模拟配置。
        let simVersion = recommendedSimVersion(effective: effective, host: host)
        for index in planned.indices where isVersionSimPlugin(selected[index]) {
            planned[index].simConfig = [
                "Enabled": "1",
                "Version": simVersion,
                "Model": "",
                "DeviceName": ""
            ]
            reasons.append(PlanReason(
                title: "WhaleSim 版本自检模拟",
                detail: "已将 Version 设为 \(simVersion)。模拟版本只用于通过 App 的运行时版本查询，不能替代 Observation、新 SwiftUI 或其他真实系统框架。",
                confidence: 0.66,
                severity: "info"
            ))
        }

        // minOS 策略。
        if preferences.modifyMachOMinOSByDefault {
            reasons.append(PlanReason(
                title: "同步降低 Info.plist 与 Mach-O 部署版本",
                detail: "目标 minOS=\(targetMinOS)。仅改 Info.plist 可能被机器码 LC_BUILD_VERSION/LC_VERSION_MIN_IPHONEOS 自检识破，因此默认同步修改所有保留 Mach-O，并保留 EncoreMinimumOSVersion。",
                confidence: 0.82,
                severity: "good"
            ))
        } else {
            reasons.append(PlanReason(
                title: "已关闭 Mach-O minOS 同步",
                detail: "用户偏好 modifyMachOMinOSByDefault=false；若 App 自检读取 Mach-O 版本字段，可能仍拒绝运行。",
                confidence: 0.45,
                severity: "warn"
            ))
        }

        if plistHigher {
            reasons.append(PlanReason(
                title: "仅 Info.plist 版本较高",
                detail: "Info.plist minOS=\(report.minOSPlist)，Mach-O 最高版本=\(report.minOSMachOMax)。若 Mach-O 本身较低，轻量直注加统一降版本通常比完整 Encore 更稳。",
                confidence: 0.7,
                severity: "info"
            ))
        }

        if effectiveAboveHost {
            if highFrameworkDeps {
                reasons.append(PlanReason(
                    title: "检测到高版本系统框架依赖",
                    detail: "Observation/Synchronization/AppIntents/SwiftUI 等能力可能依赖宿主缺失的系统符号。推荐 \(mode.rawValue)：\(mode == .hybrid ? "Encore 与用户自包含兼容垫片组合" : "Encore 兜底；若有适配垫片会自动升级为 hybrid")。",
                    confidence: mode == .hybrid ? 0.74 : 0.64,
                    severity: "warn"
                ))
            } else if eventKitHover {
                reasons.append(PlanReason(
                    title: "EventKit/HoverStyle 版本分支",
                    detail: "这些特征更适合先通过版本模拟绕过运行时自检；若后续出现真实框架缺失，再使用混合模式。",
                    confidence: 0.68,
                    severity: "info"
                ))
            } else if veryHighMinOS {
                reasons.append(PlanReason(
                    title: "目标系统版本过高",
                    detail: "effectiveMinOS=\(effective)，已达到或超过 26.0。版本欺骗不能补齐新框架；未开启实验开关时默认仅导出/提示，不自动覆盖安装。",
                    confidence: preferences.allowExperimentalHighMinOS ? 0.52 : 0.22,
                    severity: "risk"
                ))
            }
        }

        // iOS 17 宿主特殊提示。
        if VersionComparator.compare(host, RecommendationEngine.kSystem17) == .orderedSame ||
            host.hasPrefix("17.") {
            reasons.append(PlanReason(
                title: "iOS 17 宿主使用专属兼容库",
                detail: "iOS 17 宿主使用 17.0 专属兼容库，部分运行时参数包路径由系统自身处理；Engine Pack 应包含 17.x 目录或由 patch-helper 明确选择。",
                confidence: 0.7,
                severity: "info"
            ))
        }

        // 扩展未知类型。
        let unknownExtensions = report.extensions.filter { $0.kind.lowercased() == "other" || $0.kind.isEmpty }
        if !unknownExtensions.isEmpty {
            reasons.append(PlanReason(
                title: "未知扩展默认移除",
                detail: "发现 \(unknownExtensions.count) 个未知/other 扩展；为避免系统无法注册扩展，默认从保留包中移除。",
                confidence: 0.68,
                severity: "warn"
            ))
        }

        // entitlements 清洗。
        reasons.append(PlanReason(
            title: "默认清洗开发者与受限 entitlements",
            detail: "移除 get-task-allow、platform-application、run-unsigned-code、iOS15 禁用三件套和调试授权；保留普通 App Groups/Keychain 权限。推送、iCloud 等依赖有效描述文件的能力在 ad-hoc 重签后可能受限。",
            confidence: 0.8,
            severity: "info"
        ))

        // 内嵌 framework 手动目标建议。
        if !report.embeddedFrameworks.isEmpty {
            let networkish = selected.contains { plugin in
                let text = (plugin.name + plugin.notes + plugin.methodTargets.joined(separator: " ")).lowercased()
                return text.contains("network") || text.contains("framework") || text.contains("urlsession")
            }
            if networkish {
                reasons.append(PlanReason(
                    title: "内嵌 Framework 注入目标需人工确认",
                    detail: "检测到内嵌 framework 且插件可能涉及网络/框架类方法。自动计划不会盲目向第三方 framework 注入，以免 rpath/签名隐患；如确认需要，可手动添加 target：framework:<相对 Framework 路径>。",
                    confidence: 0.55,
                    severity: "warn"
                ))
            }
        }

        // 历史档案。
        var confidence = preliminaryConfidence
        let selectedHashes = planned.map { $0.sha256 }.filter { !$0.isEmpty }
        if let recipe = archive.successfulRecipe(
            bundleId: report.bundleId,
            mode: mode,
            pluginSHA256s: selectedHashes
        ) {
            confidence = min(0.98, confidence + 0.2)
            reasons.append(PlanReason(
                title: "命中本机成功配方",
                detail: "archive 记录了 \(recipe.versionKey) 下 \(mode.rawValue) 与当前插件哈希组合的成功结果，置信度提升。",
                confidence: confidence,
                severity: "good"
            ))
        } else if profile.successCount > 0 {
            confidence = min(0.95, confidence + 0.08)
            reasons.append(PlanReason(
                title: "存在同 Bundle ID 历史成功记录",
                detail: "成功 \(profile.successCount) 次、失败 \(profile.failureCount) 次，成功率 \(Int(profile.successRate * 100))%。当前插件哈希仍需与成功配方一致。",
                confidence: confidence,
                severity: "good"
            ))
        } else if !profile.note.isEmpty {
            reasons.append(PlanReason(
                title: "本地档案建议",
                detail: profile.note,
                confidence: confidence,
                severity: profile.failureCount > 0 ? "warn" : "info"
            ))
        }

        confidence = max(0.05, min(0.98, confidence))

        let highMinOSBlocked = veryHighMinOS && !preferences.allowExperimentalHighMinOS
        let strategy: String
        if highMinOSBlocked {
            strategy = "exportOnly"
            warnings.append("目标 minOS≥26 且未开启 allowExperimentalHighMinOS；已停止自动覆盖安装。请在偏好设置中确认实验性风险后再执行。")
        } else if preferences.preferDirectInstall {
            strategy = "directInstall"
        } else {
            // 默认安全策略：未实测过的配置一律先共存分身（独立新 Bundle ID），不碰原版 App。
            strategy = "trySiblingFirst"
        }

        let siblingId = strategy == "trySiblingFirst" ? "\(report.bundleId.isEmpty ? "com.example.whale" : report.bundleId).whale" : nil
        if strategy == "trySiblingFirst" {
            reasons.append(PlanReason(
                title: "默认共存分身试装（独立 Bundle ID）",
                detail: "小鲸默认推荐共存分身 \(siblingId ?? "<bundleId>.whale")，生成独立 Bundle ID 与独立数据容器，不覆盖正式版原版 App。确认兼容后如需正式覆盖，可在设置中显式开启“直接覆盖安装（了解数据风险）”。当前置信度 \(String(format: "%.2f", confidence))。",
                confidence: confidence,
                severity: "warn"
            ))
        } else if preferences.preferDirectInstall {
            reasons.append(PlanReason(
                title: "已显式开启直接覆盖安装",
                detail: "preferDirectInstall=true（用户显式了解数据风险后开启）：对普通第三方 App 使用原 Bundle ID 覆盖安装，安装前仍需通过系统/保护名单与 171 安全核验。",
                confidence: confidence,
                severity: "info"
            ))
        }

        if !preferences.allowExperimentalHighMinOS && veryHighMinOS {
            // plan.allowExperimentalHighMinOS 只反映用户显式偏好，不能由引擎偷偷改为 true。
        }

        let fallback = makeFallbackChain(
            currentMode: mode,
            plugins: planned,
            eligible: eligible,
            targetMinOS: targetMinOS,
            preferences: preferences,
            rpathAdds: rpathAdds,
            bundleIdMode: strategy == "trySiblingFirst" ? "sibling" : "keep",
            siblingBundleId: siblingId,
            strategy: strategy,
            report: report,
            confidence: confidence
        )

        return makePlan(
            mode: mode,
            targetMinOS: targetMinOS,
            preferences: preferences,
            plugins: planned,
            rpathAdds: rpathAdds,
            bundleIdMode: strategy == "trySiblingFirst" ? "sibling" : "keep",
            siblingBundleId: siblingId,
            strategy: strategy,
            reasons: reasons,
            warnings: warnings,
            fallback: fallback,
            confidence: confidence,
            report: report,
            hybridLibrarySize: mode == .hybrid || mode == .encore
        )
    }

    public static func recommend(
        report: IPAProbeReport,
        plugins: [PluginItem],
        archive: CompatibilityArchive,
        hostOSVersion: String
    ) -> CompatibilityPlan {
        recommend(
            report: report,
            plugins: plugins,
            preferences: .standard(forHostOS: hostOSVersion),
            archive: archive
        )
    }

    // MARK: - Helpers

    private static func resolvedTargetMinOS(host: String, effective: String, override: String?) -> String {
        if let override, !override.trimmingCharacters(in: .whitespaces).isEmpty {
            return VersionComparator.compare(override, "15.0") == .orderedAscending ? "15.0" : override
        }
        let base = effective.isEmpty ? host : effective
        let capped = VersionComparator.compare(base, host) == .orderedDescending ? host : base
        return VersionComparator.compare(capped, "15.0") == .orderedAscending ? "15.0" : capped
    }

    private static func recommendedSimVersion(effective: String, host: String) -> String {
        // 保守模拟：宿主 17 时通常给 18.0；即使 App 要求 26，也不虚构完整新框架。
        _ = host
        if VersionComparator.compare(effective, "18.0") == .orderedDescending {
            return "18.6"
        }
        return "18.0"
    }

    private static func isVersionSimPlugin(_ plugin: PluginItem) -> Bool {
        plugin.isBuiltin ||
            plugin.behaviorTags.contains("versionSimulation") ||
            plugin.name.lowercased().contains("whalesim")
    }

    private static func isCompatShimPlugin(_ plugin: PluginItem) -> Bool {
        plugin.behaviorTags.contains("swiftCompat") ||
            plugin.behaviorTags.contains("storeKit") ||
            plugin.behaviorTags.contains("runtimeCompat")
    }

    private static func pluginOrderRank(_ plugin: PluginItem) -> Int {
        if isCompatShimPlugin(plugin) { return 0 }
        if isVersionSimPlugin(plugin) { return 1 }
        if plugin.behaviorTags.contains("hoverStyle") || plugin.behaviorTags.contains("eventKit") { return 2 }
        return 3
    }

    private static func dedupePlugins(_ plugins: [PluginItem], warnings: inout [String]) -> [PluginItem] {
        let sorted = plugins.sorted { a, b in
            let scoreA = pluginScore(a)
            let scoreB = pluginScore(b)
            if scoreA != scoreB { return scoreA > scoreB }
            return a.name < b.name
        }

        var selected: [PluginItem] = []
        for candidate in sorted {
            let candidateTags = Set(candidate.behaviorTags)
            let candidateMethods = Set(candidate.methodTargets)
            if let overlap = selected.first(where: { existing in
                !candidateTags.intersection(Set(existing.behaviorTags)).isEmpty ||
                !candidateMethods.intersection(Set(existing.methodTargets)).isEmpty
            }) {
                if isVersionSimPlugin(candidate) || isVersionSimPlugin(overlap) {
                    warnings.append("检测到两个插件都修改系统版本查询（\(overlap.name) 与 \(candidate.name)），已自动去重并保留优先级更高的 \(overlap.name)，避免互相覆盖。")
                } else {
                    warnings.append("插件 \(candidate.name) 与已选 \(overlap.name) 的行为标签/方法目标重叠，已自动保留优先级更高的 \(overlap.name)；如确需共存，请在 UI 中手动排序并接受后者覆盖前者。")
                }
                continue
            }
            selected.append(candidate)
        }
        return selected
    }

    private static func pluginScore(_ plugin: PluginItem) -> Int {
        var score = 0
        if plugin.isBuiltin { score += 100 }
        if isVersionSimPlugin(plugin) { score += 90 }
        if isCompatShimPlugin(plugin) { score += 80 }
        if !plugin.requiresJailbreak && !plugin.usesSubstrate && !plugin.usesElleKit { score += 20 }
        if plugin.archs.contains("arm64e") || plugin.archs.contains("arm64") { score += 5 }
        return score
    }

    private static func makePlannedPlugin(_ item: PluginItem, order: Int, report: IPAProbeReport) -> PlannedPlugin {
        var targets = ["main"]
        let relevant = report.extensions.filter {
            $0.kind.lowercased() == "notification-service" || $0.kind.lowercased() == "share"
        }
        if isCompatShimPlugin(item) && !relevant.isEmpty {
            for ext in relevant {
                targets.append("appex:\(relativeAppPath(ext.path))")
            }
        }
        return PlannedPlugin(
            pluginId: item.id,
            pluginName: item.name,
            sourcePath: item.filePath,
            sha256: item.sha256,
            kind: item.kind,
            targets: targets,
            weak: false,
            order: order,
            simConfig: nil
        )
    }

    static func relativeAppPath(_ path: String) -> String {
        if let range = path.range(of: ".app/") {
            return String(path[range.upperBound...])
        }
        return path
    }

    private static func makePlan(
        mode: ConversionMode,
        targetMinOS: String,
        preferences: UserPreferences,
        plugins: [PlannedPlugin],
        rpathAdds: [String],
        bundleIdMode: String,
        siblingBundleId: String?,
        strategy: String,
        reasons: [PlanReason],
        warnings: [String],
        fallback: [FallbackStep],
        confidence: Double,
        report: IPAProbeReport,
        hybridLibrarySize: Bool
    ) -> CompatibilityPlan {
        let baseBytes = Double(report.sizeBytes) * 3.5 + 500_000_000
        let disk = Int64(baseBytes) + (hybridLibrarySize ? 64_000_000 : 0)
        let memory = min(380, max(220, 220 + Int(report.sizeBytes / 100_000_000)))

        return CompatibilityPlan(
            mode: mode,
            targetMinOS: targetMinOS,
            modifyMachOMinOS: preferences.modifyMachOMinOSByDefault,
            allowExperimentalHighMinOS: preferences.allowExperimentalHighMinOS,
            plugins: plugins,
            bundleIdMode: bundleIdMode,
            siblingBundleId: siblingBundleId,
            unknownExtensionPolicy: "remove",
            rpathAdds: rpathAdds,
            recommendedInstallStrategy: strategy,
            estimatedDiskBytes: disk,
            estimatedPeakMemoryMB: memory,
            reasons: reasons,
            warnings: warnings,
            fallbackChain: fallback,
            confidence: confidence
        )
    }

    private static func makeFallbackChain(
        currentMode: ConversionMode,
        plugins: [PlannedPlugin],
        eligible: [PluginItem],
        targetMinOS: String,
        preferences: UserPreferences,
        rpathAdds: [String],
        bundleIdMode: String,
        siblingBundleId: String?,
        strategy: String,
        report: IPAProbeReport,
        confidence: Double
    ) -> [FallbackStep] {
        var steps: [FallbackStep] = []
        let shim = eligible.first { isCompatShimPlugin($0) }

        func overrideJSON(
            mode: ConversionMode,
            plugins: [PlannedPlugin],
            strategyOverride: String? = nil,
            bundleMode: String? = nil,
            sibling: String? = nil
        ) throws -> String {
            let patch = CoreOverride(
                mode: mode.rawValue,
                targetMinOS: targetMinOS,
                modifyMachOMinOS: preferences.modifyMachOMinOSByDefault,
                allowExperimentalHighMinOS: preferences.allowExperimentalHighMinOS,
                bundleIdStrategy: CoreBundleIdStrategy(
                    mode: bundleMode ?? bundleIdMode,
                    newBundleId: bundleMode == "sibling" ? (sibling ?? siblingBundleId ?? "") : ""
                ),
                extensionPolicy: CoreExtensionPolicy(unknownExtension: "remove"),
                entitlements: CoreEntitlements(
                    stripGetTaskAllow: true,
                    stripPlatformApplication: true,
                    stripRunUnsignedCode: true,
                    stripRestrictedIOS15: true,
                    stripDebugEntitlements: true
                ),
                rpathAdds: rpathAdds,
                injections: plugins.map { p in
                    CoreInjection(
                        pluginId: p.pluginId,
                        pluginName: p.pluginName,
                        sourcePath: p.sourcePath,
                        sha256: p.sha256,
                        kind: p.kind,
                        targets: p.targets,
                        weak: p.weak,
                        order: p.order,
                        simConfig: p.simConfig
                    )
                },
                recommendedInstallStrategy: strategyOverride ?? strategy,
                siblingBundleId: sibling
            )
            let data = try JSONEncoder().encode(patch)
            return String(data: data, encoding: .utf8) ?? "{}"
        }

        func addStep(title: String, reason: String, mode: ConversionMode, plugins: [PlannedPlugin], strategyOverride: String? = nil) {
            do {
                let json = try overrideJSON(mode: mode, plugins: plugins, strategyOverride: strategyOverride)
                steps.append(FallbackStep(title: title, reason: reason, overridesJSON: json))
            } catch {
                // 编码失败时保留一个最小可解码覆盖，避免 UI 拿到空链。
                steps.append(FallbackStep(title: title, reason: reason, overridesJSON: "{\"mode\":\"\(mode.rawValue)\"}"))
            }
        }

        let shimPlanned: [PlannedPlugin] = {
            guard let shim, !plugins.contains(where: { $0.pluginId == shim.id }) else { return [] }
            return [makePlannedPlugin(shim, order: 0, report: report)]
        }()

        switch currentMode {
        case .encore:
            let hybridPlugins = shimPlanned + plugins
            addStep(
                title: "回退 1：Encore 失败后改混合模式",
                reason: "保留 Encore 运行时，并追加库中可用的自包含 Swift/StoreKit 兼容垫片或版本模拟插件。",
                mode: .hybrid,
                plugins: hybridPlugins
            )
            addStep(
                title: "回退 2：混合失败后改纯轻量直注",
                reason: "跳过 Encore 补丁，只保留必要的版本模拟/界面补丁；若仍失败，说明问题更可能来自系统框架或签名。",
                mode: .directInject,
                plugins: plugins
            )
        case .directInject:
            addStep(
                title: "回退 1：直注失败后改混合模式",
                reason: "加入 Encore 与自包含兼容垫片，解决缺失运行时符号或新系统 API 的问题。",
                mode: .hybrid,
                plugins: shimPlanned + plugins
            )
            addStep(
                title: "回退 2：混合仍失败时使用 Encore 基线",
                reason: "移除普通界面插件，仅让 Encore 完成独立运行时补丁与重签收尾。",
                mode: .encore,
                plugins: plugins.filter { isVersionSimPlugin(PluginItem(id: $0.pluginId, name: $0.pluginName, filePath: $0.sourcePath, behaviorTags: $0.simConfig == nil ? [] : ["versionSimulation"])) }
            )
        case .hybrid:
            let reordered = plugins.enumerated().map { index, p in
                var item = p
                let core = p.simConfig != nil || p.pluginName.lowercased().contains("whalesim") ||
                    p.pluginName.lowercased().contains("swift") || p.pluginName.lowercased().contains("storekit")
                item.order = core ? index : 100 + index
                item.weak = !core
                return item
            }
            addStep(
                title: "回退 1：调整插件顺序并弱化非核心依赖",
                reason: "核心兼容库先注入，非核心界面/网络插件改为 weak link，减少启动时强符号失败。",
                mode: .hybrid,
                plugins: reordered
            )

            let builtinOnly = plugins.filter {
                $0.pluginId == "builtin-whalesim" ||
                $0.simConfig != nil ||
                isVersionSimPlugin(PluginItem(id: $0.pluginId, name: $0.pluginName, filePath: $0.sourcePath, behaviorTags: []))
            }
            addStep(
                title: "回退 2：移除第三方插件，仅保留 WhaleSim + Encore",
                reason: "排除用户第三方 Hook/界面插件，降低插件互相覆盖或架构不匹配的概率。",
                mode: .encore,
                plugins: builtinOnly
            )
            addStep(
                title: "回退 3：纯 Encore 基线",
                reason: "清空所有注入插件，只保留 Encore 与统一 minOS/签名流程，用于判断是否为插件层问题。",
                mode: .encore,
                plugins: []
            )
        }

        // 去重（同一 mode+plugins 覆盖片段只保留一次），最多 4 步。
        var unique: [FallbackStep] = []
        var seen = Set<String>()
        for step in steps where seen.insert(step.overridesJSON).inserted {
            unique.append(step)
        }
        return Array(unique.prefix(4))
    }
}
