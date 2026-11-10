import AppKit
import PDFKit
import UniformTypeIdentifiers

/// One file the human dropped on the chat, read locally. Nothing leaves the Mac
/// until the human presses Send.
struct ChatDroppedFile {
    var name: String
    var type: UTType
    var data: Data
}

/// What a drop delivered: SwiftUI item providers (the chat tile), or file URLs
/// and promises read from the dragging pasteboard while the drop is performed
/// (the message box, which is an AppKit text view).
enum ChatDropSource {
    case providers([NSItemProvider])
    case files(urls: [URL], promises: [NSFilePromiseReceiver])
    static func pasteboard(_ board: NSPasteboard) -> ChatDropSource {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let promises = urls.isEmpty ? board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? [] : []
        return .files(urls: urls, promises: promises)
    }
}

enum ChatDropKind { case image, document }

enum ChatDropIntake {
    static let imageTypes: [UTType] = [.png, .jpeg, .heic, .gif, .tiff]
    /// Types the chat tile accepts. Files arrive as file URLs; Mail offers a
    /// promised message file instead.
    /// Mail offers a dragged message as a promised .eml file ("com.apple.mail.email").
    static let emailTypes: [UTType] = [.emailMessage] + [UTType("com.apple.mail.email")].compactMap { $0 }
    static let documentTypes: [UTType] = [.pdf, .rtf, .json, .commaSeparatedText, .plainText] + emailTypes
    static var acceptedTypes: [UTType] { [.fileURL] + imageTypes + documentTypes }
    /// Largest file read from disk. Images are then resized; documents are
    /// bounded after their text is extracted.
    static let maxFileBytes = 32_000_000

    static func kind(_ type: UTType) -> ChatDropKind? {
        if imageTypes.contains(where: { type.conforms(to: $0) }) { return .image }
        if documentTypes.contains(where: { type.conforms(to: $0) }) { return .document }
        return nil
    }
    static func type(of url: URL) -> UTType? {
        if url.pathExtension.lowercased() == "eml" { return .emailMessage }
        return (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
    }

    /// Reads every dropped file it understands. Unsupported or unreadable items
    /// are counted so the chat can say some were left out.
    static func load(_ source: ChatDropSource) async -> (files: [ChatDroppedFile], skipped: Int) {
        switch source {
        case .providers(let providers): return await load(providers)
        case .files(let urls, let promises): return await load(urls: urls, promises: promises)
        }
    }
    static func carriesFiles(_ board: NSPasteboard) -> Bool {
        board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ||
        board.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
    }
    static func read(_ url: URL) -> ChatDroppedFile? {
        guard url.isFileURL, let type = type(of: url), kind(type) != nil else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, size <= maxFileBytes, let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= maxFileBytes else { return nil }
        return ChatDroppedFile(name: url.lastPathComponent, type: type, data: data)
    }

    private static func load(_ providers: [NSItemProvider]) async -> (files: [ChatDroppedFile], skipped: Int) {
        var files: [ChatDroppedFile] = [], skipped = 0
        for provider in providers {
            if let file = await loadOne(provider) { files.append(file) } else { skipped += 1 }
        }
        return (files, skipped)
    }
    private static func loadOne(_ provider: NSItemProvider) async -> ChatDroppedFile? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { done in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
            }
            if let url, let file = read(url) { return file }
        }
        // Promised or in-memory items: read the file while the provider keeps it.
        guard let identifier = provider.registeredTypeIdentifiers.first(where: { UTType($0).flatMap(kind) != nil }),
              let type = UTType(identifier) else { return nil }
        let name = provider.suggestedName
        return await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                guard let url, var file = read(url) else { done.resume(returning: nil); return }
                file.type = type
                if let name, !name.isEmpty { file.name = name }
                done.resume(returning: file)
            }
        }
    }
    private static func load(urls: [URL], promises: [NSFilePromiseReceiver]) async -> (files: [ChatDroppedFile], skipped: Int) {
        var files: [ChatDroppedFile] = [], skipped = 0
        for url in urls { if let file = read(url) { files.append(file) } else { skipped += 1 } }
        for promise in promises {
            let received = await receive(promise)
            files += received.files; skipped += received.skipped
        }
        return (files, skipped)
    }
    /// Promised files land in a private temporary folder, are read, then removed.
    private static func receive(_ promise: NSFilePromiseReceiver) async -> (files: [ChatDroppedFile], skipped: Int) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("3po-dropped-" + UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return ([], max(1, promise.fileNames.count)) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let expected = max(1, promise.fileNames.count)
        // One serial queue owns the collected state; a slow or silent sender
        // stops being waited for after 20 seconds.
        let serial = DispatchQueue(label: "3po.chat-drop-promise")
        let queue = OperationQueue(); queue.underlyingQueue = serial; queue.maxConcurrentOperationCount = 1
        return await withCheckedContinuation { done in
            final class Collector: @unchecked Sendable { var files: [ChatDroppedFile] = []; var skipped = 0; var finished = 0; var resumed = false }
            let state = Collector()
            func finish() { guard !state.resumed else { return }; state.resumed = true; done.resume(returning: (state.files, state.skipped + max(0, expected - state.finished))) }
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                if error == nil, let file = read(url) { state.files.append(file) } else { state.skipped += 1 }
                state.finished += 1
                if state.finished >= expected { finish() }
            }
            serial.asyncAfter(deadline: .now() + 20) { finish() }
        }
    }
}

/// Local text extraction for dropped documents. Nothing here calls the AI.
enum ChatDocumentExtraction {
    struct Result { var name: String; var kind: String; var pageCount: Int?; var text: String }
    static func extract(_ file: ChatDroppedFile) throws -> Result {
        guard file.data.count <= ChatDropIntake.maxFileBytes else { throw ChatDocumentFailure.size }
        if file.type.conforms(to: .pdf) { return try pdf(file) }
        if ChatDropIntake.emailTypes.contains(where: { file.type.conforms(to: $0) }) || file.name.lowercased().hasSuffix(".eml") {
            guard let message = try? ChatEmailMessage.parse(file.data) else { throw ChatDocumentFailure.format }
            return Result(name: message.title, kind: "email", pageCount: nil, text: message.documentText)
        }
        if file.type.conforms(to: .rtf) {
            guard let text = try? NSAttributedString(data: file.data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil).string else { throw ChatDocumentFailure.format }
            return Result(name: file.name, kind: "text", pageCount: nil, text: text)
        }
        if ChatDropIntake.kind(file.type) == .document { return Result(name: file.name, kind: "text", pageCount: nil, text: try plain(file.data)) }
        throw ChatDocumentFailure.format
    }
    /// Reads pages only until the kept-text bound is passed.
    static func pdf(_ file: ChatDroppedFile) throws -> Result {
        guard let document = PDFDocument(data: file.data) else { throw ChatDocumentFailure.format }
        guard !document.isLocked else { throw ChatDocumentFailure.locked }
        var pages: [String] = [], bytes = 0
        for index in 0..<document.pageCount {
            guard bytes <= ChatDocumentRules.textByteLimit else { break }
            let text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { pages.append(text); bytes += text.utf8.count + 2 }
        }
        guard !pages.isEmpty else { throw ChatDocumentFailure.empty }
        return Result(name: file.name, kind: "pdf", pageCount: document.pageCount, text: pages.joined(separator: "\n\n"))
    }
    /// UTF-8 or UTF-16 text; binary content (NUL bytes without a UTF-16 mark) is refused.
    static func plain(_ data: Data) throws -> String {
        let bom = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        if bom, let text = String(data: data, encoding: .utf16) { return text }
        guard !data.prefix(8192).contains(0) else { throw ChatDocumentFailure.format }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        throw ChatDocumentFailure.format
    }
}
