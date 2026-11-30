import Foundation
import Fritz
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

struct ChatAttachment: Codable, Equatable, Identifiable, Sendable {
    enum Payload: Codable, Equatable, Sendable {
        case text(String)
        case image(ChatInputImage)
        case projectFile(path: String, root: String)
    }

    var id = UUID()
    let name: String
    let payload: Payload

    var image: ChatInputImage? {
        if case .image(let image) = payload { return image }
        return nil
    }

    var systemImage: String {
        switch payload {
        case .image: "photo"
        case .text: "doc"
        case .projectFile: "link"
        }
    }

    func context(projectPath: String?) -> [String: String] {
        switch payload {
        case .text(let text): ["name": name, "text": text]
        case .image: ["name": name, "type": "image"]
        case .projectFile(let path, let root):
            projectPath == root ? ["name": name, "projectPath": path] : ["name": name, "type": "unavailable project file"]
        }
    }

    static let maximumCount = 8
    static let maximumWireBytes = 700_000
    private static let maximumFileBytes = 16 * 1024 * 1024
    private static let maximumTextBytes = 128 * 1024
    private static let maximumImageBytes = 240 * 1024

    @concurrent static func read(_ url: URL, projectPath: String?) async throws -> Self {
        try Task.checkCancellation()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL else { throw AgentFailure(message: "Choose a local file.") }
        let file = url.resolvingSymlinksInPath().standardizedFileURL
        let name = url.lastPathComponent
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
        guard values.isRegularFile == true else {
            throw AgentFailure(message: "Choose a regular file.")
        }
        let relativePath = projectPath.flatMap { path -> String? in
            let root = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.pathComponents
            let components = file.pathComponents
            guard components.count > root.count, components.starts(with: root) else { return nil }
            return components.dropFirst(root.count).joined(separator: "/")
        }
        func projectFile(or message: String) throws -> Self {
            guard let relativePath, let projectPath else { throw AgentFailure(message: message) }
            return Self(name: name, payload: .projectFile(path: relativePath, root: projectPath))
        }
        guard (values.fileSize ?? 0) <= maximumFileBytes else {
            return try projectFile(or: "Choose a file of 16 MiB or smaller.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumFileBytes + 1) ?? Data()
        guard data.count <= maximumFileBytes else {
            return try projectFile(or: "Choose a file of 16 MiB or smaller.")
        }
        try Task.checkCancellation()
        if values.contentType?.conforms(to: .pdf) == true || data.starts(with: "%PDF-".utf8) {
            let text = try await pdfText(data)
            return Self(name: name, payload: .text(text))
        }
        if let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 {
            return Self(name: name, payload: .image(try jpeg(source)))
        }
        if let text = plainText(data) {
            guard text.utf8.count <= maximumTextBytes else {
                return try projectFile(or: "Choose a text file of 128 KiB or smaller.")
            }
            return Self(name: name, payload: .text(text))
        }
        return try projectFile(or: "Choose a photo, PDF, or a UTF-8 or UTF-16 text file.")
    }

    private static func plainText(_ data: Data) -> String? {
        let hasUTF16BOM = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard let text = String(data: data, encoding: hasUTF16BOM ? .utf16 : .utf8),
              !text.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 12, 13].contains($0.value) })
        else { return nil }
        return text
    }

    private static func pdfText(_ data: Data) async throws -> String {
        guard let document = PDFDocument(data: data), !document.isLocked else {
            throw AgentFailure(message: "Choose a readable, unlocked PDF.")
        }
        guard document.pageCount <= 200 else {
            throw AgentFailure(message: "Choose a PDF with up to 200 pages.")
        }
        var pages: [String] = []
        var bytes = 0
        var scannedPages = 0
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { continue }
            var text = page.string ?? ""
            if !text.contains(where: { !$0.isWhitespace }), let pageRef = page.pageRef {
                scannedPages += 1
                guard scannedPages <= 20 else {
                    throw AgentFailure(message: "Choose a PDF with up to 20 scanned pages, or attach a searchable copy.")
                }
                if let image = autoreleasepool(invoking: { rasterize(pageRef) }) {
                    let observations = try await RecognizeTextRequest().perform(on: image)
                    text = observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                }
            }
            guard text.contains(where: { !$0.isWhitespace }) else { continue }
            let excerpt = "Page \(index + 1)\n\(text)"
            bytes += excerpt.utf8.count + 2
            guard bytes <= maximumTextBytes else {
                throw AgentFailure(message: "Choose a PDF with up to 128 KiB of text.")
            }
            pages.append(excerpt)
        }
        guard !pages.isEmpty else {
            throw AgentFailure(message: "No text was found in this PDF. Attach the pages as images or use a searchable copy.")
        }
        return pages.joined(separator: "\n\n")
    }

    private static func rasterize(_ page: CGPDFPage) -> CGImage? {
        let bounds = page.getBoxRect(.cropBox)
        let longest = max(bounds.width, bounds.height)
        guard longest.isFinite, longest > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = 1800 / longest
        let rotated = page.rotationAngle % 180 != 0
        let width = max(1, Int(((rotated ? bounds.height : bounds.width) * scale).rounded()))
        let height = max(1, Int(((rotated ? bounds.width : bounds.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private static func jpeg(_ source: CGImageSource) throws -> ChatInputImage {
        let index = CGImageSourceGetPrimaryImageIndex(source)
        for pixels in [1600, 1000, 640] {
            try Task.checkCancellation()
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ] as CFDictionary
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, index, options) else { break }
            let bytes = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(output, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            if CGImageDestinationFinalize(output), bytes.length <= maximumImageBytes {
                return ChatInputImage(mediaType: "image/jpeg", base64: bytes.base64EncodedString())
            }
        }
        throw AgentFailure(message: "Could not prepare this image. Try a smaller JPEG, PNG, or HEIC photo.")
    }
}

struct ChatInputImage: Codable, Equatable, Sendable {
    let mediaType: String
    let base64: String
}

struct SentChatAttachments: Codable, Sendable {
    let names: [String]
    let files: [ChatAttachment]

    init(_ files: [ChatAttachment]) {
        self.names = files.map(\.name)
        self.files = files
    }
}
