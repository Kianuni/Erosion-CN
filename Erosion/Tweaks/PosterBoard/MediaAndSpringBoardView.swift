//
//  MediaAndSpringBoardView.swift
//  Erosion
//
//  Direct custom ringtone transcoder & writer (/private/var/mobile/Media/iTunes_Control/Ringtones)
//  and SpringBoard Home Screen icon layout snapshot manager (/private/var/mobile/Library/SpringBoard).
//

import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import CryptoKit
import Darwin

private enum MediaSBTab: String, CaseIterable, Identifiable {
    case ringtones
    case springboard

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ringtones:
            return Bi("原生铃声直写", "Custom Ringtones")
        case .springboard:
            return Bi("桌面布局快照", "Icon Layouts")
        }
    }
}

struct RegisteredRingtoneItem: Identifiable, Hashable {
    var id: String { fileName }
    let fileName: String
    let displayName: String
    let durationMs: Int
    let guid: String
    let pid: Int64
    let fileBytes: Int64
    let fileExists: Bool
}

struct SpringBoardLayoutSnapshot: Identifiable, Codable, Hashable {
    let id: String
    var name: String
    let fileName: String
    let createdAt: Date
    let pageCount: Int
    let dockCount: Int
    let sha256Hex: String
}

struct MediaAndSpringBoardView: View {
    @EnvironmentObject private var mgr: ErosionManager
    @State private var activeTab: MediaSBTab = .ringtones

    // Ringtone state
    @State private var isProbingMedia = false
    @State private var mediaWritable = false
    @State private var mediaStatusNote = ""
    @State private var ringtones: [RegisteredRingtoneItem] = []
    @State private var showAudioImporter = false
    @State private var stagedSourceURL: URL?
    @State private var stagedSourceCleanupURL: URL?
    @State private var stagedToneName = ""
    @State private var stagedTotalDuration: Double = 0
    @State private var stagedStartSeconds: Double = 0
    @State private var stagedClipDuration: Double = 30
    @State private var isTranscoding = false
    @State private var playingFileName: String?
    @State private var audioPlayer: AVAudioPlayer?

    // SpringBoard layout state
    @State private var isProbingSB = false
    @State private var sbReadable = false
    @State private var sbWritable = false
    @State private var sbStatusNote = ""
    @State private var livePageCount = 0
    @State private var liveDockCount = 0
    @State private var snapshots: [SpringBoardLayoutSnapshot] = []
    @State private var newSnapshotName = ""
    @State private var showLayoutImporter = false

    private static let mediaRootPath = "/private/var/mobile/Media"
    private static let ringtonesDirPath = "/private/var/mobile/Media/iTunes_Control/Ringtones"
    private static let iTunesDirPath = "/private/var/mobile/Media/iTunes_Control/iTunes"
    private static let ringtonesPlistPath = "/private/var/mobile/Media/iTunes_Control/iTunes/Ringtones.plist"

    private static let springBoardDirPath = "/private/var/mobile/Library/SpringBoard"
    private static let iconStatePath = "/private/var/mobile/Library/SpringBoard/IconState.plist"
    private static let desiredIconStatePath = "/private/var/mobile/Library/SpringBoard/DesiredIconState.plist"

    private static var layoutsVaultDir: URL {
        URL.documentsDirectory.appendingPathComponent("SpringBoardLayouts", isDirectory: true)
    }
    private static var layoutsManifestURL: URL {
        layoutsVaultDir.appendingPathComponent("manifest.json")
    }
    private static var preSwitchBackupURL: URL {
        layoutsVaultDir.appendingPathComponent("AutoBackup_BeforeSwitch.plist")
    }

    var body: some View {
        List {
            Section {
                Picker(Bi("功能模块", "Mode"), selection: $activeTab) {
                    ForEach(MediaSBTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                .listRowBackground(Color.clear)
            }

            switch activeTab {
            case .ringtones:
                ringtonesSections
            case .springboard:
                springBoardSections
            }
        }
        .navigationTitle(Bi("原生铃声与桌面布局", "Ringtones & Icon Layouts"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    if activeTab == .ringtones {
                        Task { await refreshRingtoneEnvironment() }
                    } else {
                        Task { await refreshSpringBoardEnvironment() }
                    }
                } label: {
                    Label(Bi("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }
                .disabled(isProbingMedia || isProbingSB || isTranscoding)

                Button {
                    stopAudioPlayback()
                    mgr.shouldRespring = true
                } label: {
                    Label(Bi("注销", "Respring"), systemImage: "sparkles")
                }
            }
        }
        .fileImporter(
            isPresented: $showAudioImporter,
            allowedContentTypes: [.audio, .mpeg4Audio, .mp3, .wav, .aiff, .movie, .mpeg4Movie, .quickTimeMovie],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let first = urls.first else { return }
                Task { await stageImportedMedia(from: first) }
            case .failure(let err):
                Alertinator.shared.alert(
                    title: Bi("读取音频失败", "Import Failed"),
                    body: err.localizedDescription
                )
            }
        }
        .fileImporter(
            isPresented: $showLayoutImporter,
            allowedContentTypes: [.propertyList],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let first = urls.first else { return }
                importExternalLayoutPlist(from: first)
            case .failure(let err):
                Alertinator.shared.alert(
                    title: Bi("导入布局失败", "Import Failed"),
                    body: err.localizedDescription
                )
            }
        }
        .onChange(of: activeTab) {
            stopAudioPlayback()
            if activeTab == .springboard && !sbReadable && !isProbingSB {
                Task { await refreshSpringBoardEnvironment() }
            }
        }
        .onAppear {
            loadSavedSnapshotsManifest()
            if !mediaWritable && ringtones.isEmpty && !isProbingMedia {
                Task { await refreshRingtoneEnvironment() }
            }
        }
        .onDisappear {
            stopAudioPlayback()
        }
    }

    // MARK: - Ringtone Sections

    @ViewBuilder
    private var ringtonesSections: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: mediaWritable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(mediaWritable ? .green : .orange)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mediaWritable
                         ? Bi("已获取 /var/mobile/Media 原生铃声库读写权限", "/var/mobile/Media ringtone directory writable")
                         : Bi("当前沙盒仅支持离线转码导出 .m4r", "Read-only sandbox: transcode & export .m4r mode"))
                        .font(.subheadline.weight(.semibold))
                    Text(mediaStatusNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isProbingMedia {
                    ProgressView()
                }
            }
            .padding(.vertical, 2)

            Button {
                showAudioImporter = true
            } label: {
                Label(
                    Bi("选择音频或视频文件制作铃声…", "Select Audio or Video File..."),
                    systemImage: "music.note.plus"
                )
                .fontWeight(.semibold)
            }
            .disabled(isTranscoding)
        } header: {
            HeaderLabel(Bi("免电脑制作与直写", "Direct Ringtone Maker"), symbol: "bell.and.waves.left.and.right.fill")
        } footer: {
            Text(Bi(
                "支持导入 MP3 / M4A / WAV / FLAC 或 MP4 / MOV 视频伴音，自动裁剪并编码为系统标准 AAC (.m4r ≤ 38 秒)。直写后可在「设置 → 声效与触感 → 电话铃声」直接选用；若列表未即时刷新，点右上角注销一次即可。",
                "Imports MP3/M4A/WAV/FLAC or video audio, trims to ≤38s Apple AAC (.m4r), and registers directly into iTunes_Control/iTunes/Ringtones.plist. Respring if Settings → Sounds & Haptics does not refresh immediately."
            ))
        }

        if stagedSourceURL != nil {
            Section {
                HStack {
                    Text(Bi("铃声名称", "Ringtone Name"))
                    Spacer()
                    TextField(Bi("输入显示名称", "Enter display title"), text: $stagedToneName)
                        .multilineTextAlignment(.trailing)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(Bi("起始位置", "Start Offset"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.1f s / %.1f s", stagedStartSeconds, stagedTotalDuration))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if stagedTotalDuration > 2 {
                        Slider(
                            value: $stagedStartSeconds,
                            in: 0...max(0.1, stagedTotalDuration - 1.0),
                            step: 0.5
                        )
                        .onChange(of: stagedStartSeconds) {
                            let maxAllowed = min(38.0, max(1.0, stagedTotalDuration - stagedStartSeconds))
                            if stagedClipDuration > maxAllowed {
                                stagedClipDuration = maxAllowed
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    let maxClip = min(38.0, max(1.0, stagedTotalDuration - stagedStartSeconds))
                    HStack {
                        Text(Bi("截取时长（上限 38 秒）", "Clip Length (max 38s)"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.1f s", min(stagedClipDuration, maxClip)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                    if maxClip > 1.5 {
                        Slider(
                            value: $stagedClipDuration,
                            in: 1.0...maxClip,
                            step: 0.5
                        )
                    }
                }

                if mediaWritable {
                    Button {
                        Task { await transcodeAndInstallRingtone(directInstall: true) }
                    } label: {
                        HStack {
                            if isTranscoding {
                                ProgressView()
                                    .padding(.trailing, 4)
                            }
                            Label(
                                Bi("一键转码并直写进系统铃声库", "Transcode & Install to System Ringtones"),
                                systemImage: "arrow.down.doc.fill"
                            )
                            .fontWeight(.semibold)
                        }
                    }
                    .disabled(isTranscoding || stagedToneName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Button {
                    Task { await transcodeAndInstallRingtone(directInstall: false) }
                } label: {
                    Label(
                        Bi("仅转码并导出 .m4r 文件", "Transcode & Export .m4r File Only"),
                        systemImage: "square.and.arrow.up"
                    )
                }
                .disabled(isTranscoding || stagedToneName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                HeaderLabel(Bi("裁剪与编码配置", "Trim & Encode"), symbol: "scissors")
            }
        }

        Section {
            if ringtones.isEmpty {
                Text(Bi("系统自定义铃声库当前为空", "No custom ringtones registered in Ringtones.plist"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(ringtones) { item in
                    HStack(spacing: 10) {
                        Button {
                            togglePlayback(for: item)
                        } label: {
                            Image(systemName: playingFileName == item.fileName ? "stop.circle.fill" : "play.circle.fill")
                                .font(.title2)
                                .foregroundStyle(item.fileExists ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(!item.fileExists)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.displayName)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(String(format: "%.1f s", Double(item.durationMs) / 1000.0))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.blue)
                                Text("· \(item.fileName)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                if item.fileExists {
                                    Text("· \(AppContainerDirectoryHelper.formatBytes(item.fileBytes))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(Bi("· 音频缺失", "· Missing file"))
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                        Spacer()

                        if item.fileExists {
                            Button {
                                exportExistingRingtone(item)
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.subheadline)
                            }
                            .buttonStyle(.borderless)
                        }

                        if mediaWritable {
                            Button(role: .destructive) {
                                confirmDeleteRingtone(item)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.subheadline)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            HeaderLabel(Bi("已写入自定义铃声 (\(ringtones.count))", "Installed Custom Ringtones (\(ringtones.count))"), symbol: "music.quarternote.3")
        }
    }

    // MARK: - SpringBoard Sections

    @ViewBuilder
    private var springBoardSections: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: sbWritable ? "checkmark.circle.fill" : (sbReadable ? "eye.circle.fill" : "lock.circle.fill"))
                    .foregroundStyle(sbWritable ? .green : (sbReadable ? .blue : .orange))
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sbWritable
                         ? Bi("已获取 SpringBoard 桌面布局读写权限", "SpringBoard layout plist read/write ready")
                         : (sbReadable
                            ? Bi("当前仅可只读备份桌面布局", "SpringBoard layout read-only")
                            : Bi("当前系统沙盒未开放 SpringBoard 目录", "SpringBoard directory not accessible")))
                        .font(.subheadline.weight(.semibold))
                    Text(sbStatusNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isProbingSB {
                    ProgressView()
                }
            }
            .padding(.vertical, 2)

            if sbReadable {
                HStack {
                    Text(Bi("快照名称", "Snapshot Title"))
                    Spacer()
                    TextField(Bi("如：日常主力 / 极简工作", "e.g. Daily / Minimal Work"), text: $newSnapshotName)
                        .multilineTextAlignment(.trailing)
                }

                Button {
                    saveCurrentSpringBoardSnapshot()
                } label: {
                    Label(
                        Bi("将当前桌面图标排版存为新快照", "Save Current Home Screen Layout"),
                        systemImage: "plus.square.on.square"
                    )
                    .fontWeight(.semibold)
                }

                Button {
                    showLayoutImporter = true
                } label: {
                    Label(
                        Bi("导入外部 IconState.plist 快照…", "Import External IconState.plist..."),
                        systemImage: "square.and.arrow.down"
                    )
                }
            }
        } header: {
            HeaderLabel(Bi("主屏幕图标布局快照", "Home Screen Layout Snapshots"), symbol: "apps.iphone")
        } footer: {
            Text(Bi(
                "完整保存桌面分页、文件夹归类与底部 Dock 栏排列（IconState.plist）。切换布局前会自动备份当前状态，写入后点击注销即可秒切整套桌面。",
                "Snapshots full Home Screen pages, folders, and Dock items (IconState.plist). Automatically backs up your active layout before switching; respring to apply."
            ))
        }

        if fm.fileExists(atPath: Self.preSwitchBackupURL.path) && sbWritable {
            Section {
                Button {
                    restorePreSwitchBackup()
                } label: {
                    Label(
                        Bi("一键撤回：恢复上次切换前的桌面排版", "Undo: Restore Pre-Switch Layout Backup"),
                        systemImage: "arrow.uturn.backward.circle.fill"
                    )
                    .foregroundStyle(.orange)
                }
            }
        }

        Section {
            if snapshots.isEmpty {
                Text(Bi("暂未保存任何桌面布局快照", "No saved Home Screen layout snapshots yet"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshots) { snap in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(snap.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(Bi(
                                "\(snap.pageCount) 页桌面 · Dock \(snap.dockCount) 项 · \(Self.shortDateFormatter.string(from: snap.createdAt))",
                                "\(snap.pageCount) page(s) · Dock \(snap.dockCount) · \(Self.shortDateFormatter.string(from: snap.createdAt))"
                            ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            Text("SHA-256: \(String(snap.sha256Hex.prefix(12)))…")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()

                        Button {
                            let url = Self.layoutsVaultDir.appendingPathComponent(snap.fileName)
                            if fm.fileExists(atPath: url.path) {
                                presentShareSheet(with: url)
                            }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderless)

                        if sbWritable {
                            Button {
                                confirmApplySnapshot(snap)
                            } label: {
                                Text(Bi("切换", "Apply"))
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }

                        Button(role: .destructive) {
                            deleteSnapshot(snap)
                        } label: {
                            Image(systemName: "trash")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            HeaderLabel(Bi("已保存桌面快照 (\(snapshots.count))", "Saved Layout Snapshots (\(snapshots.count))"), symbol: "tray.full.fill")
        }
    }

    // MARK: - Ringtone Logic

    private static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df
    }()

    private func refreshRingtoneEnvironment() async {
        isProbingMedia = true
        let res = await wq.grantAccessAsync(path: Self.mediaRootPath, requireWrite: true)
        if !fm.isWritableFile(atPath: Self.mediaRootPath) {
            if fm.fileExists(atPath: Self.ringtonesDirPath) {
                _ = await wq.grantAccessAsync(path: Self.ringtonesDirPath, requireWrite: true)
            }
            if fm.fileExists(atPath: Self.iTunesDirPath) {
                _ = await wq.grantAccessAsync(path: Self.iTunesDirPath, requireWrite: true)
            }
        }
        let writable = fm.isWritableFile(atPath: Self.mediaRootPath) || fm.isWritableFile(atPath: Self.ringtonesDirPath)
        mediaWritable = writable
        if writable {
            mediaStatusNote = Bi(
                "路径：/var/mobile/Media/iTunes_Control/Ringtones",
                "Path: /var/mobile/Media/iTunes_Control/Ringtones"
            )
        } else {
            mediaStatusNote = Bi(
                "未能获取 /var/mobile/Media 写入权限（返回码：\(res.1) · \(res.2)）",
                "Could not obtain /var/mobile/Media write access (code: \(res.1) · \(res.2))"
            )
        }
        loadInstalledRingtones()
        isProbingMedia = false
    }

    private func loadInstalledRingtones() {
        guard fm.isReadableFile(atPath: Self.ringtonesPlistPath),
              let data = try? Data(contentsOf: URL(fileURLWithPath: Self.ringtonesPlistPath)),
              let root = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let tonesMap = root["Ringtones"] as? [String: [String: Any]] else {
            ringtones = []
            return
        }

        var list: [RegisteredRingtoneItem] = []
        for (fileName, info) in tonesMap {
            let name = (info["Name"] as? String) ?? fileName
            let durMs = (info["Total Time"] as? NSNumber)?.intValue ?? 0
            let guid = (info["GUID"] as? String) ?? ""
            let pid = (info["PID"] as? NSNumber)?.int64Value ?? 0
            let filePath = (Self.ringtonesDirPath as NSString).appendingPathComponent(fileName)
            var st = stat()
            let exists = (lstat(filePath, &st) == 0) && ((st.st_mode & S_IFMT) == S_IFREG)
            let bytes = exists ? Int64(st.st_size) : 0
            list.append(RegisteredRingtoneItem(
                fileName: fileName,
                displayName: name,
                durationMs: durMs,
                guid: guid,
                pid: pid,
                fileBytes: bytes,
                fileExists: exists
            ))
        }
        ringtones = list.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private func stageImportedMedia(from externalURL: URL) async {
        let scoped = externalURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { externalURL.stopAccessingSecurityScopedResource() }
        }
        if let oldTemp = stagedSourceCleanupURL {
            try? fm.removeItem(at: oldTemp)
            stagedSourceCleanupURL = nil
        }

        let ext = externalURL.pathExtension.isEmpty ? "m4a" : externalURL.pathExtension
        let localCopy = URL.temporaryDirectory.appendingPathComponent("ErosionToneSrc_\(UUID().uuidString).\(ext)")
        do {
            try fm.copyItem(at: externalURL, to: localCopy)
            let asset = AVURLAsset(url: localCopy)
            let cmDur = try await asset.load(.duration)
            let seconds = CMTimeGetSeconds(cmDur)
            guard seconds.isFinite && seconds >= 0.5 else {
                try? fm.removeItem(at: localCopy)
                Alertinator.shared.alert(
                    title: Bi("无效音频时长", "Invalid Media Duration"),
                    body: Bi("所选文件不包含有效音轨或时长过短。", "Selected file has no valid audio track or is too short.")
                )
                return
            }
            stagedSourceURL = localCopy
            stagedSourceCleanupURL = localCopy
            let rawBase = externalURL.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            stagedToneName = rawBase.isEmpty ? Bi("自定义铃声", "Custom Ringtone") : rawBase
            stagedTotalDuration = seconds
            stagedStartSeconds = 0
            stagedClipDuration = min(30.0, min(38.0, seconds))
        } catch {
            try? fm.removeItem(at: localCopy)
            Alertinator.shared.alert(
                title: Bi("载入媒体失败", "Failed to Load Media"),
                body: error.localizedDescription
            )
        }
    }

    private func transcodeAndInstallRingtone(directInstall: Bool) async {
        guard let srcURL = stagedSourceURL else { return }
        let title = stagedToneName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }

        let clipLen = min(38.0, max(1.0, min(stagedClipDuration, stagedTotalDuration - stagedStartSeconds)))
        isTranscoding = true
        defer { isTranscoding = false }

        let tempM4A = URL.temporaryDirectory.appendingPathComponent("ErosionToneOut_\(UUID().uuidString).m4a")
        defer { try? fm.removeItem(at: tempM4A) }

        do {
            let asset = AVURLAsset(url: srcURL)
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                throw NSError(domain: "Erosion.Tone", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: Bi("无法初始化系统 AAC 音频编码器", "Unable to initialize Apple M4A encoder")
                ])
            }
            let startCM = CMTime(seconds: stagedStartSeconds, preferredTimescale: 600)
            let durCM = CMTime(seconds: clipLen, preferredTimescale: 600)
            session.timeRange = CMTimeRange(start: startCM, duration: durCM)
            try await session.export(to: tempM4A, as: .m4a)

            let m4rData = try Data(contentsOf: tempM4A)
            guard m4rData.count > 256 else {
                throw NSError(domain: "Erosion.Tone", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: Bi("转码产物为空，请检查源文件是否包含音轨", "Encoded audio output is empty")
                ])
            }

            if !directInstall {
                let safeExportName = title.replacingOccurrences(of: "/", with: "_")
                let shareURL = URL.temporaryDirectory.appendingPathComponent("\(safeExportName).m4r")
                try? fm.removeItem(at: shareURL)
                try m4rData.write(to: shareURL, options: .atomic)
                Haptic.shared.notify(.success)
                presentShareSheet(with: shareURL)
                return
            }

            // Direct install into /private/var/mobile/Media/iTunes_Control/Ringtones
            try fm.createDirectory(atPath: Self.ringtonesDirPath, withIntermediateDirectories: true)
            try fm.createDirectory(atPath: Self.iTunesDirPath, withIntermediateDirectories: true)

            var rootDict: [String: Any] = [:]
            var tonesMap: [String: [String: Any]] = [:]
            let plistURL = URL(fileURLWithPath: Self.ringtonesPlistPath)
            if fm.fileExists(atPath: Self.ringtonesPlistPath),
               let existingData = try? Data(contentsOf: plistURL),
               let parsed = (try? PropertyListSerialization.propertyList(from: existingData, options: [], format: nil)) as? [String: Any] {
                let firstBackup = URL.documentsDirectory.appendingPathComponent("OriginalRingtonesBackup.plist")
                if !fm.fileExists(atPath: firstBackup.path) {
                    try? existingData.write(to: firstBackup, options: .atomic)
                    mgExcludeFromCloudBackup(firstBackup)
                }
                rootDict = parsed
                tonesMap = (parsed["Ringtones"] as? [String: [String: Any]]) ?? [:]
            }

            let fileName = Self.generateUniqueFourLetterM4RName(existingKeys: Set(tonesMap.keys))
            let destAudioURL = URL(fileURLWithPath: Self.ringtonesDirPath).appendingPathComponent(fileName)
            try m4rData.write(to: destAudioURL, options: .atomic)
            _ = chmod(destAudioURL.path, 0o644)

            let guidHex = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).uppercased()
            let randomPID = Int64(UInt64.random(in: 100_000_000_000_000_000...Int64.max.magnitude))
            let durationMs = Int( (clipLen * 1000.0).rounded() )

            tonesMap[fileName] = [
                "GUID": String(guidHex),
                "Name": title,
                "Total Time": durationMs,
                "PID": randomPID,
                "Protected Content": false
            ]
            rootDict["Ringtones"] = tonesMap

            let updatedPlistData = try PropertyListSerialization.data(fromPropertyList: rootDict, format: .binary, options: 0)
            if fm.fileExists(atPath: Self.ringtonesPlistPath) {
                let wRes = writeFileAtomically(updatedPlistData, to: plistURL)
                if !wRes.0 {
                    try updatedPlistData.write(to: plistURL, options: .atomic)
                }
            } else {
                try updatedPlistData.write(to: plistURL, options: .atomic)
                _ = chmod(Self.ringtonesPlistPath, 0o644)
            }

            loadInstalledRingtones()
            Haptic.shared.notify(.success)
            Alertinator.shared.alert(
                title: Bi("铃声已写入系统铃声库！", "Ringtone Installed!"),
                body: Bi(
                    "已将「\(title)」(\(fileName)) 注册至原生铃声列表。\n\n前往「设置 → 声效与触感 → 电话铃声」即可选用；若列表未立即显示，可点击立即注销刷新。",
                    "\"\(title)\" (\(fileName)) has been written to Ringtones.plist.\n\nOpen Settings → Sounds & Haptics → Ringtone to select it, or respring if it does not appear immediately."
                ),
                actionLabel: Bi("立即注销刷新", "Respring Now"),
                action: { mgr.shouldRespring = true }
            )
        } catch {
            Haptic.shared.notify(.error)
            Alertinator.shared.alert(
                title: Bi("制作或写入铃声失败", "Ringtone Install Failed"),
                body: error.localizedDescription
            )
        }
    }

    private static func generateUniqueFourLetterM4RName(existingKeys: Set<String>) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        for _ in 0..<500 {
            let code = String((0..<4).map { _ in letters.randomElement()! })
            let candidate = "\(code).m4r"
            let path = (ringtonesDirPath as NSString).appendingPathComponent(candidate)
            if !existingKeys.contains(candidate) && !fm.fileExists(atPath: path) {
                return candidate
            }
        }
        return "ER\(Int.random(in: 10...99)).m4r"
    }

    private func togglePlayback(for item: RegisteredRingtoneItem) {
        if playingFileName == item.fileName {
            stopAudioPlayback()
            return
        }
        stopAudioPlayback()
        let audioURL = URL(fileURLWithPath: Self.ringtonesDirPath).appendingPathComponent(item.fileName)
        do {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: audioURL)
            player.prepareToPlay()
            player.play()
            audioPlayer = player
            playingFileName = item.fileName
        } catch {
            Alertinator.shared.alert(
                title: Bi("试听失败", "Playback Failed"),
                body: error.localizedDescription
            )
        }
    }

    private func stopAudioPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        playingFileName = nil
    }

    private func exportExistingRingtone(_ item: RegisteredRingtoneItem) {
        let src = URL(fileURLWithPath: Self.ringtonesDirPath).appendingPathComponent(item.fileName)
        let safeName = item.displayName.replacingOccurrences(of: "/", with: "_")
        let temp = URL.temporaryDirectory.appendingPathComponent("\(safeName).m4r")
        try? fm.removeItem(at: temp)
        if (try? fm.copyItem(at: src, to: temp)) != nil {
            presentShareSheet(with: temp)
        }
    }

    private func confirmDeleteRingtone(_ item: RegisteredRingtoneItem) {
        Alertinator.shared.alert(
            title: Bi("移除自定义铃声？", "Remove Custom Ringtone?"),
            body: Bi("将从系统铃声列表中移除「\(item.displayName)」并删除 \(item.fileName)。", "Removes \"\(item.displayName)\" (\(item.fileName)) from system ringtones."),
            actionLabel: Bi("确认移除", "Remove"),
            action: {
                stopAudioPlayback()
                let plistURL = URL(fileURLWithPath: Self.ringtonesPlistPath)
                if let data = try? Data(contentsOf: plistURL),
                   var root = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                   var tonesMap = root["Ringtones"] as? [String: [String: Any]] {
                    tonesMap.removeValue(forKey: item.fileName)
                    root["Ringtones"] = tonesMap
                    if let outData = try? PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0) {
                        let wRes = writeFileAtomically(outData, to: plistURL)
                        if !wRes.0 {
                            try? outData.write(to: plistURL, options: .atomic)
                        }
                    }
                }
                let audioURL = URL(fileURLWithPath: Self.ringtonesDirPath).appendingPathComponent(item.fileName)
                try? fm.removeItem(at: audioURL)
                loadInstalledRingtones()
                Haptic.shared.play(.soft)
            }
        )
    }

    // MARK: - SpringBoard Layout Snapshot Logic

    private func refreshSpringBoardEnvironment() async {
        isProbingSB = true
        let res = await wq.grantAccessAsync(path: Self.springBoardDirPath, requireWrite: true)
        if fm.fileExists(atPath: Self.iconStatePath),
           !fm.isWritableFile(atPath: Self.iconStatePath),
           !fm.isWritableFile(atPath: Self.springBoardDirPath) {
            _ = await wq.grantAccessAsync(path: Self.iconStatePath, requireWrite: true)
        }
        sbReadable = fm.isReadableFile(atPath: Self.iconStatePath)
        sbWritable = fm.isWritableFile(atPath: Self.iconStatePath) || fm.isWritableFile(atPath: Self.springBoardDirPath)

        if sbReadable,
           let data = try? Data(contentsOf: URL(fileURLWithPath: Self.iconStatePath)),
           let summary = Self.parseIconStateCounts(from: data) {
            livePageCount = summary.pages
            liveDockCount = summary.dock
            sbStatusNote = Bi(
                "当前桌面：\(summary.pages) 页主屏幕 · 底部 Dock \(summary.dock) 项",
                "Active layout: \(summary.pages) page(s) · Dock \(summary.dock) item(s)"
            )
        } else {
            sbStatusNote = Bi(
                "无法读取 IconState.plist（授权返回：\(res.1)，该目录在部分系统版本受沙盒限制）",
                "Cannot read IconState.plist (grant code: \(res.1))"
            )
        }
        isProbingSB = false
    }

    private static func parseIconStateCounts(from data: Data) -> (pages: Int, dock: Int)? {
        guard data.count > 64,
              let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else {
            return nil
        }
        let pages = (dict["iconLists"] as? [Any])?.count ?? 0
        let dock = (dict["buttonBar"] as? [Any])?.count ?? 0
        guard pages > 0 || dock > 0 else { return nil }
        return (pages, dock)
    }

    private func loadSavedSnapshotsManifest() {
        try? fm.createDirectory(at: Self.layoutsVaultDir, withIntermediateDirectories: true)
        mgExcludeFromCloudBackup(Self.layoutsVaultDir)
        guard let data = try? Data(contentsOf: Self.layoutsManifestURL),
              let decoded = try? JSONDecoder().decode([SpringBoardLayoutSnapshot].self, from: data) else {
            snapshots = []
            return
        }
        snapshots = decoded.filter {
            fm.fileExists(atPath: Self.layoutsVaultDir.appendingPathComponent($0.fileName).path)
        }
    }

    private func persistSnapshotsManifest() {
        if let data = try? JSONEncoder().encode(snapshots) {
            try? data.write(to: Self.layoutsManifestURL, options: .atomic)
            mgExcludeFromCloudBackup(Self.layoutsManifestURL)
        }
    }

    private func saveCurrentSpringBoardSnapshot() {
        guard let liveData = try? Data(contentsOf: URL(fileURLWithPath: Self.iconStatePath)),
              let summary = Self.parseIconStateCounts(from: liveData) else {
            Alertinator.shared.alert(
                title: Bi("读取桌面布局失败", "Read Failed"),
                body: Bi("无法读取或校验当前系统的 IconState.plist。", "Unable to read or validate live IconState.plist.")
            )
            return
        }

        let trimmed = newSnapshotName.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty
            ? Bi("桌面快照 \(snapshots.count + 1)", "Layout \(snapshots.count + 1)")
            : trimmed
        let id = UUID().uuidString
        let fileName = "IconState_\(id.prefix(8)).plist"
        let destURL = Self.layoutsVaultDir.appendingPathComponent(fileName)

        do {
            try fm.createDirectory(at: Self.layoutsVaultDir, withIntermediateDirectories: true)
            try liveData.write(to: destURL, options: .atomic)
            mgExcludeFromCloudBackup(destURL)
            let sha = SHA256.hash(data: liveData).map { String(format: "%02x", $0) }.joined()
            let item = SpringBoardLayoutSnapshot(
                id: id,
                name: title,
                fileName: fileName,
                createdAt: Date(),
                pageCount: summary.pages,
                dockCount: summary.dock,
                sha256Hex: sha
            )
            snapshots.insert(item, at: 0)
            persistSnapshotsManifest()
            newSnapshotName = ""
            Haptic.shared.notify(.success)
        } catch {
            Alertinator.shared.alert(
                title: Bi("保存快照失败", "Save Failed"),
                body: error.localizedDescription
            )
        }
    }

    private func importExternalLayoutPlist(from externalURL: URL) {
        let scoped = externalURL.startAccessingSecurityScopedResource()
        defer { if scoped { externalURL.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: externalURL)
            guard let summary = Self.parseIconStateCounts(from: data) else {
                throw NSError(domain: "Erosion.SB", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: Bi("所选文件不是合法的 SpringBoard IconState.plist（缺少 iconLists / buttonBar 结构）", "Selected plist is not a valid SpringBoard IconState.plist")
                ])
            }
            let id = UUID().uuidString
            let fileName = "IconState_\(id.prefix(8)).plist"
            let destURL = Self.layoutsVaultDir.appendingPathComponent(fileName)
            try fm.createDirectory(at: Self.layoutsVaultDir, withIntermediateDirectories: true)
            try data.write(to: destURL, options: .atomic)
            mgExcludeFromCloudBackup(destURL)
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let baseName = externalURL.deletingPathExtension().lastPathComponent
            snapshots.insert(SpringBoardLayoutSnapshot(
                id: id,
                name: baseName.isEmpty ? Bi("导入布局", "Imported Layout") : baseName,
                fileName: fileName,
                createdAt: Date(),
                pageCount: summary.pages,
                dockCount: summary.dock,
                sha256Hex: sha
            ), at: 0)
            persistSnapshotsManifest()
            Haptic.shared.notify(.success)
        } catch {
            Alertinator.shared.alert(
                title: Bi("导入桌面快照失败", "Import Failed"),
                body: error.localizedDescription
            )
        }
    }

    private func confirmApplySnapshot(_ snap: SpringBoardLayoutSnapshot) {
        let fileURL = Self.layoutsVaultDir.appendingPathComponent(snap.fileName)
        guard let snapData = try? Data(contentsOf: fileURL),
              Self.parseIconStateCounts(from: snapData) != nil else {
            Alertinator.shared.alert(
                title: Bi("快照校验失败", "Snapshot Invalid"),
                body: Bi("快照文件不存在或结构已损坏，已阻止写入。", "Snapshot file is missing or corrupted.")
            )
            return
        }
        let actualSHA = SHA256.hash(data: snapData).map { String(format: "%02x", $0) }.joined()
        guard actualSHA.caseInsensitiveCompare(snap.sha256Hex) == .orderedSame else {
            Alertinator.shared.alert(
                title: Bi("SHA-256 校验未通过", "SHA-256 Mismatch"),
                body: Bi("快照摘要不一致，已拦截写入以保护桌面状态。", "Snapshot SHA-256 digest mismatch; write aborted.")
            )
            return
        }

        Alertinator.shared.alert(
            title: Bi("切换为「\(snap.name)」桌面布局？", "Apply \"\(snap.name)\" Layout?"),
            body: Bi(
                "切换前将自动备份你当前的桌面排版，随后原位写入 IconState.plist 并注销设备生效。",
                "Your current Home Screen layout will be backed up automatically before writing IconState.plist and respringing."
            ),
            actionLabel: Bi("写入并注销", "Apply & Respring"),
            action: {
                applyIconStateData(snapData, backupCurrentFirst: true)
            }
        )
    }

    private func restorePreSwitchBackup() {
        guard let data = try? Data(contentsOf: Self.preSwitchBackupURL),
              Self.parseIconStateCounts(from: data) != nil else {
            return
        }
        applyIconStateData(data, backupCurrentFirst: false)
    }

    private func applyIconStateData(_ data: Data, backupCurrentFirst: Bool) {
        let iconURL = URL(fileURLWithPath: Self.iconStatePath)
        if backupCurrentFirst, let curData = try? Data(contentsOf: iconURL), Self.parseIconStateCounts(from: curData) != nil {
            try? curData.write(to: Self.preSwitchBackupURL, options: .atomic)
            mgExcludeFromCloudBackup(Self.preSwitchBackupURL)
        }

        let res = writeFileAtomically(data, to: iconURL)
        guard res.0 else {
            Haptic.shared.notify(.error)
            Alertinator.shared.alert(
                title: Bi("写入桌面布局失败", "Write Failed"),
                body: res.1
            )
            return
        }

        let desiredURL = URL(fileURLWithPath: Self.desiredIconStatePath)
        if fm.fileExists(atPath: desiredURL.path) {
            _ = writeFileAtomically(data, to: desiredURL)
        }

        Haptic.shared.notify(.success)
        mgr.shouldRespring = true
    }

    private func deleteSnapshot(_ snap: SpringBoardLayoutSnapshot) {
        let fileURL = Self.layoutsVaultDir.appendingPathComponent(snap.fileName)
        try? fm.removeItem(at: fileURL)
        snapshots.removeAll { $0.id == snap.id }
        persistSnapshotsManifest()
        Haptic.shared.play(.soft)
    }
}
