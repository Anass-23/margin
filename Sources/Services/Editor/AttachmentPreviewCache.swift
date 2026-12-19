import AppKit
import PDFKit

/// In-memory cache for attachment images & PDF thumbnails so SwiftUI body re-evaluations never hit disk or rasterize PDFs.
@MainActor
enum AttachmentPreviewCache {
    private static let images = NSCache<NSString, NSImage>()
    private static let pdfThumbs = NSCache<NSString, NSImage>()

    static func image(for url: URL) -> NSImage? {
        let key = url.path as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard let loaded = NSImage(contentsOf: url) else { return nil }
        images.setObject(loaded, forKey: key)
        return loaded
    }

    static func pdfThumbnail(for url: URL) -> NSImage? {
        let key = url.path as NSString
        if let cached = pdfThumbs.object(forKey: key) { return cached }
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else { return nil }
        let thumb = page.thumbnail(of: NSSize(width: 64, height: 84), for: .mediaBox)
        pdfThumbs.setObject(thumb, forKey: key)
        return thumb
    }
}

