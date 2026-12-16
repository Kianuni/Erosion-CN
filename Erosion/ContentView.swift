//
//  ContentView.swift
//  Erosion
//
//  Created by lunginspector on 8/14/26.
//

import SwiftUI


struct ContentView: View {
    @AppStorage("ogMachineName") var ogMachineName = ""
    @EnvironmentObject var mgr: ErosionManager
    @ObservedObject private var stagingVault = APFSStagingVault.shared
    @State private var showSettings = false
    
    var body: some View {
        NavigationStack {
            List {
                if isWorseQueryPatchedOS() {
                    Section {
                        CompactAlert(
                            title: Bi("当前系统不支持", "Unsupported iOS Version"),
                            symbol: "exclamationmark.octagon.fill",
                            text: Bi(
                                "iOS 27.3 beta 2+（及 26.7.3+）已修复沙盒漏洞，最高支持至 iOS 27.3 beta 1（推荐 27.2.1）。",
                                "iOS 27.3 beta 2+ (and 26.7.3+) patched the sandbox exploit. Supported up to iOS 27.3 beta 1 (27.2.1 recommended)."
                            ),
                            color: .red
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                }

                if isRunningInLiveContainer() {
                    Section {
                        CompactAlert(
                            title: Bi("运行于 LiveContainer", "Running in LiveContainer"),
                            symbol: "shippingbox.circle.fill",
                            text: Bi(
                                "若遇到授权失败，请在 LiveContainer 设置中检查宿主 App Group，或改为独立侧载。",
                                "If authorization fails, verify host App Group settings in LiveContainer or install standalone."
                            ),
                            color: .orange
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                }

                if stagingVault.activeStagedItemsCount > 0 {
                    Section {
                        CompactAlert(
                            title: Bi(
                                "暂存舱有 \(stagingVault.activeStagedItemsCount) 份待还原数据",
                                "\(stagingVault.activeStagedItemsCount) Snapshot(s) Awaiting Restore"
                            ),
                            symbol: "externaldrive.badge.exclamationmark",
                            text: Bi(
                                "完成还原前请勿卸载本应用。",
                                "Do not uninstall Erosion before restoring your staged app data."
                            ),
                            color: .orange
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)

                        NavigationLink(destination: AppDataBackupView()) {
                            Label(
                                Bi("前往存档管理还原", "Open Save Manager to Restore"),
                                systemImage: "bolt.shield.fill"
                            )
                            .foregroundStyle(.orange)
                            .fontWeight(.semibold)
                        }
                    }
                }

                Section {
                    LogView()
                        .modifier(TerminalPlatter())
                } header: {
                    HeaderLabel("运行日志", symbol: "apple.terminal")
                } footer: {
                    Text("v\(AppInfo.appVersion) (Build \(AppInfo.appBuild)) · \(UIDevice.current.systemName) \(UIDevice.current.systemVersion) (\(buildNumber())) · \(machineName())")
                }
                
                Section {
                    Button("注销设备 (Respring)") {
                        mgr.shouldRespring = true
                    }
                    Button {
                        promptGlobalFactoryRestore()
                    } label: {
                        Label("一键恢复原机出厂参数", systemImage: "arrow.counterclockwise.shield.fill")
                    }
                } header: {
                    HeaderLabel("快捷操作", symbol: "gearshape")
                } footer: {
                    Text(Bi("恢复出厂参数将还原原厂备份，并一并清除锁屏文字、铭牌与拨号盘修改。", "Restores factory MobileGestalt backup and clears lock-screen text, asset tag, and keypad themes."))
                }
            }
            .navigationTitle("Erosion")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Label("设置", systemImage: "gear")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .onAppear {
                if ogMachineName.isEmpty {
                    ogMachineName = machineName()
                }
            }
        }
    }

    private func promptGlobalFactoryRestore() {
        Alertinator.shared.alert(
            title: "确认一键恢复原机出厂参数？",
            body: MGMsg.globalFactoryRestoreConfirm,
            actionLabel: "确认恢复出厂参数",
            action: {
                switch mgExecuteFactoryRestore(alsoResetConfigAndKeypad: true) {
                case .restoredSuccessfully(let details):
                    Haptic.shared.play(.soft)
                    Alertinator.shared.alert(
                        title: "已恢复原机出厂参数！",
                        body: details,
                        actionLabel: "立即注销",
                        action: { mgr.shouldRespring = true }
                    )
                case .blockedNeedsCleanRebuild(let title, let reason):
                    Alertinator.shared.alert(
                        title: title,
                        body: reason,
                        actionLabel: "重建系统纯净原厂缓存",
                        action: {
                            switch mgExecuteCleanCacheRebuild(alsoResetConfigAndKeypad: true) {
                            case .success:
                                Alertinator.shared.alert(
                                    title: "已准备原厂缓存重建！",
                                    body: MGMsg.mgResetComp,
                                    showCancel: false,
                                    actionLabel: "退出并手动重启",
                                    action: { exitinator() }
                                )
                            case .failure(let err):
                                Alertinator.shared.alert(title: "重建缓存失败！", body: err.localizedDescription)
                            }
                        }
                    )
                case .failed(let reason):
                    Alertinator.shared.alert(title: "恢复原机出厂参数失败！", body: reason)
                }
            }
        )
    }
}

#Preview {
    ContentView()
}
