import Foundation
import ImageIO
import InfinitaryKit
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
public typealias PhonePlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
public typealias PhonePlatformImage = NSImage
#endif

extension Image {
    public init(phoneImage: PhonePlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: phoneImage)
        #elseif canImport(AppKit)
        self.init(nsImage: phoneImage)
        #endif
    }
}

/// A photo the captain adds to a message or a card's reply: scaled to at most 2,048 pixels and sent as a JPEG.
public struct PhonePhoto: Identifiable {
    public let id = UUID()
    public let data: Data
    public let image: PhonePlatformImage
    public var wire: [String: String] { ["mimeType": "image/jpeg", "data": data.base64EncodedString(), "name": "Photo.jpg"] }

    public init(bytes: Data) throws {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
              ] as CFDictionary) else { throw PhoneError.refused(PhoneMessages.phoneComposerPhotoFailed()) }
        try self.init(cgImage: thumbnail)
    }

    #if canImport(UIKit)
    public init(image: UIImage) throws {
        guard let cg = image.cgImage else {
            guard let data = image.jpegData(compressionQuality: 0.85) else {
                throw PhoneError.refused(PhoneMessages.phoneComposerPhotoFailed())
            }
            try self.init(bytes: data)
            return
        }
        try self.init(cgImage: cg)
    }
    #endif

    public init(cgImage thumbnail: CGImage) throws {
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PhoneError.refused(PhoneMessages.phoneComposerPhotoFailed())
        }
        CGImageDestinationAddImage(dest, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw PhoneError.refused(PhoneMessages.phoneComposerPhotoFailed())
        }
        let data = mutable as Data
        guard data.count <= 5 * 1024 * 1024, ((data.count + 2) / 3) * 4 <= PhoneLimits.imageBase64 else {
            throw PhoneError.refused(PhoneMessages.phoneComposerPhotoTooLarge())
        }
        // A whole set holds many photos at once, so a chip keeps a small copy rather than the full decoded picture.
        let side = 132.0
        let width = CGFloat(thumbnail.width)
        let height = CGFloat(thumbnail.height)
        let scale = side / max(1, min(width, height))
        let chipWidth = max(1, Int((width * min(1, scale)).rounded()))
        let chipHeight = max(1, Int((height * min(1, scale)).rounded()))
        let colorSpace = thumbnail.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let chipCG: CGImage
        if let context = CGContext(data: nil, width: chipWidth, height: chipHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.interpolationQuality = .high
            context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: chipWidth, height: chipHeight))
            chipCG = context.makeImage() ?? thumbnail
        } else {
            chipCG = thumbnail
        }
        self.data = data
        #if canImport(UIKit)
        self.image = UIImage(cgImage: chipCG)
        #elseif canImport(AppKit)
        self.image = NSImage(cgImage: chipCG, size: NSSize(width: chipWidth, height: chipHeight))
        #endif
    }
}
