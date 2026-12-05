import Foundation
import Testing
@testable import InfinitaryMacCore

@Suite("F14 File Intake")
struct FileIntakeTests {
    @Test func imageMagicBytesSniffingDetectsAllFourFormats() {
        #expect(LocalFileInspector.sniffImageType(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])) == "image/png")
        #expect(LocalFileInspector.sniffImageType(Data([0xFF, 0xD8, 0xFF, 0xE0])) == "image/jpeg")
        #expect(LocalFileInspector.sniffImageType(Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])) == "image/gif")
        #expect(LocalFileInspector.sniffImageType(Data("RIFF1234WEBP".utf8)) == "image/webp")
        #expect(LocalFileInspector.sniffImageType(Data("%PDF-1.7".utf8)) == nil)
    }

    @Test func inspectorRefusesSymlinkAcceptsTextAndImageAndInsertsBinaryPath() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("file-intake-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let textFile = tmp.appendingPathComponent("notes.txt", isDirectory: false)
        try Data("hello utf8\nline 2\n".utf8).write(to: textFile)

        let symlink = tmp.appendingPathComponent("link.txt", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: textFile)

        let pngFile = tmp.appendingPathComponent("pixel.png", isDirectory: false)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]).write(to: pngFile)

        let pdfFile = tmp.appendingPathComponent("report.pdf", isDirectory: false)
        try Data([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x37, 0x00, 0x01, 0x02]).write(to: pdfFile)

        let folder = tmp.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let inspector = LocalFileInspector()
        #expect(await inspector.inspect(url: symlink, allowFolderOffer: true) == .refused(.fileShortcut))

        let textResult = await inspector.inspect(url: textFile, allowFolderOffer: true)
        if case .pastedText(let item) = textResult {
            #expect(item.name == "notes.txt")
            #expect(item.text == "hello utf8\nline 2\n")
        } else {
            Issue.record("Expected pastedText for notes.txt")
        }

        let pngResult = await inspector.inspect(url: pngFile, allowFolderOffer: true)
        if case .image(let img) = pngResult {
            #expect(img.mimeType == "image/png")
        } else {
            Issue.record("Expected image for pixel.png")
        }

        #expect(await inspector.inspect(url: pdfFile, allowFolderOffer: true) == .pathInsertion(pdfFile.path))
        #expect(await inspector.inspect(url: folder, allowFolderOffer: true) == .folder(folder.path))
        #expect(await inspector.inspect(url: folder, allowFolderOffer: false) == .refused(.fileFolder))
    }

    @Test func pathInsertionSeparatesSurroundingTextCleanly() {
        let inserted = LocalFileInspector.pathInsertion(current: "see file", caret: 8, paths: ["/tmp/a.bin"])
        #expect(inserted.text == "see file\n/tmp/a.bin")

        let emojiInsert = LocalFileInspector.pathInsertion(current: "🥳🥳🥳 hello", caret: 7, paths: ["/tmp/x.bin"])
        #expect(emojiInsert.text == "🥳🥳🥳 \n/tmp/x.bin\nhello")
        #expect(emojiInsert.caret == 19)
    }

    @Test func inspectorEnforcesExactSizeLimitsForTextAndImages() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("file-intake-limits-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let inspector = LocalFileInspector()

        let exactTextURL = tmp.appendingPathComponent("exact.txt", isDirectory: false)
        let overTextURL = tmp.appendingPathComponent("over.txt", isDirectory: false)
        try Data(repeating: UInt8(ascii: "a"), count: ComposerConstants.pasteFileMaxBytes).write(to: exactTextURL)
        try Data(repeating: UInt8(ascii: "a"), count: ComposerConstants.pasteFileMaxBytes + 1).write(to: overTextURL)

        let exactTextRes = await inspector.inspect(url: exactTextURL, allowFolderOffer: false)
        if case .pastedText(let item) = exactTextRes {
            #expect(item.byteCount == ComposerConstants.pasteFileMaxBytes)
        } else {
            Issue.record("Expected exact 5MB text file to be accepted, got \(exactTextRes)")
        }
        #expect(await inspector.inspect(url: overTextURL, allowFolderOffer: false) == .refused(.fileTooBig))

        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let exactImgURL = tmp.appendingPathComponent("exact.png", isDirectory: false)
        let overImgURL = tmp.appendingPathComponent("over.png", isDirectory: false)
        try (pngHeader + Data(repeating: 0x00, count: ComposerConstants.turnImageMaxBytes - pngHeader.count)).write(to: exactImgURL)
        try (pngHeader + Data(repeating: 0x00, count: ComposerConstants.turnImageMaxBytes + 1 - pngHeader.count)).write(to: overImgURL)

        let exactImgRes = await inspector.inspect(url: exactImgURL, allowFolderOffer: false)
        if case .image(let img) = exactImgRes {
            #expect(img.data.count == ComposerConstants.turnImageMaxBytes)
        } else {
            Issue.record("Expected exact 5MB PNG file to be accepted, got \(exactImgRes)")
        }
        #expect(await inspector.inspect(url: overImgURL, allowFolderOffer: false) == .refused(.pictureTooBig))
    }

    @Test func inspectorNeverFollowsSymlinkDuringConcurrentSymlinkSwap() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("file-intake-race-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let secretTarget = tmp.appendingPathComponent("secret.txt", isDirectory: false)
        try Data("SECRET_SYMLINK_PAYLOAD".utf8).write(to: secretTarget)

        let probeURL = tmp.appendingPathComponent("candidate.txt", isDirectory: false)
        let safePayload = Data("SAFE_REGULAR_PAYLOAD".utf8)
        try safePayload.write(to: probeURL)

        let inspector = LocalFileInspector()
        let swapper = Task.detached {
            for i in 0..<150 {
                if i % 2 == 0 {
                    _ = unlink(probeURL.path)
                    _ = symlink(secretTarget.path, probeURL.path)
                } else {
                    try? safePayload.write(to: probeURL, options: .atomic)
                }
            }
        }

        for _ in 0..<150 {
            let result = await inspector.inspect(url: probeURL, allowFolderOffer: false)
            switch result {
            case .pastedText(let item):
                #expect(item.text == "SAFE_REGULAR_PAYLOAD")
            case .refused(.fileShortcut), .refused(.fileNotLocal):
                break
            default:
                Issue.record("Unexpected file intake result during symlink swap: \(result)")
            }
        }
        await swapper.value
    }
}
