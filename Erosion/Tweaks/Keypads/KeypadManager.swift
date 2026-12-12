//
//  KeypadManager.swift
//  Erosion
//
//  Created by lunginspector on 8/27/26.
//

import Combine
import Foundation
import UIKit
import ZIPFoundation

// i hate you, apple incorporated.
// with love, lunginspector. august 28th, 2026.
enum KeypadID: String, CaseIterable {
    case one, two, three, four, five, six, seven, eight, nine, star, zero, pound
    
    var keyFragment: String {
        switch self {
        case .one: return "-1-"
        case .two: return "-2-A B C"
        case .three: return "-3-D E F"
        case .four: return "-4-G H I"
        case .five: return "-5-J K L"
        case .six: return "-6-M N O"
        case .seven: return "-7-P Q R S"
        case .eight: return "-8-T U V"
        case .nine: return "-9-W X Y Z"
        case .star: return "-*-"
        case .zero: return "-0-+"
        case .pound: return "-#-"
        }
    }
    
    var fileNames: [String] {
        fileNames(withPrefix: kp.getFileRegCode())
    }
    
    func fileNames(withPrefix prefix: String) -> [String] {
        let files = ["--mask.png", "--white.png", "-hi-mask.png", "-hi-white.png", "--white-bold.png", "--mask-bold.png"]
        return files.map { prefix + keyFragment + $0 }
    }
    
    func getAccentedFileName(withPrefix prefix: String? = nil) -> String {
        let resolvedPrefix = prefix ?? kp.getFileRegCode()
        let names = self.fileNames(withPrefix: resolvedPrefix)
        let appearance = UIScreen.main.traitCollection.userInterfaceStyle
        switch appearance {
        case .light: return names[0]
        case .dark: return names[1]
        default: return names[0]
        }
    }
}

enum KPSize: Int, CaseIterable {
    case defSize, small, medium, large, custom
    
    var float: CGFloat {
        switch self {
        case .small: return CGFloat(150)
        case .medium: return CGFloat(205)
        case .large: return CGFloat(225)
        default: return CGFloat(0)
        }
    }
    
    var label: String {
        switch self {
        case .defSize: return L("默认")
        case .small: return L("小")
        case .medium: return L("中")
        case .large: return L("大")
        case .custom: return L("自定义")
        }
    }
}

enum KPSizeLimits {
    static let min = CGFloat(50)
    static let max = CGFloat(2500)
}

struct KeypadItem: Identifiable, Equatable {
    let id = UUID()
    var kpID: KeypadID
    var imgData = Data()
    var ogImgData = Data()
}

let emptyKeypadArray = [
    KeypadItem(kpID: KeypadID.one), KeypadItem(kpID: KeypadID.two), KeypadItem(kpID: KeypadID.three), KeypadItem(kpID: KeypadID.four), KeypadItem(kpID: KeypadID.five), KeypadItem(kpID: KeypadID.six), KeypadItem(kpID: KeypadID.seven), KeypadItem(kpID: KeypadID.eight), KeypadItem(kpID: KeypadID.nine), KeypadItem(kpID: KeypadID.star), KeypadItem(kpID: KeypadID.zero), KeypadItem(kpID: KeypadID.pound)
]

enum KPMsg {
    static var resetWarn: String {
        LocalizationManager.isEnglish
            ? "Resetting clears your current edits and restores the stock Phone dialer keypad."
            : "重置将清空当前编辑的按键图案，并恢复“电话”应用默认拨号键盘。"
    }
    static var applyComp: String {
        LocalizationManager.isEnglish
            ? "Open the Phone app and toggle Light/Dark appearance (or reboot) to refresh the dialer. Do not force-close Phone from the App Switcher."
            : "打开“电话”应用并切换一次深浅色外观（或直接重启手机）即可生效；请勿在后台上滑强退“电话”应用。"
    }
}

let kp = KeypadManager()
final class KeypadManager: ObservableObject {
    static let shared = KeypadManager()
    private static let savedRegCodeKey = "kpDetectedFileRegCode"
    
    @Published var mpKeypad = [KeypadItem]()
    
    private var mpContainerPath = {
        return UserDefaults.standard.value(forKey: "mpContainerPath") as? String ?? ""
    }
    
    init() {
        if mpKeypad.isEmpty {
            mpKeypad = emptyKeypadArray
        }
    }
    
    /// Extracts `<localePrefix>` and `<digit/*/#>` from a TelephonyUI PNG filename such as
    /// `en-2-A B C--mask.png`, `other-1---white.png`, or `zh-Hans-2-A B C--mask.png`.
    nonisolated static func parseTelephonyFileName(_ fileName: String) -> (prefix: String, keyToken: String)? {
        guard fileName.lowercased().hasSuffix(".png") else { return nil }
        let ns = fileName as NSString
        guard let regex = try? NSRegularExpression(pattern: "-([0-9*#])-"),
              let match = regex.firstMatch(in: fileName, range: NSRange(location: 0, length: ns.length)),
              match.range.location > 0,
              match.numberOfRanges >= 2 else {
            return nil
        }
        let prefix = ns.substring(to: match.range.location)
        let keyToken = ns.substring(with: match.range(at: 1))
        guard !prefix.isEmpty, !keyToken.isEmpty else { return nil }
        return (prefix, keyToken)
    }

    /// Collects all locale prefixes currently present in `TelephonyUI-10` plus `other` and `en`,
    /// ordered so the current system language preference comes first.
    func targetFilePrefixes() -> [String] {
        var ordered = [String]()
        func appendUnique(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !ordered.contains(trimmed) else { return }
            ordered.append(trimmed)
        }

        let prefersChinese = (Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true)
        if prefersChinese {
            appendUnique("other")
        }

        let base = mpContainerPath()
        if !base.isEmpty {
            let tpURL = URL(fileURLWithPath: base).appendingPathComponent("Library/Caches/TelephonyUI-10")
            if let tpURLs = try? fm.contentsOfDirectory(at: tpURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                for fileURL in tpURLs {
                    if let parsed = Self.parseTelephonyFileName(fileURL.lastPathComponent) {
                        appendUnique(parsed.prefix)
                    }
                }
            }
        }

        if let cached = UserDefaults.standard.string(forKey: Self.savedRegCodeKey), !cached.isEmpty {
            appendUnique(cached)
        }

        // Always cover both `other` (used by Simplified/Traditional Chinese & non-localized dialpads) and `en`
        appendUnique("other")
        appendUnique("en")
        if prefersChinese {
            appendUnique("zh-Hans")
            appendUnique("zh")
        }
        return ordered
    }

    // fun...
    func getFileRegCode() -> String {
        let prefixes = targetFilePrefixes()
        let primary = prefixes.first ?? "other"
        UserDefaults.standard.set(primary, forKey: Self.savedRegCodeKey)
        return primary
    }
    
    func updateKeypadItem(forID id: KeypadID, withData data: Data, ogData: Data? = nil) {
        if let index = mpKeypad.firstIndex(where: { $0.kpID == id }) {
            mpKeypad[index].imgData = data
            if let data = ogData {
                mpKeypad[index].ogImgData = data
            }
        }
    }
    
    private func isValidPNGData(_ data: Data) -> Bool {
        let pngSig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count > 64 else { return false }
        return Array(data.prefix(8)) == pngSig && UIImage(data: data) != nil
    }

    func applyKeypadItems() -> Bool {
        let base = mpContainerPath()
        guard !base.isEmpty else { return false }
        guard wq.grantAccess(path: base).0 else { return false }
        let tpURL = URL(fileURLWithPath: base).appendingPathComponent("Library/Caches/TelephonyUI-10")
        do {
            try fm.createDirectory(at: tpURL, withIntermediateDirectories: true)
        } catch {
            print("(kp) failed to create TelephonyUI-10 directory: \(error.localizedDescription)")
            return false
        }
        _ = wq.grantAccess(path: tpURL.path)
        var failed = 0
        var appliedAny = false
        let targetPrefixes = targetFilePrefixes()
        for item in mpKeypad {
            // Skip untouched/empty keypad buttons instead of writing 0-byte PNGs (SEC-M4-06)
            guard !item.imgData.isEmpty else { continue }
            guard isValidPNGData(item.imgData) else {
                print("(kp) rejected invalid/corrupted PNG data for keypad \(item.kpID)")
                failed += 1
                continue
            }
            for targetPrefix in targetPrefixes {
                let files = item.kpID.fileNames(withPrefix: targetPrefix)
                for fileName in files {
                    let finalURL = tpURL.appendingPathComponent(fileName)
                    do {
                        if fm.fileExists(atPath: finalURL.path) {
                            let res = writeFileAtomically(item.imgData, to: finalURL)
                            if !res.0 { throw res.1 }
                        } else {
                            try item.imgData.write(to: finalURL, options: .atomic)
                        }
                        appliedAny = true
                    } catch {
                        print("(kp) failed to write image data (\(fileName)): \(error.localizedDescription)")
                        failed += 1
                    }
                }
            }
        }
        return failed == 0 && appliedAny
    }
    
    func resetKeypadItems() -> Bool {
        do {
            var base = mpContainerPath()
            if base.isEmpty {
                base = fsHandlers.getContainerPath(forMatch: "com.apple.mobilephone")
                if !base.isEmpty {
                    UserDefaults.standard.set(base, forKey: "mpContainerPath")
                }
            }
            guard !base.isEmpty, wq.grantAccess(path: base).0 else { return false }
            let filesURL = URL(fileURLWithPath: base).appendingPathComponent("Library/Caches/TelephonyUI-10")
            var cleanupPrefixes = Set(targetFilePrefixes())
            cleanupPrefixes.formUnion(["other", "en", "zh", "zh-Hans", "zh-Hant"])
            var targetNames = Set<String>()
            for item in mpKeypad {
                for prefix in cleanupPrefixes {
                    for fn in item.kpID.fileNames(withPrefix: prefix) { targetNames.insert(fn) }
                }
            }
            if fm.fileExists(atPath: filesURL.path) {
                _ = wq.grantAccess(path: filesURL.path)
                let files = try fm.contentsOfDirectory(at: filesURL, includingPropertiesForKeys: [])
                for fileURL in files where targetNames.contains(fileURL.lastPathComponent) {
                    try fm.removeItem(at: fileURL)
                }
            }
            clearKeypads()
            return true
        } catch {
            print("(kp) failed to reset keypad items: \(error.localizedDescription)")
        }
        return false
    }
    
    func clearKeypads() {
        for keypad in mpKeypad {
            if let index = mpKeypad.firstIndex(where: { $0.id == keypad.id }) {
                mpKeypad[index].ogImgData = Data()
                mpKeypad[index].imgData = Data()
            }
        }
    }
    
    func resizeAndRet(withData data: Data, newSize: CGFloat = CGFloat(0), customSize: CGSize? = nil, shallCircle: Bool = false, isDefault: Bool = false) -> Data {
        if let image = UIImage(data: data) {
            var width = isDefault ? image.size.width : customSize?.width ?? newSize
            var height = isDefault ? image.size.height: customSize?.height ?? newSize
            width = min(max(width, KPSizeLimits.min), KPSizeLimits.max)
            height = min(max(height, KPSizeLimits.min), KPSizeLimits.max)
            let resized = image.resized(to: CGSize(width: width, height: height), shouldCircle: shallCircle)
            if let newData = resized.pngData() {
                return newData
            }
        }
        return data
    }
    
    func getCurrentKeypads(size: KPSize = KPSize.defSize, custW: Int = 0, custH: Int = 0, saveOgData: Bool = false) {
        let base = mpContainerPath()
        guard !base.isEmpty else { return }
        let filesURL = URL(fileURLWithPath: base).appendingPathComponent("Library/Caches/TelephonyUI-10")
        let candidatePrefixes = targetFilePrefixes()
        for kpId in KeypadID.allCases {
            var loadedData: Data?
            for prefix in candidatePrefixes {
                let url = filesURL.appendingPathComponent(kpId.getAccentedFileName(withPrefix: prefix))
                if let d = try? Data(contentsOf: url), !d.isEmpty {
                    loadedData = d
                    break
                }
            }
            guard let data = loadedData else { continue }
            let imgData = {
                switch size {
                case .defSize: return resizeAndRet(withData: data, isDefault: true)
                case .custom: return resizeAndRet(withData: data, customSize: CGSize(width: custW, height: custH))
                default: return resizeAndRet(withData: data, newSize: size.float)
                }
            }()
            if saveOgData {
                updateKeypadItem(forID: kpId, withData: imgData, ogData: imgData)
            } else {
                updateKeypadItem(forID: kpId, withData: imgData)
            }
        }
    }
    
    func changeSizeOfKeypads(size: KPSize = KPSize.defSize, custW: Int = 0, custH: Int = 0) {
        for kpItem in mpKeypad {
            let data = kpItem.ogImgData
            let imgData = {
                switch size {
                case .defSize: return resizeAndRet(withData: data, isDefault: true)
                case .custom: return resizeAndRet(withData: data, customSize: CGSize(width: custW, height: custH))
                default: return resizeAndRet(withData: data, newSize: size.float)
                }
            }()
            updateKeypadItem(forID: kpItem.kpID, withData: imgData)
        }
    }
    
    func maskKeysIntoCircle(size: KPSize = KPSize.defSize, custW: Int = 0, custH: Int = 0) {
        for kpItem in mpKeypad {
            let data = kpItem.ogImgData
            let imgData = {
                switch size {
                case .defSize: return resizeAndRet(withData: data, shallCircle: true, isDefault: true)
                case .custom: return resizeAndRet(withData: data, customSize: CGSize(width: custW, height: custH), shallCircle: true)
                default: return resizeAndRet(withData: data, newSize: size.float, shallCircle: true)
                }
            }()
            updateKeypadItem(forID: kpItem.kpID, withData: imgData)
        }
    }
    
    // by far the most annoying piece of swift i've ever had to write. but, it works how it should, so i'm happy.
    // -lunginspector, 9/11/26
    func importTheme(fromURL fileURL: URL) -> Bool {
        let tempURL = URL.temporaryDirectory.appendingPathComponent("ImportedKeypad_\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempURL) }
        do {
            guard let archive = try? Archive(url: fileURL, accessMode: .read) else {
                throw L("无法读取拨号主题压缩包！")
            }
            let destStd = tempURL.standardizedFileURL
            let destPrefix = destStd.path.hasSuffix("/") ? destStd.path : destStd.path + "/"
            for entry in archive {
                let entryPath = entry.path
                if entryPath.hasPrefix("/") || entryPath.split(separator: "/").contains("..") || entryPath.split(separator: "\\").contains("..") {
                    throw L("检测到主题包包含非法路径穿越条目 (\(entryPath))，已拒绝导入！")
                }
                let resolvedPath = destStd.appendingPathComponent(entryPath).standardizedFileURL.path
                if resolvedPath != destStd.path && !resolvedPath.hasPrefix(destPrefix) {
                    throw L("检测到主题包条目越界 (\(entryPath))，已拒绝导入！")
                }
            }
            var filesURL = tempURL
            try fm.createDirectory(at: filesURL, withIntermediateDirectories: true)
            try fm.unzipItem(at: fileURL, to: filesURL)
            let dirURLs = try fm.contentsOfDirectory(at: filesURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).filter { $0.lastPathComponent != "__MACOSX" }
            if dirURLs.count < 1 {
                throw "no files found inside of extracted folder!"
            } else if dirURLs.count == 1 {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: dirURLs[0].path, isDirectory: &isDir), isDir.boolValue {
                    filesURL = dirURLs[0]
                }
            } else if let index = dirURLs.firstIndex(where: { $0.lastPathComponent == "TelephonyUI-8" || $0.lastPathComponent == "TelephonyUI-9" || $0.lastPathComponent == "TelephonyUI-10" }) {
                filesURL = dirURLs[index]
            } else if !dirURLs.contains(where: { $0.pathExtension.lowercased() == "png" }) {
                throw "no telephonyui folders found inside of extracted folder!"
            }
            // once extracted check each file for a match with the right image (excluding -hi- highlight images)
            let fileURLs = try fm.contentsOfDirectory(at: filesURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .filter { !$0.lastPathComponent.contains("-hi-") }
            let preferredAppr = UIScreen.main.traitCollection.userInterfaceStyle == .dark ? "white" : "mask"
            
            func matchFiles(acceptedAppearances: Set<String>) throws -> Int {
                var count = 0
                var matchedIDs = Set<KeypadID>()
                for itemURL in fileURLs {
                    let leaf = itemURL.lastPathComponent
                    guard let parsed = Self.parseTelephonyFileName(leaf) else { continue }
                    let keyNum = parsed.keyToken
                    let stem = (leaf as NSString).deletingPathExtension
                    let tailTokens = stem.split(separator: "-").map { String($0) }
                    let matchedAppearance = tailTokens.reversed().first(where: { acceptedAppearances.contains($0) }) ?? ""
                    guard !matchedAppearance.isEmpty else { continue }
                    if let id = KeypadID.allCases.first(where: { $0.keyFragment.hasPrefix("-\(keyNum)-") }),
                       !matchedIDs.contains(id) {
                        let data = try Data(contentsOf: itemURL)
                        updateKeypadItem(forID: id, withData: data, ogData: data)
                        matchedIDs.insert(id)
                        count += 1
                    }
                }
                return count
            }
            
            var replaceCount = try matchFiles(acceptedAppearances: [preferredAppr])
            if replaceCount < 1 {
                replaceCount = try matchFiles(acceptedAppearances: ["mask", "white"])
            }
            if replaceCount < 1 {
                throw "the file was unzipped, but no keys were found?"
            }
            print("(kp) successfully imported theme! fileName: \(fileURL.lastPathComponent), imported keys: \(replaceCount)")
            return true
        } catch {
            print("(kp) failed to import theme: \(error.localizedDescription)")
        }
        return false
    }
}

extension UIImage {
    func resized(to size: CGSize, scale: CGFloat = 1.0, shouldCircle: Bool = false) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false

        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let ctx = context.cgContext

            if shouldCircle {
                ctx.addEllipse(in: CGRect(origin: .zero, size: size))
                ctx.clip()

                let fillScale = max(size.width / self.size.width, size.height / self.size.height)
                let drawSize = CGSize(width: self.size.width * fillScale, height: self.size.height * fillScale)
                let origin = CGPoint(
                    x: (size.width - drawSize.width) / 2,
                    y: (size.height - drawSize.height) / 2
                )
                draw(in: CGRect(origin: origin, size: drawSize))
            } else {
                draw(in: CGRect(origin: .zero, size: size))
            }
        }
    }
}
