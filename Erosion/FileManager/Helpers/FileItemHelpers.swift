//
//  FileItemHelpers.swift
//  Filos
//
//  Created by lunginspector on 8/1/26.
//

import Foundation
import Darwin
import UniformTypeIdentifiers

struct FileItem: Identifiable, Sendable {
    let id: String
    var name: String
    var fileURL: URL
    var destURL: URL
    var type: FileType
    var uttype: UTType
    var size: Int
    var formattedSize: String
    var isZipArchive: Bool
    var creationDate: Date
    var modifiedDate: Date
    var creationDateStr: String
    var modifiedDateStr: String

    var hidden: Bool
    var posixPerms: String
    var owner: String
    var group: String
    var readable: Bool
    var writable: Bool
    var executable: Bool

    nonisolated init(
        id: String? = nil,
        name: String,
        fileURL: URL,
        destURL: URL,
        type: FileType,
        uttype: UTType,
        size: Int,
        formattedSize: String? = nil,
        isZipArchive: Bool? = nil,
        creationDate: Date,
        modifiedDate: Date,
        creationDateStr: String,
        modifiedDateStr: String,
        hidden: Bool,
        posixPerms: String,
        owner: String,
        group: String,
        readable: Bool,
        writable: Bool,
        executable: Bool
    ) {
        self.id = id ?? FMNavigationStore.canonicalPath(fileURL.path)
        self.name = name
        self.fileURL = fileURL
        self.destURL = destURL
        self.type = type
        self.uttype = uttype
        self.size = size
        self.formattedSize = formattedSize ?? FastFileMetaCache.formatBytes(Int64(size))
        if let isZipArchive {
            self.isZipArchive = isZipArchive
        } else {
            let ext = (name as NSString).pathExtension.lowercased()
            self.isZipArchive = ext == "zip" || ext == "ipa" || ext == "tipa" || uttype.conforms(to: .zip)
        }
        self.creationDate = creationDate
        self.modifiedDate = modifiedDate
        self.creationDateStr = creationDateStr
        self.modifiedDateStr = modifiedDateStr
        self.hidden = hidden
        self.posixPerms = posixPerms
        self.owner = owner
        self.group = group
        self.readable = readable
        self.writable = writable
        self.executable = executable
    }
}

nonisolated let clearFileItem = FileItem(
    id: "",
    name: "",
    fileURL: URL(fileURLWithPath: ""),
    destURL: URL(fileURLWithPath: ""),
    type: .file,
    uttype: .data,
    size: 0,
    formattedSize: "0 B",
    isZipArchive: false,
    creationDate: Date(timeIntervalSince1970: 0),
    modifiedDate: Date(timeIntervalSince1970: 0),
    creationDateStr: "",
    modifiedDateStr: "",
    hidden: false,
    posixPerms: "",
    owner: "",
    group: "",
    readable: false,
    writable: false,
    executable: false
)

nonisolated enum FastFileMetaCache {
    private static let lock = NSLock()
    private static var uidNames: [uid_t: String] = [:]
    private static var gidNames: [gid_t: String] = [:]
    private static var extUTTypes: [String: UTType] = [:]
    static let processEUID: uid_t = geteuid()
    static let processEGID: gid_t = getegid()

    static func ownerName(for uid: uid_t) -> String {
        lock.lock()
        if let cached = uidNames[uid] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved: String
        if uid == 501 {
            resolved = "mobile"
        } else if uid == 0 {
            resolved = "root"
        } else if let pw = getpwuid(uid), let cName = pw.pointee.pw_name {
            resolved = String(cString: cName)
        } else {
            resolved = String(uid)
        }

        lock.lock()
        uidNames[uid] = resolved
        lock.unlock()
        return resolved
    }

    static func groupName(for gid: gid_t) -> String {
        lock.lock()
        if let cached = gidNames[gid] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved: String
        if gid == 501 {
            resolved = "mobile"
        } else if gid == 0 {
            resolved = "wheel"
        } else if let gr = getgrgid(gid), let cName = gr.pointee.gr_name {
            resolved = String(cString: cName)
        } else {
            resolved = String(gid)
        }

        lock.lock()
        gidNames[gid] = resolved
        lock.unlock()
        return resolved
    }

    static func utType(forName name: String, fileType: FileType) -> (utType: UTType, isZip: Bool) {
        switch fileType {
        case .folder:
            return (.folder, false)
        case .symlink:
            return (.symbolicLink, false)
        case .file:
            let ext = (name as NSString).pathExtension.lowercased()
            guard !ext.isEmpty else { return (.data, false) }
            let isZipExt = (ext == "zip" || ext == "ipa" || ext == "tipa")

            lock.lock()
            if let cached = extUTTypes[ext] {
                lock.unlock()
                return (cached, isZipExt || cached.conforms(to: .zip))
            }
            lock.unlock()

            let resolved = UTType(filenameExtension: ext) ?? .data
            lock.lock()
            if extUTTypes.count > 512 {
                extUTTypes.removeAll(keepingCapacity: true)
            }
            extUTTypes[ext] = resolved
            lock.unlock()
            return (resolved, isZipExt || resolved.conforms(to: .zip))
        }
    }

    static func formatOctalMode(_ mode: mode_t) -> String {
        let m = Int(mode & 0o7777)
        let d0 = UInt8(ascii: "0") + UInt8((m >> 9) & 0x7)
        let d1 = UInt8(ascii: "0") + UInt8((m >> 6) & 0x7)
        let d2 = UInt8(ascii: "0") + UInt8((m >> 3) & 0x7)
        let d3 = UInt8(ascii: "0") + UInt8(m & 0x7)
        return String(decoding: [d0, d1, d2, d3], as: UTF8.self)
    }

    static func formatPOSIXTimestamp(_ sec: time_t) -> String {
        guard sec > 0 else { return "" }
        var t = sec
        var tmVal = tm()
        guard localtime_r(&t, &tmVal) != nil else { return "" }
        let year = Int(tmVal.tm_year) + 1900
        let month = Int(tmVal.tm_mon) + 1
        let day = Int(tmVal.tm_mday)
        let hour = Int(tmVal.tm_hour)
        let minute = Int(tmVal.tm_min)

        var bytes = [UInt8](repeating: 0, count: 16)
        let zero = UInt8(ascii: "0")
        let y = max(0, min(9999, year))
        bytes[0] = zero + UInt8((y / 1000) % 10)
        bytes[1] = zero + UInt8((y / 100) % 10)
        bytes[2] = zero + UInt8((y / 10) % 10)
        bytes[3] = zero + UInt8(y % 10)
        bytes[4] = UInt8(ascii: "-")
        bytes[5] = zero + UInt8((month / 10) % 10)
        bytes[6] = zero + UInt8(month % 10)
        bytes[7] = UInt8(ascii: "-")
        bytes[8] = zero + UInt8((day / 10) % 10)
        bytes[9] = zero + UInt8(day % 10)
        bytes[10] = UInt8(ascii: " ")
        bytes[11] = zero + UInt8((hour / 10) % 10)
        bytes[12] = zero + UInt8(hour % 10)
        bytes[13] = UInt8(ascii: ":")
        bytes[14] = zero + UInt8((minute / 10) % 10)
        bytes[15] = zero + UInt8(minute % 10)
        return String(decoding: bytes, as: UTF8.self)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 B" }
        if bytes < 1_000 { return "\(bytes) B" }
        if bytes < 1_000_000 {
            let kb = Double(bytes) / 1_000.0
            return kb >= 100 ? String(format: "%.0f KB", kb) : String(format: "%.1f KB", kb)
        }
        if bytes < 1_000_000_000 {
            let mb = Double(bytes) / 1_000_000.0
            return mb >= 100 ? String(format: "%.0f MB", mb) : String(format: "%.1f MB", mb)
        }
        let gb = Double(bytes) / 1_000_000_000.0
        return String(format: "%.2f GB", gb)
    }

    static func resolveSymlinkDestination(atPath fullPath: String, parentPath: String) -> URL {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let n = readlink(fullPath, &buf, Int(PATH_MAX))
        guard n > 0 else { return URL(fileURLWithPath: fullPath) }
        buf[n] = 0
        let target = String(cString: buf)
        if target.hasPrefix("/") {
            return URL(fileURLWithPath: (target as NSString).standardizingPath)
        }
        let joined = (parentPath as NSString).appendingPathComponent(target)
        return URL(fileURLWithPath: (joined as NSString).standardizingPath)
    }
}

func getFileItem(at url: URL, isContainer: Bool = false) -> FileItem {
    let fullPath = url.path
    let rawName = url.lastPathComponent
    let parentPath = (fullPath as NSString).deletingLastPathComponent

    if isContainer {
        let wasAlreadyActive = wq.hasActiveAccess(path: fullPath)
        if !wasAlreadyActive {
            _ = wq.grantAccess(path: fullPath, requireWrite: false)
        }
        defer {
            if !wasAlreadyActive {
                wq.releaseAccess(path: fullPath)
            }
        }
        let customDisplay = folderLabel(url: url)
        return buildPosixFileItem(
            fullPath: fullPath,
            parentPath: parentPath,
            rawName: rawName,
            overrideDisplayName: customDisplay,
            forceFolderType: true
        )
    }

    return buildPosixFileItem(
        fullPath: fullPath,
        parentPath: parentPath,
        rawName: rawName,
        overrideDisplayName: nil,
        forceFolderType: false
    )
}

nonisolated func buildPosixFileItem(
    fullPath: String,
    parentPath: String,
    rawName: String,
    overrideDisplayName: String? = nil,
    forceFolderType: Bool = false
) -> FileItem {
    let fileURL = URL(fileURLWithPath: fullPath)
    let canonID = FMNavigationStore.canonicalPath(fullPath)
    let displayName = overrideDisplayName ?? rawName

    var st = stat()
    guard lstat(fullPath, &st) == 0 else {
        return FileItem(
            id: canonID,
            name: displayName,
            fileURL: fileURL,
            destURL: fileURL,
            type: forceFolderType ? .folder : .file,
            uttype: forceFolderType ? .folder : .data,
            size: 0,
            formattedSize: "0 B",
            isZipArchive: false,
            creationDate: Date(timeIntervalSince1970: 0),
            modifiedDate: Date(timeIntervalSince1970: 0),
            creationDateStr: "",
            modifiedDateStr: "",
            hidden: rawName.utf8.first == UInt8(ascii: "."),
            posixPerms: "",
            owner: "",
            group: "",
            readable: false,
            writable: false,
            executable: false
        )
    }

    let fmt = st.st_mode & S_IFMT
    let resolvedType: FileType
    switch fmt {
    case S_IFLNK:
        resolvedType = .symlink
    case S_IFDIR:
        resolvedType = .folder
    default:
        resolvedType = forceFolderType ? .folder : .file
    }

    let destURL = resolvedType == .symlink
        ? FastFileMetaCache.resolveSymlinkDestination(atPath: fullPath, parentPath: parentPath)
        : fileURL

    let byteSize = resolvedType == .file ? Int(max(0, st.st_size)) : 0
    let cSec = st.st_birthtimespec.tv_sec
    let mSec = st.st_mtimespec.tv_sec
    let cDate = Date(timeIntervalSince1970: TimeInterval(cSec) + TimeInterval(st.st_birthtimespec.tv_nsec) / 1_000_000_000.0)
    let mDate = Date(timeIntervalSince1970: TimeInterval(mSec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0)

    let (utType, isZip) = FastFileMetaCache.utType(forName: rawName, fileType: resolvedType)
    let hidden = (rawName.utf8.first == UInt8(ascii: ".")) || ((st.st_flags & UInt32(UF_HIDDEN)) != 0)
    let perms = FastFileMetaCache.formatOctalMode(st.st_mode)
    let owner = FastFileMetaCache.ownerName(for: st.st_uid)
    let group = FastFileMetaCache.groupName(for: st.st_gid)

    let readable: Bool
    let writable: Bool
    let executable: Bool
    if st.st_uid == FastFileMetaCache.processEUID {
        readable = (st.st_mode & S_IRUSR) != 0
        writable = (st.st_mode & S_IWUSR) != 0
        executable = (st.st_mode & S_IXUSR) != 0
    } else if st.st_gid == FastFileMetaCache.processEGID {
        readable = (st.st_mode & S_IRGRP) != 0
        writable = (st.st_mode & S_IWGRP) != 0
        executable = (st.st_mode & S_IXGRP) != 0
    } else {
        readable = (st.st_mode & S_IROTH) != 0
        writable = (st.st_mode & S_IWOTH) != 0
        executable = (st.st_mode & S_IXOTH) != 0
    }

    return FileItem(
        id: canonID,
        name: displayName,
        fileURL: fileURL,
        destURL: destURL,
        type: resolvedType,
        uttype: utType,
        size: byteSize,
        formattedSize: FastFileMetaCache.formatBytes(Int64(byteSize)),
        isZipArchive: isZip,
        creationDate: cDate,
        modifiedDate: mDate,
        creationDateStr: FastFileMetaCache.formatPOSIXTimestamp(cSec),
        modifiedDateStr: FastFileMetaCache.formatPOSIXTimestamp(mSec),
        hidden: hidden,
        posixPerms: perms,
        owner: owner,
        group: group,
        readable: readable,
        writable: writable,
        executable: executable
    )
}

/// High-throughput, cancellable POSIX `opendir`/`readdir` scanner that avoids allocating tens of thousands
/// of prefetched `NSURL` dictionaries on large cache directories and aborts within `< 2 ms` on cancellation.
nonisolated func enumerateDirectoryItemsFast(
    at directoryURL: URL,
    isCancelled: () -> Bool
) throws -> [FileItem]? {
    let rawParent = directoryURL.path
    let cleanParent = (rawParent.count > 1 && rawParent.hasSuffix("/"))
        ? String(rawParent.dropLast())
        : rawParent

    guard let dir = Darwin.opendir(cleanParent) else {
        let code = errno
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
    defer { Darwin.closedir(dir) }

    let prefix = cleanParent == "/" ? "/" : (cleanParent + "/")
    var items: [FileItem] = []
    items.reserveCapacity(128)
    var index = 0

    while let entryPtr = Darwin.readdir(dir) {
        index &+= 1
        if (index & 127) == 0 && isCancelled() {
            return nil
        }

        let nameLen = Int(entryPtr.pointee.d_namlen)
        guard nameLen > 0 else { continue }

        let name: String = withUnsafePointer(to: entryPtr.pointee.d_name) { tuplePtr in
            tuplePtr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { bytePtr in
                let buf = UnsafeBufferPointer(start: bytePtr, count: nameLen)
                return String(decoding: buf, as: UTF8.self)
            }
        }
        if name == "." || name == ".." {
            continue
        }

        let childPath = prefix + name
        items.append(
            buildPosixFileItem(
                fullPath: childPath,
                parentPath: cleanParent,
                rawName: name
            )
        )
    }

    return isCancelled() ? nil : items
}

enum FileType: String, Sendable {
    case file, folder, symlink

    var label: String {
        switch self {
        case .file: return L("文件")
        case .folder: return L("文件夹")
        case .symlink: return L("符号链接")
        }
    }

    nonisolated var sortOrder: Int {
        switch self {
        case .file: return 0
        case .symlink: return 1
        case .folder: return 2
        }
    }
}
