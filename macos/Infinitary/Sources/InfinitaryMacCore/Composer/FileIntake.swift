import AppKit
import Darwin
import Foundation

public enum FileIntakeResult: Equatable, Sendable {
    case pastedText(PastedTextItem)
    case image(ImageAttachmentItem)
    case pathInsertion(String)
    case folder(String)
    case refused(ComposerNoticeKind)
}

public protocol FileInspecting: Sendable {
    func inspect(url: URL, allowFolderOffer: Bool) async -> FileIntakeResult
}

@MainActor
public protocol FilePicking {
    func pickFiles(maxSelection: Int) async -> [URL]
}

@MainActor
public final class SystemFilePicker: FilePicking {
    public init() {}

    public func pickFiles(maxSelection: Int = ComposerConstants.chosenFilesMax) async -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return [] }
        return Array(panel.urls.prefix(maxSelection))
    }
}

/// Inspects dropped/picked files atomically via `open(..., O_RDONLY | O_NOFOLLOW | O_NONBLOCK)` + `fstat`
/// (refusing symlinks without TOCTOU), bounded reads (`limit + 1`), 8 KB head sniffing,
/// magic-byte image detection (PNG/JPEG/GIF/WebP), strict UTF-8 text checks, and binary path insertion.
public struct LocalFileInspector: FileInspecting {
    public static let headBytes = 8_192

    public init() {}

    public func inspect(url: URL, allowFolderOffer: Bool) async -> FileIntakeResult {
        guard url.isFileURL else {
            return .refused(.fileNotLocal)
        }
        let path = url.path
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            if errno == ELOOP {
                return .refused(.fileShortcut)
            }
            if errno == EISDIR {
                return allowFolderOffer ? .folder(path) : .refused(.fileFolder)
            }
            return .refused(.fileNotLocal)
        }

        var st = stat()
        if fstat(fd, &st) != 0 {
            Darwin.close(fd)
            return .refused(.fileNotLocal)
        }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK {
            Darwin.close(fd)
            return .refused(.fileShortcut)
        }
        if mode == S_IFDIR {
            Darwin.close(fd)
            return allowFolderOffer ? .folder(path) : .refused(.fileFolder)
        }
        guard mode == S_IFREG else {
            Darwin.close(fd)
            return .refused(.fileNotLocal)
        }

        let fileSize = Int(st.st_size)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }

        guard let head = try? Self.readUpTo(Self.headBytes, from: handle) else {
            return .refused(.fileNotLocal)
        }

        if let mimeType = Self.sniffImageType(head) {
            let limit = ComposerConstants.turnImageMaxBytes
            if fileSize > limit {
                return .refused(.pictureTooBig)
            }
            let remainingLimit = max(0, limit + 1 - head.count)
            guard let tail = try? Self.readUpTo(remainingLimit, from: handle) else {
                return .refused(.fileNotLocal)
            }
            var fullData = Data(capacity: head.count + tail.count)
            fullData.append(head)
            fullData.append(tail)
            guard fullData.count <= limit else {
                return .refused(.pictureTooBig)
            }
            return .image(ImageAttachmentItem(mimeType: mimeType, data: fullData, name: url.lastPathComponent))
        }

        if Self.isStrictUTF8TextHead(head) {
            let limit = ComposerConstants.pasteFileMaxBytes
            if fileSize > limit {
                return .refused(.fileTooBig)
            }
            let remainingLimit = max(0, limit + 1 - head.count)
            guard let tail = try? Self.readUpTo(remainingLimit, from: handle) else {
                return .refused(.fileNotLocal)
            }
            var fullData = Data(capacity: head.count + tail.count)
            fullData.append(head)
            fullData.append(tail)
            guard fullData.count <= limit else {
                return .refused(.fileTooBig)
            }
            guard let text = Self.decodeStrictUTF8(fullData) else {
                return .pathInsertion(path)
            }
            return .pastedText(PastedTextItem(text: text, name: url.lastPathComponent))
        }

        return .pathInsertion(path)
    }

    private static func readUpTo(_ maxBytes: Int, from handle: FileHandle) throws -> Data {
        guard maxBytes > 0 else { return Data() }
        var result = Data()
        while result.count < maxBytes {
            let want = min(65_536, maxBytes - result.count)
            guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else {
                break
            }
            result.append(chunk)
        }
        return result
    }

    public static func sniffImageType(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
           bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A {
            return "image/png"
        }
        // JPEG: FF D8 FF
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "image/jpeg"
        }
        // GIF: 47 49 46 38
        if bytes.count >= 4, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return "image/gif"
        }
        // WebP: RIFF....WEBP
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "image/webp"
        }
        return nil
    }

    public static func isStrictUTF8TextHead(_ head: Data) -> Bool {
        if head.isEmpty { return true }
        // Trim up to 3 trailing incomplete UTF-8 continuation/lead bytes at the 8 KB boundary
        for trim in 0...min(3, head.count) {
            let slice = head.dropLast(trim)
            if let text = String(data: slice, encoding: .utf8) {
                return !containsBinaryControlBytes(text)
            }
        }
        return false
    }

    public static func decodeStrictUTF8(_ data: Data) -> String? {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        guard !containsBinaryControlBytes(text) else { return nil }
        return text
    }

    private static func containsBinaryControlBytes(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x20 {
                // Allow \t (0x09), \n (0x0A), \f (0x0C), \r (0x0D), ESC (0x1B)
                if v != 0x09 && v != 0x0A && v != 0x0C && v != 0x0D && v != 0x1B {
                    return true
                }
            }
        }
        return false
    }

    public static func pathInsertion(
        current: String,
        caret: Int,
        paths: [String]
    ) -> (text: String, caret: Int) {
        let idx = ComposerKeys.utf16Index(in: current, offset: caret)
        let alignedCaret = current.utf16.distance(from: current.startIndex, to: idx)
        guard !paths.isEmpty else { return (current, alignedCaret) }
        let before = String(current[..<idx])
        let after = String(current[idx...])

        let joined = paths.joined(separator: "\n")
        let needsLeadNewline = !before.isEmpty && !before.hasSuffix("\n")
        let needsTrailNewline = !after.isEmpty && !after.hasPrefix("\n")
        let inserted = (needsLeadNewline ? "\n" : "") + joined + (needsTrailNewline ? "\n" : "")
        let nextText = before + inserted + after
        return (nextText, before.utf16.count + inserted.utf16.count)
    }
}
