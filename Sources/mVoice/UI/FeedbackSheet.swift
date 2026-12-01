import Combine
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// «Отправить отзыв»: text, up to three files, an optional email and technical data.
/// Every state (form, sending, sent, offline, failed, rejected) lives in one fixed-height
/// frame, so nothing jumps while it changes. A report the server refused is shown here
/// on the next open until it is retried or deleted.
struct FeedbackSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Phase: Equatable { case form, sending, sent, offline, failed, rejected }

    @ObservedObject private var outbox = FeedbackOutbox.shared
    @State private var phase: Phase = .form
    /// The refused report on screen in the `.rejected` phase.
    @State private var rejection: FeedbackRejection?
    @State private var text = ""
    @State private var email = ""
    @State private var includeSystem = true
    @State private var showsSystemDetails = false
    @State private var attachments: [URL] = []
    @State private var attachmentNote: String?
    @State private var isDropTargeted = false
    @FocusState private var textFocused: Bool

    private let systemSummary = FeedbackSystemInfo.summary()
    private static let width: CGFloat = 500
    private static let stageHeight: CGFloat = 340
    private static var hint: String { String(localized: "Скриншот или другой файл до 10 МБ. Можно перетащить в поле.") }

    private var dark: Bool { self.colorScheme == .dark }
    private var canSend: Bool {
        !self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && self.phase == .form
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Max's photo next to the title: the report goes to a person, not a ticket queue.
            HStack(alignment: .center, spacing: 12) {
                AuthorPhoto(size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Отправить отзыв")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Отзыв придёт мне, Максу. Расскажите, что работает не так или чего не хватает. Я читаю каждый.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, 14)

            ZStack(alignment: .topLeading) {
                self.form
                    .opacity(self.phase == .form ? 1 : 0)
                    .allowsHitTesting(self.phase == .form)
                self.status(symbol: "ellipsis", tint: .secondary, title: String(localized: "Отправляем…"), detail: nil)
                    .opacity(self.phase == .sending ? 1 : 0)
                self.status(
                    symbol: "checkmark.circle.fill", tint: .green, title: String(localized: "Спасибо за отзыв"),
                    detail: String(localized: "Я получил его. Если вы оставили email, отвечу на него.")
                )
                .opacity(self.phase == .sent ? 1 : 0)
                self.status(
                    symbol: "wifi.slash", tint: .orange, title: String(localized: "Нет подключения к интернету"),
                    detail: String(localized: "Отзыв сохранён и отправится автоматически, когда появится сеть.")
                )
                .opacity(self.phase == .offline ? 1 : 0)
                self.status(
                    symbol: "exclamationmark.circle.fill", tint: .orange, title: String(localized: "Не удалось отправить"),
                    detail: String(localized: "Отзыв сохранён. Мы попробуем отправить его ещё раз чуть позже.")
                )
                .opacity(self.phase == .failed ? 1 : 0)
                self.status(
                    symbol: "exclamationmark.triangle.fill", tint: .orange, title: String(localized: "Отзыв не отправлен"),
                    detail: self.rejectionDetail
                )
                .opacity(self.phase == .rejected ? 1 : 0)
            }
            .frame(height: Self.stageHeight, alignment: .top)
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.16), value: self.phase)

            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    Text("⌘↩ — отправить")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .opacity(self.phase == .form ? 1 : 0)
                    Text("Удалить отзыв")
                        .feedbackButton(primary: false, dark: self.dark) { self.discardRejected() }
                        .opacity(self.phase == .rejected ? 1 : 0)
                        .allowsHitTesting(self.phase == .rejected)
                }
                Spacer()
                ZStack {
                    // Both labels share one frame so the button keeps its width.
                    Text("Отмена").opacity(self.closesAsDone ? 0 : 1)
                    Text("Закрыть").opacity(self.closesAsDone ? 1 : 0)
                }
                .feedbackButton(primary: false, dark: self.dark) { self.dismiss() }
                .keyboardShortcut(.cancelAction)

                ZStack {
                    Text("Отправить").opacity(self.phase == .rejected ? 0 : 1)
                    Text("Повторить").opacity(self.phase == .rejected ? 1 : 0)
                }
                .feedbackButton(primary: true, dark: self.dark) {
                    if self.phase == .rejected { self.retryRejected() } else { self.send() }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!self.canSend && self.phase != .rejected)
                .opacity(self.phase == .form || self.phase == .rejected ? 1 : 0)
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .frame(width: Self.width)
        .onAppear {
            if let first = self.outbox.rejected.first {
                self.rejection = first
                self.phase = .rejected
            }
            self.textFocused = true
            #if DEBUG
            // UI tests: pre-attach a file without the system Open panel.
            if let path = ProcessInfo.processInfo.environment["MVOICE_FEEDBACK_TEST_ATTACHMENT"] {
                self.add([URL(fileURLWithPath: path)])
            }
            #endif
        }
    }

    private var closesAsDone: Bool { self.phase != .form && self.phase != .sending }

    private var rejectionDetail: String {
        guard let rejection = self.rejection else { return " " }
        let reason = switch rejection.status {
        case 413: String(localized: "Файлы слишком большие даже после сжатия скриншотов.")
        default: String(localized: "Сервер не принял отзыв (код \(rejection.status)).")
        }
        let text = rejection.report.text.replacingOccurrences(of: "\n", with: " ")
        let preview = text.count > 90 ? String(text.prefix(90)) + "…" : text
        return String(localized: "\(reason) Он сохранён на этом Mac и сам больше не отправится.\n\n«\(preview)»")
    }

    // MARK: - Form

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: self.$text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .focused(self.$textFocused)
                    .focusEffectDisabled()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 8)
                if self.text.isEmpty {
                    Text("Опишите проблему или идею. Если что-то сломалось, напишите, что вы делали перед этим.")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 132)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(self.isDropTargeted
                        ? Color(nsColor: .mvViolet).opacity(self.dark ? 0.18 : 0.08)
                        : (self.dark ? Color.white.opacity(0.07) : Color.white))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(self.dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5)
            )
            .onDrop(of: [.fileURL], isTargeted: self.$isDropTargeted) { providers in
                self.acceptDrop(providers)
            }

            HStack(spacing: 10) {
                ForEach(self.attachments, id: \.self) { url in
                    self.thumbnail(url)
                }
                if self.attachments.count < FeedbackOutbox.maxAttachments {
                    Text("Прикрепить файл")
                        .feedbackButton(primary: false, dark: self.dark) { self.pickFiles() }
                }
                Text(self.attachmentNote ?? (self.attachments.isEmpty ? Self.hint : self.attachedSummary))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(height: 52, alignment: .leading)
            .padding(.vertical, 6)

            TextField(text: self.$email, prompt: Text("Email для ответа (необязательно)")) { EmptyView() }
                .textFieldStyle(MVTextFieldStyle(height: 32, fontSize: 13))
                .textContentType(.emailAddress)

            HStack(spacing: 8) {
                Toggle("Отправить технические данные", isOn: self.$includeSystem)
                    .toggleStyle(.checkbox)
                    .focusEffectDisabled()
                Button("Подробнее") { self.showsSystemDetails.toggle() }
                    .buttonStyle(.mvAdd)
                    .focusEffectDisabled()
            }
            .font(.system(size: 13))
            .padding(.top, 12)

            Text(self.systemSummary + String(localized: "\nТексты диктовок, аудио и логи не отправляются."))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineSpacing(2)
                .padding(.leading, 22)
                .padding(.top, 6)
                .frame(height: 84, alignment: .topLeading)
                .opacity(self.showsSystemDetails ? 1 : 0)
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.15), value: self.showsSystemDetails)
        }
    }

    private var attachedSummary: String {
        self.attachments.count == 1 ? self.attachments[0].lastPathComponent : String(localized: "Файлов: \(self.attachments.count)")
    }

    private func thumbnail(_ url: URL) -> some View {
        let image = NSImage(contentsOf: url) ?? NSWorkspace.shared.icon(forFile: url.path)
        return Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: 64, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            .overlay(alignment: .topTrailing) {
                Button {
                    self.attachments.removeAll { $0 == url }
                    self.attachmentNote = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(self.dark ? Color.black : Color.white)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(self.dark ? Color.white : Color.black.opacity(0.8)))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .offset(x: 7, y: -7)
                .help("Убрать")
                .accessibilityLabel("Убрать файл")
            }
            .help(url.lastPathComponent)
    }

    private func status(symbol: String, tint: Color, title: String, detail: String?) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            if let detail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Files

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Прикрепить")
        panel.allowedContentTypes = [.image, .movie, .pdf, .plainText, .data]
        guard panel.runModal() == .OK else { return }
        self.add(panel.urls)
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                Task { @MainActor in self.add([url]) }
            }
        }
        return accepted
    }

    private func add(_ urls: [URL]) {
        self.attachmentNote = nil
        for url in urls {
            guard self.attachments.count < FeedbackOutbox.maxAttachments else {
                self.attachmentNote = String(localized: "Можно прикрепить до трёх файлов.")
                break
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= FeedbackOutbox.maxAttachmentBytes else {
                self.attachmentNote = String(localized: "«\(url.lastPathComponent)» больше 10 МБ.")
                continue
            }
            if !self.attachments.contains(url) { self.attachments.append(url) }
        }
    }

    // MARK: - Send

    private func send() {
        guard self.canSend else { return }
        let trimmedEmail = self.email.trimmingCharacters(in: .whitespacesAndNewlines)
        let report: FeedbackReport
        do {
            report = try FeedbackOutbox.shared.enqueue(
                text: self.text.trimmingCharacters(in: .whitespacesAndNewlines),
                email: trimmedEmail.isEmpty ? nil : trimmedEmail,
                includeSystem: self.includeSystem,
                attachments: self.attachments
            )
        } catch {
            self.phase = .failed
            return
        }
        self.phase = .sending
        Task {
            let result = await FeedbackOutbox.shared.send(report.id)
            self.show(result, for: report.id)
        }
    }

    private func show(_ result: FeedbackSendResult, for id: UUID) {
        switch result {
        case .sent: self.phase = .sent
        case .offline: self.phase = .offline
        case .failed: self.phase = .failed
        case .rejected:
            self.rejection = self.outbox.rejected.first { $0.id == id }
            self.phase = .rejected
        }
    }

    private func retryRejected() {
        guard let id = self.rejection?.id else { return }
        self.phase = .sending
        Task { self.show(await FeedbackOutbox.shared.retry(id), for: id) }
    }

    /// Deletes the refused report, then shows the next one or an empty form.
    private func discardRejected() {
        guard let id = self.rejection?.id else { return }
        FeedbackOutbox.shared.discard(id)
        if let next = self.outbox.rejected.first {
            self.rejection = next
        } else {
            // The deleted report may have been written in this very sheet: start clean.
            self.rejection = nil
            self.text = ""
            self.email = ""
            self.attachments = []
            self.attachmentNote = nil
            self.phase = .form
            self.textFocused = true
        }
    }
}

// MARK: - Buttons

private struct FeedbackButtonStyle: ButtonStyle {
    let primary: Bool
    let dark: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: self.primary ? .semibold : .regular))
            .foregroundStyle(self.primary ? Color.white : Color.primary)
            .padding(.horizontal, 14)
            .frame(minWidth: self.primary ? 112 : 90, minHeight: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(self.primary
                        ? Color(nsColor: .mvViolet)
                        : (self.dark ? Color.white.opacity(0.1) : Color.black.opacity(0.06)))
            )
            .opacity(self.isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .contentShape(Rectangle())
    }
}

private extension View {
    func feedbackButton(primary: Bool, dark: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { self }
            .buttonStyle(FeedbackButtonStyle(primary: primary, dark: dark))
            .focusEffectDisabled()
    }
}
