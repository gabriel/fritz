import CryptoKit
import Darwin
import Foundation
import Fritz

/// Freeze the approved bytes before showing the review. Never reopen paths during upload.
struct StaticSite: Sendable {
    struct Asset: Sendable {
        let data: Data
        let type: String
        let hash: String

        init(_ data: Data, type: String) {
            self.data = data
            self.type = type
            // Cloudflare accepts up to 32 hex digits. Distinguish identical bytes served as different types.
            var digest = SHA256()
            digest.update(data: Data((type + "\0").utf8))
            digest.update(data: data)
            hash = digest.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
        }
    }

    let files: [String: Asset]
    let review: String

    private static let types = [
        "html": "text/html; charset=utf-8", "css": "text/css; charset=utf-8",
        "js": "text/javascript; charset=utf-8", "mjs": "text/javascript; charset=utf-8",
        "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "gif": "image/gif", "webp": "image/webp", "ico": "image/x-icon", "avif": "image/avif",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf",
        "webmanifest": "application/manifest+json", "json": "application/json", "xml": "application/xml",
        "txt": "text/plain; charset=utf-8", "mp4": "video/mp4", "mp3": "audio/mpeg", "pdf": "application/pdf",
    ]

    static func prepare(_ args: [String: String], folder: URL?) async throws -> StaticSite {
        guard args.count == 2, args["name"] != nil else { throw invalidSource }
        if let html = args["html"], !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           html.unicodeScalars.count <= 24_000 {
            return StaticSite(files: ["/index.html": Asset(Data(html.utf8), type: types["html"]!)], review: html)
        }
        guard let directory = args["directory"], !directory.isEmpty, directory.utf8.count <= 512, let folder,
              directory == "." || directory.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ valid(String($0)) })
        else { throw invalidSource }

        // Resolve only the user-selected root. macOS can spell it through a system
        // symlink (e.g. /var). Never follow a link in a model-supplied path.
        let base = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard base >= 0 else { throw AgentFailure(message: "Reattach a readable project folder.") }
        defer { close(base) }
        let fd = openat(base, directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw AgentFailure(message: "Choose a readable site directory without symbolic links.") }
        defer { close(fd) }
        let root = directory == "." ? folder : folder.appendingPathComponent(directory, isDirectory: true)
        var files: [String: Asset] = [:]
        var remaining = 16 * 1_048_576
        var entries = 0
        let unavailable = AgentFailure(message: "Use a readable, built site folder without links or special files.")
        var failed = false
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles], errorHandler: { _, _ in failed = true; return false }) else { throw unavailable }
        while let url = items.nextObject() as? URL {
            try Task.checkCancellation()
            entries += 1
            guard entries <= 400, items.level <= 16 else {
                throw AgentFailure(message: "Limit the site to 400 entries and 16 directory levels.")
            }
            guard valid(url.lastPathComponent) else {
                throw AgentFailure(message: "Use web-safe file names and exclude node_modules from the public folder.")
            }
            guard let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  info.isSymbolicLink == false else {
                throw AgentFailure(message: "Remove symbolic links and unreadable entries from the site.")
            }
            if info.isDirectory == true { continue }
            guard let type = types[url.pathExtension.lowercased()],
                  !["package.json", "package-lock.json", "wrangler.json"].contains(url.lastPathComponent.lowercased()) else {
                throw AgentFailure(message: "The folder contains unsupported files. Use a build folder with only public web assets.")
            }
            let relative = url.pathComponents.suffix(items.level).joined(separator: "/")
            let path = "/" + relative
            let descriptor = openat(fd, relative, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw unavailable }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var status = stat()
            guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_nlink == 1 else {
                throw AgentFailure(message: "Only regular files without hard links can be published.")
            }
            guard files.count < 200, status.st_size <= remaining else {
                throw AgentFailure(message: "Limit the public site to 200 files and 16 MiB total.")
            }
            let data: Data
            do { data = try handle.read(upToCount: Int(status.st_size) + 1) ?? Data() }
            catch { throw unavailable }
            guard data.count == status.st_size, files[path] == nil else { throw unavailable }
            remaining -= data.count
            files[path] = Asset(data, type: type)
        }
        guard !failed else { throw unavailable }
        guard let index = files["/index.html"], !index.data.isEmpty else {
            throw AgentFailure(message: "Choose a public build folder with index.html at its root.")
        }
        let list = files.keys.sorted().map { "\($0) (\(files[$0]!.data.count) bytes)" }.joined(separator: "\n")
        return StaticSite(files: files, review: "Public files from \(root.path)\n\(list)")
    }

    private static func valid(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-zA-Z0-9_~-][a-zA-Z0-9._~ -]*/) != nil && name.lowercased() != "node_modules"
    }

    private static let invalidSource = AgentFailure(message: "Supply either html or a public directory relative to the attached folder.")
}
