import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageFormat: String, Codable, CaseIterable, Sendable {
    case png, jpeg, heic, tiff, webp

    public var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        case .tiff: .tiff
        case .webp: .webP
        }
    }

    public var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    public var isLossy: Bool { self == .jpeg || self == .heic || self == .webp }
    public var supportsAlpha: Bool { self != .jpeg }

    public var maxDimension: Int {
        switch self {
        case .jpeg: 65_500
        case .heic: 16_384
        case .webp: 16_383
        case .png, .tiff: 200_000
        }
    }

    /// Formats the installed system can encode. WebP only appears if ImageIO really writes it.
    public static let available: [ImageFormat] = {
        let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return allCases.filter { writable.contains($0.type.identifier) }
    }()
}

public struct ImageExportOptions: Sendable, Equatable {
    public var format: ImageFormat
    public var quality: Double
    /// Pixels per point of the source.
    public var scale: CGFloat
    /// Resample a Retina picture to one pixel per point.
    public var downscaleTo1x: Bool
    public var convertToSRGB: Bool

    public init(format: ImageFormat = .png, quality: Double = 0.9, scale: CGFloat = 1, downscaleTo1x: Bool = false, convertToSRGB: Bool = false) {
        self.format = format
        self.quality = quality
        self.scale = scale
        self.downscaleTo1x = downscaleTo1x
        self.convertToSRGB = convertToSRGB
    }
}

public enum ImageExporter {
    public static func encode(_ source: CGImage, options: ImageExportOptions) throws -> Data {
        guard ImageFormat.available.contains(options.format) else { throw KadrajError.unsupportedFormat(options.format.rawValue) }
        var image = source
        var scale = max(1, options.scale)
        if options.downscaleTo1x, scale > 1 {
            image = try image.resized(to: CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
            scale = 1
        }
        let limit = options.format.maxDimension
        guard image.width <= limit, image.height <= limit else { throw KadrajError.imageTooLarge(maxDimension: limit) }
        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let flatten = hasAlpha && !options.format.supportsAlpha
        if flatten || options.convertToSRGB {
            let bitmap = try Bitmap(width: image.width, height: image.height, colorSpace: options.convertToSRGB ? Bitmap.sRGB : image.colorSpace)
            let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            if flatten {
                bitmap.context.setFillColor(CGColor(gray: 1, alpha: 1))
                bitmap.context.fill(rect)
            }
            bitmap.context.draw(image, in: rect)
            image = try bitmap.makeImage()
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, options.format.type.identifier as CFString, 1, nil) else {
            throw KadrajError.encodingFailed
        }
        let dpi = 72 * scale
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        if options.format.isLossy { properties[kCGImageDestinationLossyCompressionQuality] = options.quality.clamped(to: 0.1...1) }
        if options.format == .tiff { properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw KadrajError.encodingFailed }
        return data as Data
    }

    /// Encodes and writes atomically, turning "no space left" into a typed error.
    public static func write(_ image: CGImage, options: ImageExportOptions, to url: URL) throws {
        let data = try encode(image, options: options)
        try writeFile(data, to: url)
    }

    public static func writeFile(_ data: Data, to url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw DiskSpace.isOutOfSpace(error) ? KadrajError.diskFull : error
        }
    }
}
