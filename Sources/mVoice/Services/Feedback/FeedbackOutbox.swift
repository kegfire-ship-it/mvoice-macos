import AppKit
import Combine
import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers

/// One feedback report as it waits on disk until the server accepts it.
struct FeedbackReport: Codable, Equatable {
    var id: UUID
    var createdAt: Date
    var text: String
    var email: String?
    var appVersion: String
    /// Filled only when the user leaves «Отправить технические данные» on.
    var system: [String: String]?
    /// File names inside the report's folder, in the order the user attached them.
    var attachments: [String]
}

enum FeedbackSendResult: Equatable {
    case sent
    /// No connection: the report stays on disk and goes out when the network is back.
    case offline
    /// The server did not take it: the report stays on disk and is retried later.
    case failed
    /// The server refused it for good (400, 413 after shrinking screenshots, 415, 422).
    /// It stays on disk, out of the automatic retries, until the user retries or deletes it.
    case rejected(status: Int)
}

/// A report the server refused, kept so the user can see it and try again.
struct FeedbackRejection: Codable, Equatable, Identifiable {
    var report: FeedbackReport
    var status: Int
    var rejectedAt: Date
    var id: UUID { self.report.id }
}

/// Feedback goes to disk first, then to the server. Anything not accepted stays in
/// Application Support and is resent on launch, when the network comes back, and every
/// few minutes, so closing the app or losing Wi‑Fi never loses a report.
@MainActor
final class FeedbackOutbox: ObservableObject {
    static let shared = FeedbackOutbox()

    /// Reports the server refused, oldest first. Shown in the sidebar and the feedback sheet.
    @Published private(set) var rejected: [FeedbackRejection] = []

    static let endpoint: URL = {
        #if DEBUG
        // Local testing against tools/feedback-server: MVOICE_FEEDBACK_ENDPOINT=http://127.0.0.1:8787/mvoice/feedback
        if let override = ProcessInfo.processInfo.environment["MVOICE_FEEDBACK_ENDPOINT"],
           let url = URL(string: override)
        {
            return url
        }
        #endif
        return URL(string: "https://maxkegfire.com/mvoice/feedback")!
    }()
    static let maxAttachmentBytes = 10 * 1024 * 1024
    static let maxAttachments = 3

    private let directory: URL
    private let session: URLSession
    private var monitor: NWPathMonitor?
    private var timer: Timer?
    private var isFlushing = false
    /// Last network state from NWPathMonitor; any send error while it is down means offline.
    private var isNetworkUp = true
    private var started = false

    init(directory: URL? = nil, session: URLSession? = nil) {
        var directory = directory
        #if DEBUG
        // A test copy of the app must not share the real outbox: MVOICE_FEEDBACK_OUTBOX=/tmp/outbox
        if directory == nil, let override = ProcessInfo.processInfo.environment["MVOICE_FEEDBACK_OUTBOX"] {
            directory = URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        self.directory = directory ?? AppSlot.applicationSupport
            .appendingPathComponent("mVoice/FeedbackOutbox", isDirectory: true)
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 120
            config.waitsForConnectivity = false
            self.session = URLSession(configuration: config)
        }
    }

    /// Starts background retries. Safe to call more than once.
    func start() {
        guard !self.started else { return }
        self.started = true

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let up = path.status == .satisfied
            Task { @MainActor in
                FeedbackOutbox.shared.isNetworkUp = up
                if up { await FeedbackOutbox.shared.flush() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "mvoice.feedback.path"))
        self.monitor = monitor

        self.timer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { _ in
            Task { @MainActor in await FeedbackOutbox.shared.flush() }
        }
        self.reloadRejected()
        Task { await self.flush() }
    }

    // MARK: - Writing

    /// Saves the report and its files. Throws only if the disk refuses.
    func enqueue(text: String, email: String?, includeSystem: Bool, attachments: [URL]) throws -> FeedbackReport {
        let id = UUID()
        let folder = self.directory.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var names: [String] = []
        for (index, source) in attachments.prefix(Self.maxAttachments).enumerated() {
            let ext = source.pathExtension.isEmpty ? "bin" : source.pathExtension.lowercased()
            let name = "file\(index + 1).\(ext)"
            try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(name))
            names.append(name)
        }

        let report = FeedbackReport(
            id: id,
            createdAt: Date(),
            text: text,
            email: email,
            appVersion: FeedbackSystemInfo.appVersion,
            system: includeSystem ? FeedbackSystemInfo.collect() : nil,
            attachments: names
        )
        let data = try JSONEncoder.feedback.encode(report)
        try data.write(to: folder.appendingPathComponent("report.json"), options: .atomic)
        return report
    }

    // MARK: - Sending

    /// Sends one report now. On anything but success it stays queued.
    func send(_ id: UUID) async -> FeedbackSendResult {
        let folder = self.directory.appendingPathComponent(id.uuidString, isDirectory: true)
        guard let report = Self.load(folder) else { return .failed }
        return await self.upload(report, folder: folder)
    }

    /// The user pressed «Повторить»: the report leaves the rejected list and goes out again.
    func retry(_ id: UUID) async -> FeedbackSendResult {
        let folder = self.directory.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(Self.rejectedFile))
        self.reloadRejected()
        return await self.send(id)
    }

    /// The user gave up on a refused report.
    func discard(_ id: UUID) {
        try? FileManager.default.removeItem(at: self.directory.appendingPathComponent(id.uuidString, isDirectory: true))
        self.reloadRejected()
    }

    /// Resends everything still on disk, oldest first. Refused reports wait for the user.
    func flush() async {
        guard !self.isFlushing else { return }
        self.isFlushing = true
        defer { self.isFlushing = false }

        let folders = (try? FileManager.default.contentsOfDirectory(
            at: self.directory, includingPropertiesForKeys: nil
        )) ?? []
        let reports = folders
            .filter { !FileManager.default.fileExists(atPath: $0.appendingPathComponent(Self.rejectedFile).path) }
            .compactMap { folder in Self.load(folder).map { ($0, folder) } }
            .sorted { $0.0.createdAt < $1.0.createdAt }
        for (report, folder) in reports {
            if await self.upload(report, folder: folder) == .offline { break }
        }
    }

    private func upload(_ report: FeedbackReport, folder: URL) async -> FeedbackSendResult {
        var report = report
        // A file that vanished from the folder must not take the text down with it.
        let present = report.attachments.filter {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        if present != report.attachments {
            report.attachments = present
            Self.save(report, folder: folder)
        }

        var shrinkLevel = 0
        while true {
            let status: Int
            switch await self.post(report, folder: folder) {
            case let .status(code): status = code
            case let .result(result): return result
            }
            switch status {
            case 200 ..< 300:
                try? FileManager.default.removeItem(at: folder)
                AnalyticsService.shared.recordFeedbackSent()
                return .sent
            case 413 where shrinkLevel < Self.shrinkSteps.count && Self.hasImages(report):
                // Too large: send the screenshots again as smaller JPEGs.
                report = Self.shrink(report, folder: folder, step: Self.shrinkSteps[shrinkLevel])
                shrinkLevel += 1
                Self.save(report, folder: folder)
                continue
            case 400, 413, 415, 422:
                // Retrying unchanged will not help. Keep it and tell the user.
                self.markRejected(report, status: status, folder: folder)
                return .rejected(status: status)
            default:
                return .failed
            }
        }
    }

    private enum PostOutcome { case status(Int), result(FeedbackSendResult) }

    private func post(_ report: FeedbackReport, folder: URL) async -> PostOutcome {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        let boundary = "mvoice-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("mVoice/\(report.appVersion)", forHTTPHeaderField: "User-Agent")
        guard let body = Self.multipartBody(report, folder: folder, boundary: boundary) else {
            return .result(.failed)
        }
        do {
            let (_, response) = try await self.session.upload(for: request, from: body)
            return .status((response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError where Self.offlineCodes.contains(error.code) {
            return .result(.offline)
        } catch {
            return .result(self.isNetworkUp ? .failed : .offline)
        }
    }

    // MARK: - Refused reports

    private static let rejectedFile = "rejected.json"

    private func markRejected(_ report: FeedbackReport, status: Int, folder: URL) {
        let rejection = FeedbackRejection(report: report, status: status, rejectedAt: Date())
        if let data = try? JSONEncoder.feedback.encode(rejection) {
            try? data.write(to: folder.appendingPathComponent(Self.rejectedFile), options: .atomic)
        }
        self.reloadRejected()
    }

    private func reloadRejected() {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: self.directory, includingPropertiesForKeys: nil
        )) ?? []
        let list = folders.compactMap { folder -> FeedbackRejection? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.rejectedFile)) else { return nil }
            return try? JSONDecoder.feedback.decode(FeedbackRejection.self, from: data)
        }
        .sorted { $0.report.createdAt < $1.report.createdAt }
        if list != self.rejected { self.rejected = list }
    }

    // MARK: - Shrinking screenshots after 413

    /// Each 413 moves one step down: longest side in pixels and JPEG quality.
    private static let shrinkSteps: [(maxPixels: Int, quality: Double)] = [(2400, 0.8), (1600, 0.6), (1000, 0.5)]
    private static let shrinkableExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "webp", "bmp"]

    private static func hasImages(_ report: FeedbackReport) -> Bool {
        report.attachments.contains { self.shrinkableExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    /// Rewrites every image attachment as a smaller JPEG (`fileN.jpg`). Other files stay as they are.
    static func shrink(_ report: FeedbackReport, folder: URL, step: (maxPixels: Int, quality: Double)) -> FeedbackReport {
        var report = report
        report.attachments = report.attachments.map { name in
            let ext = (name as NSString).pathExtension.lowercased()
            guard self.shrinkableExtensions.contains(ext) else { return name }
            let source = folder.appendingPathComponent(name)
            let base = (name as NSString).deletingPathExtension
            let target = folder.appendingPathComponent("\(base).jpg")
            let temp = folder.appendingPathComponent("\(base).shrink.jpg")
            guard
                let image = CGImageSourceCreateWithURL(source as CFURL, nil),
                let thumb = CGImageSourceCreateThumbnailAtIndex(image, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: step.maxPixels,
                ] as CFDictionary),
                let destination = CGImageDestinationCreateWithURL(temp as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { return name }
            CGImageDestinationAddImage(destination, thumb, [
                kCGImageDestinationLossyCompressionQuality: step.quality,
            ] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                try? FileManager.default.removeItem(at: temp)
                return name
            }
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: target)
            do {
                try FileManager.default.moveItem(at: temp, to: target)
            } catch {
                return name
            }
            return target.lastPathComponent
        }
        return report
    }

    private static func save(_ report: FeedbackReport, folder: URL) {
        guard let data = try? JSONEncoder.feedback.encode(report) else { return }
        try? data.write(to: folder.appendingPathComponent("report.json"), options: .atomic)
    }

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
        .internationalRoamingOff, .cannotFindHost, .dnsLookupFailed,
    ]

    private static func load(_ folder: URL) -> FeedbackReport? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("report.json")) else { return nil }
        return try? JSONDecoder.feedback.decode(FeedbackReport.self, from: data)
    }

    private static func multipartBody(_ report: FeedbackReport, folder: URL, boundary: String) -> Data? {
        guard let json = try? JSONEncoder.feedback.encode(report) else { return nil }
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"report\"\r\n")
        append("Content-Type: application/json\r\n\r\n")
        body.append(json)
        append("\r\n")

        for name in report.attachments {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"files\"; filename=\"\(name)\"\r\n")
            append("Content-Type: \(Self.mimeType(for: name))\r\n\r\n")
            body.append(data)
            append("\r\n")
        }
        append("--\(boundary)--\r\n")
        return body
    }

    private static func mimeType(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "heic": "image/heic"
        case "gif": "image/gif"
        case "mov": "video/quicktime"
        case "mp4": "video/mp4"
        case "pdf": "application/pdf"
        case "txt", "log": "text/plain"
        default: "application/octet-stream"
        }
    }
}

private extension JSONEncoder {
    static var feedback: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var feedback: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// What «Отправить технические данные» adds. No logs, no dictation text, no user name.
enum FeedbackSystemInfo {
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    static func collect() -> [String: String] {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let memory = ProcessInfo.processInfo.physicalMemory / 1_073_741_824
        return [
            "app": "mVoice \(self.appVersion) (\(self.appBuild))",
            "macOS": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "mac": self.sysctl("hw.model") ?? "?",
            "chip": self.sysctl("machdep.cpu.brand_string") ?? "?",
            "memory": "\(memory) GB",
            "speechModel": SettingsStore.shared.selectedSpeechModel.displayName,
            "language": Locale.preferredLanguages.first ?? "?",
        ]
    }

    /// The same list as the user sees it under «Подробнее».
    static func summary() -> String {
        let info = self.collect()
        return [
            "\(info["app"] ?? "") · macOS \(info["macOS"] ?? "")",
            "\(info["chip"] ?? "") · \(info["memory"] ?? "")",
            "Модель распознавания: \(info["speechModel"] ?? "")",
        ].joined(separator: "\n")
    }

    private static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}
