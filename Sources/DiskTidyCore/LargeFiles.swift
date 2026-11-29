import Foundation

public enum FileKind: String, CaseIterable, Sendable, Identifiable {
    case video, audio, image, archive, diskImage, document, code, other
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .video: "Video"
        case .audio: "Audio"
        case .image: "Images"
        case .archive: "Archives"
        case .diskImage: "Disk images"
        case .document: "Documents"
        case .code: "Code & data"
        case .other: "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .video: "film"
        case .audio: "waveform"
        case .image: "photo"
        case .archive: "archivebox"
        case .diskImage: "opticaldiscdrive"
        case .document: "doc.text"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .other: "doc"
        }
    }

    private static let table: [String: FileKind] = {
        var t: [String: FileKind] = [:]
        func add(_ kind: FileKind, _ exts: [String]) { for e in exts { t[e] = kind } }
        add(.video, ["mov", "mp4", "m4v", "mkv", "avi", "webm", "mpg", "mpeg", "prores"])
        add(.audio, ["mp3", "m4a", "wav", "aiff", "flac", "aac", "ogg"])
        add(.image, ["jpg", "jpeg", "png", "heic", "gif", "tiff", "raw", "cr2", "nef", "arw", "psd", "svg"])
        add(.archive, ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst"])
        add(.diskImage, ["dmg", "iso", "img", "pkg", "vmdk", "vdi", "qcow2", "sparseimage", "sparsebundle"])
        add(.document, ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "txt", "md"])
        add(.code, ["json", "csv", "sqlite", "db", "log", "bin", "o", "a", "dylib", "swift", "js", "py", "rs", "go"])
        return t
    }()

    public static func classify(path: String) -> FileKind {
        table[(path as NSString).pathExtension.lowercased()] ?? .other
    }
}

public struct LargeFile: Identifiable, Hashable, Sendable {
    public var path: String
    public var bytes: Int64
    public var modified: Date
    public var kind: FileKind
    public var id: String { path }
    public init(path: String, bytes: Int64, modified: Date, kind: FileKind) {
        self.path = path; self.bytes = bytes; self.modified = modified; self.kind = kind
    }
    public var name: String { (path as NSString).lastPathComponent }
}

public enum LargeFiles {
    public static func make(_ records: [FileRecord]) -> [LargeFile] {
        records.map { LargeFile(path: $0.path, bytes: $0.bytes, modified: Date(timeIntervalSince1970: $0.mtime),
                                kind: FileKind.classify(path: $0.path)) }
    }

    /// Filters by minimum size, minimum age (days since modified) and kind; largest first.
    public static func filter(_ files: [LargeFile], minBytes: Int64 = 0, olderThanDays: Int = 0,
                              kind: FileKind? = nil, now: Date = Date(), query: String = "") -> [LargeFile] {
        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 86_400)
        let q = query.lowercased()
        return files
            .filter { $0.bytes >= minBytes }
            .filter { olderThanDays == 0 || $0.modified <= cutoff }
            .filter { kind == nil || $0.kind == kind }
            .filter { q.isEmpty || $0.path.lowercased().contains(q) }
            .sorted { $0.bytes > $1.bytes }
    }
}
