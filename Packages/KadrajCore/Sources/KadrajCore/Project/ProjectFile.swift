import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The `.kadraj` package: `project.json` plus one lossless PNG per image.
///
/// The original pixels stay in the package so every annotation remains editable. That includes whatever sits under a
/// redaction, which is why the app warns before a project with redactions is saved.
public enum ProjectFile {
    public static let currentVersion = 1
    public static let fileExtension = "kadraj"
    static let manifestName = "project.json"
    static let imageFolder = "images"

    private struct Header: Codable { var formatVersion: Int }

    private struct Manifest: Codable {
        var formatVersion: Int
        var createdWith: String
        var document: AnnotationDocument
        var images: [String: String]
    }

    public static func write(_ document: AnnotationDocument, images: ImageStore, to url: URL, generator: String = "Kadraj") throws {
        var files: [String: FileWrapper] = [:]
        var names: [String: String] = [:]
        for id in document.imageIDs {
            guard let image = images[id] else { throw KadrajError.projectCorrupt }
            let name = "\(id.uuidString.lowercased()).png"
            files[name] = FileWrapper(regularFileWithContents: try ImageExporter.encode(image, options: .init(format: .png, scale: document.scale)))
            names[id.uuidString] = name
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifest = Manifest(formatVersion: currentVersion, createdWith: generator, document: document, images: names)
        let root = FileWrapper(directoryWithFileWrappers: [
            manifestName: FileWrapper(regularFileWithContents: try encoder.encode(manifest)),
            imageFolder: FileWrapper(directoryWithFileWrappers: files)
        ])
        do {
            try root.write(to: url, options: .atomic, originalContentsURL: nil)
        } catch {
            throw DiskSpace.isOutOfSpace(error) ? KadrajError.diskFull : error
        }
    }

    public static func read(_ url: URL) throws -> (document: AnnotationDocument, images: ImageStore) {
        guard let data = try? Data(contentsOf: url.appending(path: manifestName)) else { throw KadrajError.fileNotReadable }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { throw KadrajError.projectCorrupt }
        guard header.formatVersion <= currentVersion else { throw KadrajError.projectTooNew(version: header.formatVersion) }
        guard header.formatVersion >= 1, let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { throw KadrajError.projectCorrupt }
        let store = ImageStore()
        for id in manifest.document.imageIDs {
            // Only plain file names inside the images folder are accepted.
            guard let name = manifest.images[id.uuidString], !name.contains("/"), !name.hasPrefix("."),
                  let image = try? ImageLoader.load(url.appending(path: imageFolder).appending(path: name)).image else { throw KadrajError.projectCorrupt }
            store.add(image, id: id)
        }
        var document = manifest.document
        guard document.canvas.width >= 1, document.canvas.height >= 1, document.canvas.width < 100_000, document.canvas.height < 100_000,
              document.canvas.minX.isFinite, document.canvas.minY.isFinite else { throw KadrajError.projectCorrupt }
        document.compactCounters()
        return (document, store)
    }
}

public enum ImageLoader {
    /// Decodes an image with its orientation applied and reports pixels per point from its DPI.
    public static func load(_ url: URL) throws -> (image: CGImage, scale: CGFloat) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw KadrajError.fileNotReadable }
        return try load(source)
    }

    public static func load(_ data: Data) throws -> (image: CGImage, scale: CGFloat) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw KadrajError.fileNotReadable }
        return try load(source)
    }

    private static func load(_ source: CGImageSource) throws -> (image: CGImage, scale: CGFloat) {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let dpi = properties[kCGImagePropertyDPIWidth] as? Double ?? 72
        let image: CGImage?
        if orientation == 1 {
            image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        } else {
            let longest = max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: longest
            ] as CFDictionary)
        }
        guard let image else { throw KadrajError.fileNotReadable }
        return (image, dpi >= 140 ? 2 : 1)
    }

    /// Small preview without decoding the whole file.
    public static func thumbnail(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel, kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}
