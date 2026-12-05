import CoreGraphics
import Foundation
import ImageIO
import InfinitaryKit
@testable import InfinitaryUI
import Testing
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

struct CardMediaAndLogTests {
    private static func makePNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    @Test func logBlocksSplitLongLinesAndLineCaps() {
        #expect(PhoneLogBlocks.split("one\ntwo") == ["one\ntwo"])

        let manyLines = (0..<(PhoneLogBlocks.blockLines + 5)).map { "line \($0)" }.joined(separator: "\n")
        let lineSplit = PhoneLogBlocks.split(manyLines)
        #expect(lineSplit.count == 2)

        let overlong = String(repeating: "x", count: PhoneLogBlocks.blockLength + 25)
        let charSplit = PhoneLogBlocks.split(overlong)
        #expect(charSplit.count == 2)
        #expect(charSplit[0].count == PhoneLogBlocks.blockLength)
        #expect(charSplit[1].count == 25)

        #expect(PhoneLogSize.words(0) == "0 B")
        #expect(PhoneLogSize.words(2048) == "2 KB")
        #expect(PhoneLogSize.words(3 * 1024 * 1024) == "3.0 MB")
    }

    @Test @MainActor func cardMediaZoomAndSoundClockBehaveAcrossPlatforms() {
        let zoom = CardMediaZoom(width: 1200, height: 800, drawing: false)
        #expect(CardMediaZoom.deepest == 8)
        #expect(zoom.doubleTapScale(room: CGSize(width: 600, height: 400)) == 2)
        #expect(CardDrawing.prefix == "data:image/svg+xml;charset=utf-8,")

        #if canImport(AppKit)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        scroll.allowsMagnification = true
        scroll.minMagnification = 1
        scroll.maxMagnification = CardMediaZoom.deepest
        scroll.magnification = 3
        #expect(scroll.magnification == 3)
        CardMediaZoom.fit(scroll)
        let deadline = Date().addingTimeInterval(1.0)
        while abs(scroll.magnification - 1.0) > 0.01 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        #expect(abs(scroll.magnification - 1.0) <= 0.01)
        #endif

        #expect(CardSound.clock(-5) == "0:00")
        #expect(CardSound.clock(65) == "1:05")
        #expect(CardSound.clock(754) == "12:34")
    }

    @Test @MainActor func phonePhotoAndSentThumbnailDecodeAndScaleCrossPlatform() throws {
        let widePNG = try Self.makePNG(width: 600, height: 120)
        let photo = try PhonePhoto(bytes: widePNG)
        #expect(!photo.data.isEmpty)
        #expect(photo.wire["mimeType"] == "image/jpeg")
        #expect(photo.wire["data"] == photo.data.base64EncodedString())
        #expect(photo.image.size.width == 600 && photo.image.size.height == 120)

        let hugePNG = try Self.makePNG(width: 3000, height: 1500)
        let scaled = try PhonePhoto(bytes: hugePNG)
        #expect(scaled.image.size.width == 264 && scaled.image.size.height == 132)
        let decodedJPEG = try #require(CGImageSourceCreateWithData(scaled.data as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(decodedJPEG, 0, nil) as? [CFString: Any])
        #expect((props[kCGImagePropertyPixelWidth] as? Int) == 2048)
        #expect((props[kCGImagePropertyPixelHeight] as? Int) == 1024)

        #expect(throws: PhoneError.self) {
            _ = try PhonePhoto(bytes: Data("not-an-image".utf8))
        }

        let thumb = try #require(PhoneSentPictureRow.small(widePNG))
        #expect(thumb.size.width > 0 && thumb.size.height > 0)
        #expect(PhoneSentPictureRow.small(Data("bad".utf8)) == nil)
    }

    @Test func textSizeScalesForBodyMetrics() {
        #expect(PhoneTextSize.macBody == 14)
        #if canImport(AppKit)
        #expect(PhoneTextSize.scale(for: .large) == 1.0)
        #expect(PhoneTextSize.scale(for: .xxxLarge) > 1.0)
        #expect(PhoneTextSize.scale(for: .accessibility5) == PhoneTextSize.scale(for: .xxxLarge))
        #elseif canImport(UIKit)
        #expect(PhoneTextSize.scale(for: .large) > 1.0)
        #expect(PhoneTextSize.scale(for: .accessibilityExtraExtraExtraLarge) == PhoneTextSize.scale(for: .extraExtraExtraLarge))
        #endif
    }
}
