//
//  GlobalPreferencesView.swift
//  Erosion
//
//  Curated, safety-hardened GlobalPreferences (.GlobalPreferences.plist) editor:
//  - Native Metal Performance HUD (FPS & GPU memory overlay)
//  - Fine-grained Liquid Glass (Solarium) refraction/specular/surface controls
//  - Restrained SpringBoard & Status Bar tweaks (zero RTL/lockout self-harm toggles)
//  - Binary plist preservation, SHA-256 initial backup, and in-place atomic write.
//

import SwiftUI
import CryptoKit
import CoreFoundation

private struct GPToggleSpec: Identifiable {
    var id: String { key }
    let key: String
    let titleZH: String
    let titleEN: String
    let subtitleZH: String
    let subtitleEN: String
    /// Value written into `.GlobalPreferences.plist` when the toggle is ON (`true` for standard flags, `false` for opt-out flags like `SolariumAllowHDR`).
    let activeBoolValue: Bool
}

struct GlobalPreferencesView: View {
    @EnvironmentObject private var mgr: ErosionManager

    @State private var isLoading = false
    @State private var isWritable = false
    @State private var statusNote = ""
    @State private var workingDict: [String: Any] = [:]
    @State private var baselineDict: [String: Any] = [:]
    @State private var originalBackupDict: [String: Any] = [:]
    @State private var rawMutablePlist: NSMutableDictionary?
    @State private var hasBackupOnDisk = false

    private static let prefsDirPath = "/private/var/mobile/Library/Preferences"
    private static let prefsFilePath = "/private/var/mobile/Library/Preferences/.GlobalPreferences.plist"

    private static var backupFileURL: URL {
        URL.documentsDirectory.appendingPathComponent("OriginalGlobalPreferences.plist")
    }
    private static var backupSHAURL: URL {
        URL.documentsDirectory.appendingPathComponent("OriginalGlobalPreferences.plist.sha256")
    }

    // MARK: - Curated Safe Toggle Catalog

    private static let overlaySpecs: [GPToggleSpec] = [
        GPToggleSpec(
            key: "MetalForceHudEnabled",
            titleZH: "全局 Metal 实时帧率与显存悬浮窗",
            titleEN: "Global Metal Performance HUD",
            subtitleZH: "在侧载自签与 TestFlight 的 Metal 游戏、模拟器及应用右上角显示实时 FPS、帧耗时与 GPU 显存",
            subtitleEN: "Shows live FPS graph, frame time, and GPU memory overlay in sideloaded or TestFlight Metal games/apps",
            activeBoolValue: true
        )
    ]

    private static let glassFineSpecs: [GPToggleSpec] = [
        GPToggleSpec(
            key: "SBDisableSpecularEverywhereUsingLSSAssertion",
            titleZH: "关闭玻璃边缘高光随动反射",
            titleEN: "Disable Glass Specular Motion",
            subtitleZH: "减少滑动与倾斜机身时的动态边缘反光计算",
            subtitleEN: "Reduces dynamic specular edge highlights across glass surfaces",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "SolariumDisableOuterRefraction",
            titleZH: "关闭液态玻璃外缘折射变形",
            titleEN: "Disable Outer Glass Refraction",
            subtitleZH: "减轻控件边缘对底层文字和壁纸的光学扭曲并降低 GPU 负载",
            subtitleEN: "Disables outer lens refraction distortion on Liquid Glass surfaces",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "SolariumAllowHDR",
            titleZH: "关闭液态玻璃 HDR 高光提亮",
            titleEN: "Disable Glass HDR Highlights",
            subtitleZH: "压低夜间或高对比度场景下的玻璃刺眼高光（写入 SolariumAllowHDR = false）",
            subtitleEN: "Caps bright EDR/HDR specular highlights on glass controls",
            activeBoolValue: false
        ),
        GPToggleSpec(
            key: "SBDisableGlassDock",
            titleZH: "关闭主屏幕底部 Dock 玻璃材质",
            titleEN: "Disable Glass Dock Effect",
            subtitleZH: "将桌面底部程序坞回退为简约半透明底栏",
            subtitleEN: "Replaces the refractive glass Home Screen Dock with a flatter backdrop",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "SBDisallowGlassTime",
            titleZH: "关闭锁屏时钟液态玻璃材质",
            titleEN: "Disable Lock-Screen Clock Glass",
            subtitleZH: "锁屏大号时间恢复纯色清晰字体渲染",
            subtitleEN: "Renders the Lock Screen clock without refractive glass shading",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "SBDisallowGlassButtons",
            titleZH: "关闭锁屏底部快捷按钮玻璃材质",
            titleEN: "Disable Lock-Screen Button Glass",
            subtitleZH: "简化锁屏左下/右下角快捷开关材质",
            subtitleEN: "Simplifies Lock Screen bottom action button appearance",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "com.apple.SwiftUI.IgnoreSolariumLinkedOnCheck",
            titleZH: "强制旧版 SDK 应用套用液态玻璃",
            titleEN: "Force Liquid Glass on Older Apps",
            subtitleZH: "让尚未针对新 SDK 重编的 SwiftUI 应用也启用新版玻璃导航栏与控件",
            subtitleEN: "Ignores linked-on SDK checks so older SwiftUI apps adopt Liquid Glass controls",
            activeBoolValue: true
        )
    ]

    private static let springBoardSpecs: [GPToggleSpec] = [
        GPToggleSpec(
            key: "SBDisableIconFlyInAnimation",
            titleZH: "关闭解锁进入桌面的图标飞入动画",
            titleEN: "Disable Unlock Icon Fly-In",
            subtitleZH: "解锁后桌面图标即刻就位，无缩放飞入过渡",
            subtitleEN: "Skips the icon fly-in animation when unlocking to Home Screen",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "SBDisableParallax",
            titleZH: "关闭主屏幕壁纸与图标视差晃动",
            titleEN: "Disable Home Screen Parallax",
            subtitleZH: "停止桌面陀螺仪视差偏移",
            subtitleEN: "Disables motion parallax tilt on Home Screen",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "SBDisableClockIconSecondsHand",
            titleZH: "关闭桌面时钟图标秒针走动",
            titleEN: "Disable Clock Icon Second Hand",
            subtitleZH: "冻结桌面时钟图标秒针的持续重绘",
            subtitleEN: "Stops continuous second-hand redraws on the Home Screen Clock icon",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "SBNeverBreadcrumb",
            titleZH: "隐藏状态栏左上角「返回上一应用」角标",
            titleEN: "Hide Status-Bar Back Breadcrumbs",
            subtitleZH: "跨应用跳转时不显示左上角小字返回链接，保持顶栏干净",
            subtitleEN: "Suppresses top-left return-to-app breadcrumb links in the status bar",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "SBHideLowPowerAlerts",
            titleZH: "隐藏 20% / 10% 低电量打断弹窗",
            titleEN: "Suppress Low-Battery Alert Popups",
            subtitleZH: "游戏或观影时不再弹出模态低电量警告框",
            subtitleEN: "Prevents modal 20% and 10% low-battery alerts from interrupting full-screen apps",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "SBDontLockAfterCrash",
            titleZH: "注销 (Respring) 后免锁屏直进桌面",
            titleEN: "Skip Lock Screen After Respring",
            subtitleZH: "调试开关注销后直接回到主屏幕",
            subtitleEN: "Returns straight to Home Screen after a SpringBoard respring",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "UIStatusBarShowBuildVersion",
            titleZH: "状态栏显示系统构建版本号",
            titleEN: "Show OS Build in Status Bar",
            subtitleZH: "在部分界面状态栏附带系统 Build 号",
            subtitleEN: "Displays the active iOS build number in supported status bar views",
            activeBoolValue: true
        ),
        GPToggleSpec(
            key: "SBShowRSSI",
            titleZH: "状态栏显示数字信号强度 (RSSI)",
            titleEN: "Show Numeric Signal RSSI",
            subtitleZH: "将蜂窝/Wi-Fi 信号显示为数值强度（部分带灵动岛机型仅在下拉控制中心可见）",
            subtitleEN: "Shows numeric signal strength where supported by the status bar layout",
            activeBoolValue: true
        )
    ]

    private static var iOS26FallbackSpec: GPToggleSpec {
        GPToggleSpec(
            key: "SolariumForceFallback",
            titleZH: "液态玻璃全局回退经典材质 (iOS 26)",
            titleEN: "Liquid Glass Fallback Material (iOS 26)",
            subtitleZH: "仅在 iOS 26 上生效，将全局液态玻璃降级为低开销经典毛玻璃",
            subtitleEN: "iOS 26 only: falls back from full Liquid Glass to classic blur material",
            activeBoolValue: true
        )
    }

    private var allManagedSpecs: [GPToggleSpec] {
        var list = Self.overlaySpecs + Self.glassFineSpecs + Self.springBoardSpecs
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26 {
            list.append(Self.iOS26FallbackSpec)
        }
        return list
    }

    private var pendingChangeCount: Int {
        allManagedSpecs.filter { spec in
            isSpecActive(spec, in: workingDict) != isSpecActive(spec, in: baselineDict)
        }.count
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: isWritable ? "checkmark.shield.fill" : "lock.circle.fill")
                        .foregroundStyle(isWritable ? .green : .orange)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isWritable
                             ? Bi("已就绪（原位二进制写入 + 原厂备份保护）", "Ready (in-place binary write + backup)")
                             : Bi("当前系统沙盒未开放 Preferences 写入", "Preferences directory not writable on this OS"))
                            .font(.subheadline.weight(.semibold))
                        Text(statusNote)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isLoading {
                        ProgressView()
                    }
                }
                .padding(.vertical, 2)
            }

            Section {
                ForEach(Self.overlaySpecs) { spec in
                    specToggleRow(spec)
                }
            } header: {
                HeaderLabel(Bi("游戏与渲染帧率监控", "Frame Rate & GPU HUD"), symbol: "gauge.with.dots.needle.67percent")
            } footer: {
                Text(Bi(
                    "零售版 iOS 仅对侧载（开发者签名）与 TestFlight 的 Metal 应用放行该浮窗；系统自带应用与 App Store 加密正式包默认不显示，后者需连接过一次 Xcode 挂载「设置 > 开发者 > Show Graphics HUD」。",
                    "On retail iOS, CAMetalLayer renders this HUD only on sideloaded (developer-signed) and TestFlight Metal apps; stock apps and App Store release binaries suppress it unless Settings > Developer > Show Graphics HUD is mounted via Xcode."
                ))
            }

            Section {
                if ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26 {
                    specToggleRow(Self.iOS26FallbackSpec)
                }
                ForEach(Self.glassFineSpecs) { spec in
                    specToggleRow(spec)
                }
            } header: {
                HeaderLabel(Bi("液态玻璃视觉与省电微调", "Liquid Glass Fine-Tuning"), symbol: "sparkles.rectangle.stack")
            }

            Section {
                ForEach(Self.springBoardSpecs) { spec in
                    specToggleRow(spec)
                }
            } header: {
                HeaderLabel(Bi("桌面动画与状态栏细节", "Home Screen & Status Bar"), symbol: "menubar.rectangle")
            } footer: {
                Text(Bi(
                    "修改完点击右上角「应用」并注销设备（Respring）生效。已剔除强制从右往左镜像排版、永久禁锁屏与屏蔽通知等易误触风险项。",
                    "Tap Apply and Respring to take effect. Dangerous RTL mirroring, permanent lock-disable, and notification-mute flags are intentionally excluded."
                ))
            }
        }
        .navigationTitle(Bi("液态玻璃与帧率浮窗", "Glass & Metal HUD"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await loadPreferencesState() }
                    } label: {
                        Label(Bi("重新读取当前配置", "Reload Live File"), systemImage: "arrow.clockwise")
                    }

                    if hasBackupOnDisk && isWritable {
                        Button(role: .destructive) {
                            confirmRestoreOriginalBackup()
                        } label: {
                            Label(Bi("一键恢复初始备份", "Restore Original Backup"), systemImage: "arrow.counterclockwise")
                        }
                    }
                } label: {
                    Label(Bi("更多", "More"), systemImage: "ellipsis.circle")
                }

                Button(pendingChangeCount > 0 ? Bi("应用 (\(pendingChangeCount))", "Apply (\(pendingChangeCount))") : Bi("应用", "Apply")) {
                    commitChanges()
                }
                .fontWeight(.semibold)
                .disabled(!isWritable || isLoading || pendingChangeCount == 0)
            }
        }
        .onAppear {
            if rawMutablePlist == nil && !isLoading {
                Task { await loadPreferencesState() }
            }
        }
    }

    @ViewBuilder
    private func specToggleRow(_ spec: GPToggleSpec) -> some View {
        Toggle(isOn: binding(for: spec)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Bi(spec.titleZH, spec.titleEN))
                    .font(.subheadline)
                Text(Bi(spec.subtitleZH, spec.subtitleEN))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!isWritable || isLoading)
    }

    private func isSpecActive(_ spec: GPToggleSpec, in dict: [String: Any]) -> Bool {
        guard let raw = dict[spec.key] else { return false }
        if let b = raw as? Bool {
            return b == spec.activeBoolValue
        }
        if let num = raw as? NSNumber {
            return num.boolValue == spec.activeBoolValue
        }
        return false
    }

    private func binding(for spec: GPToggleSpec) -> Binding<Bool> {
        Binding(
            get: {
                isSpecActive(spec, in: workingDict)
            },
            set: { turnOn in
                if turnOn {
                    workingDict[spec.key] = spec.activeBoolValue
                } else {
                    if let origVal = originalBackupDict[spec.key] {
                        workingDict[spec.key] = origVal
                    } else {
                        workingDict.removeValue(forKey: spec.key)
                    }
                }
            }
        )
    }

    // MARK: - Load / Backup / In-Place Binary Write

    private func loadPreferencesState() async {
        isLoading = true
        defer { isLoading = false }

        let dirGrant = await wq.grantAccessAsync(path: Self.prefsDirPath, requireWrite: true)
        var lastGrant = dirGrant
        if fm.fileExists(atPath: Self.prefsFilePath),
           !fm.isWritableFile(atPath: Self.prefsFilePath),
           !fm.isWritableFile(atPath: Self.prefsDirPath) {
            lastGrant = await wq.grantAccessAsync(path: Self.prefsFilePath, requireWrite: true)
        }

        let fileURL = URL(fileURLWithPath: Self.prefsFilePath)
        let readable = fm.isReadableFile(atPath: Self.prefsFilePath)
        let writable = fm.isWritableFile(atPath: Self.prefsFilePath) || fm.isWritableFile(atPath: Self.prefsDirPath)
        isWritable = readable && writable

        guard readable,
              let data = try? Data(contentsOf: fileURL),
              !data.isEmpty,
              let mutableObj = (try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil)) as? NSMutableDictionary else {
            statusNote = Bi(
                "读取 .GlobalPreferences.plist 失败（授权返回：\(lastGrant.1) · \(lastGrant.2)）",
                "Unable to read .GlobalPreferences.plist (code: \(lastGrant.1) · \(lastGrant.2))"
            )
            return
        }

        // Save immutable first-time backup + SHA-256
        if !fm.fileExists(atPath: Self.backupFileURL.path) {
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            try? data.write(to: Self.backupFileURL, options: .atomic)
            mgExcludeFromCloudBackup(Self.backupFileURL)
            try? Data(sha.utf8).write(to: Self.backupSHAURL, options: .atomic)
            mgExcludeFromCloudBackup(Self.backupSHAURL)
        }
        hasBackupOnDisk = fm.fileExists(atPath: Self.backupFileURL.path)

        if let bakData = try? Data(contentsOf: Self.backupFileURL),
           let bakDict = (try? PropertyListSerialization.propertyList(from: bakData, options: [], format: nil)) as? [String: Any] {
            originalBackupDict = bakDict
        } else {
            originalBackupDict = (mutableObj as? [String: Any]) ?? [:]
        }

        let swiftDict = (mutableObj as? [String: Any]) ?? [:]
        rawMutablePlist = mutableObj
        baselineDict = swiftDict
        workingDict = swiftDict
        if isWritable {
            statusNote = Bi(
                "已加载 \(swiftDict.count) 项系统全局键值\(hasBackupOnDisk ? " · 初始备份已锁定" : "")",
                "Loaded \(swiftDict.count) global preference entries\(hasBackupOnDisk ? " · backup saved" : "")"
            )
        } else {
            statusNote = Bi(
                "仅只读加载 \(swiftDict.count) 项键值（写入授权未通过：\(lastGrant.1) · \(lastGrant.2)）",
                "Read-only (\(swiftDict.count) entries; write grant failed: \(lastGrant.1) · \(lastGrant.2))"
            )
        }
    }

    private func commitChanges() {
        guard let baseMutable = rawMutablePlist,
              let candidate = baseMutable.mutableCopy() as? NSMutableDictionary else {
            return
        }

        for spec in allManagedSpecs {
            if let val = workingDict[spec.key] {
                if let b = val as? Bool {
                    candidate[spec.key] = b ? kCFBooleanTrue : kCFBooleanFalse
                } else {
                    candidate[spec.key] = val
                }
            } else {
                candidate.removeObject(forKey: spec.key)
            }
        }

        do {
            let binaryData = try PropertyListSerialization.data(fromPropertyList: candidate, format: .binary, options: 0)
            guard binaryData.count > 48,
                  (try? PropertyListSerialization.propertyList(from: binaryData, options: [], format: nil)) is NSDictionary else {
                throw NSError(domain: "Erosion.GP", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: Bi("序列化后的全局配置校验未通过，已中止写入", "Serialized binary plist validation failed")
                ])
            }

            let targetURL = URL(fileURLWithPath: Self.prefsFilePath)
            let wRes = writeFileAtomically(binaryData, to: targetURL)
            guard wRes.0 else {
                throw NSError(domain: "Erosion.GP", code: 2, userInfo: [NSLocalizedDescriptionKey: wRes.1])
            }

            // Readback verification
            let readback = try Data(contentsOf: targetURL)
            guard readback == binaryData else {
                throw NSError(domain: "Erosion.GP", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: Bi("磁盘读回数据不一致（可能被 cfprefsd 并发改写），请再试一次", "Readback mismatch (concurrent cfprefsd write); please retry")
                ])
            }

            rawMutablePlist = candidate
            let updatedSwift = (candidate as? [String: Any]) ?? workingDict
            baselineDict = updatedSwift
            workingDict = updatedSwift
            Haptic.shared.notify(.success)

            Alertinator.shared.alert(
                title: Bi("全局视觉与帧率配置已写入！", "Global Preferences Applied!"),
                body: Bi(
                    "建议立即注销主屏幕（Respring）使 SpringBoard 与 Metal HUD 新配置生效。",
                    "Respring now so SpringBoard and Metal HUD reload the updated preferences."
                ),
                actionLabel: Bi("立即注销", "Respring Now"),
                action: { mgr.shouldRespring = true }
            )
        } catch {
            Haptic.shared.notify(.error)
            Alertinator.shared.alert(
                title: Bi("写入全局偏好失败", "Write Failed"),
                body: error.localizedDescription
            )
        }
    }

    private func confirmRestoreOriginalBackup() {
        guard let bakData = try? Data(contentsOf: Self.backupFileURL),
              bakData.count > 48,
              (try? PropertyListSerialization.propertyList(from: bakData, options: [], format: nil)) is NSDictionary else {
            Alertinator.shared.alert(
                title: Bi("无法读取初始备份", "Backup Missing or Invalid"),
                body: Bi("未找到有效的 OriginalGlobalPreferences.plist。", "OriginalGlobalPreferences.plist could not be verified.")
            )
            return
        }

        if fm.fileExists(atPath: Self.backupSHAURL.path),
           let savedHexData = try? Data(contentsOf: Self.backupSHAURL),
           let savedHex = String(data: savedHexData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           savedHex.count == 64 {
            let actualHex = SHA256.hash(data: bakData).map { String(format: "%02x", $0) }.joined()
            if actualHex.caseInsensitiveCompare(savedHex) != .orderedSame {
                Alertinator.shared.alert(
                    title: Bi("备份 SHA-256 校验未通过", "Backup SHA-256 Mismatch"),
                    body: Bi("初始备份摘要不一致，已中止覆盖。", "SHA-256 digest mismatch; restore aborted.")
                )
                return
            }
        }

        Alertinator.shared.alert(
            title: Bi("恢复初始 .GlobalPreferences 备份？", "Restore Original GlobalPreferences?"),
            body: Bi(
                "将把全局液态玻璃、Metal HUD 与桌面状态栏微调全部还原为首次打开前的状态，并注销生效。",
                "Restores .GlobalPreferences.plist to its initial backed-up state and resprings."
            ),
            actionLabel: Bi("恢复并注销", "Restore & Respring"),
            action: {
                let targetURL = URL(fileURLWithPath: Self.prefsFilePath)
                let res = writeFileAtomically(bakData, to: targetURL)
                if res.0 {
                    Haptic.shared.notify(.success)
                    mgr.shouldRespring = true
                } else {
                    Haptic.shared.notify(.error)
                    Alertinator.shared.alert(title: Bi("还原失败", "Restore Failed"), body: res.1)
                }
            }
        )
    }
}
