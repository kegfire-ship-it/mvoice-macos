//
//  AISettingsView+SpeechRecognition.swift
//  mVoice
//
//  The «Модель» screen: one quiet list of speech models in mVoice style.
//

import Combine
import SwiftUI

extension VoiceEngineSettingsView {
    // MARK: - Model list

    var speechRecognitionCard: some View {
        let models = SettingsStore.SpeechModel.availableModels
        let hasActive = models.contains { self.mvIsActive($0) }

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: MVPageLayout.sectionSpacing) {
                ThemedCard(style: .standard) {
                    VStack(alignment: .leading, spacing: 0) {
                        if !hasActive {
                            self.noActiveModelRow
                            Divider().opacity(0.2)
                        }
                        ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                            if index > 0 {
                                Divider().opacity(0.2)
                            }
                            self.speechModelCard(for: model)
                        }
                        if !SettingsStore.SpeechModel.mVoiceAddableModels.isEmpty || self.mvShowsAddModels {
                            Divider().opacity(0.2)
                            self.mvAddModelsSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
            }
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Chosen in settings and downloaded.
    private func mvIsActive(_ model: SettingsStore.SpeechModel) -> Bool {
        self.viewModel.isActiveSpeechModel(model) && self.viewModel.isSpeechModelInstalled(model)
    }

    private var noActiveModelRow: some View {
        HStack(spacing: 12) {
            Text(
                self.viewModel.installations.isChecking ? String(localized: "Проверяю скачанные модели…")
                    : (self.viewModel.installations.state == .failed
                        ? String(localized: "Не удалось проверить скачанные модели.")
                        : String(localized: "Модель не выбрана. Скачайте одну из списка ниже."))
            )
            .font(self.theme.typography.bodySmall)
            .foregroundStyle(.secondary)
            Spacer()
            if self.viewModel.installations.state == .failed {
                Button("Повторить") { self.viewModel.installations.refresh() }
                    .buttonStyle(MVModelButtonStyle(prominent: false))
                    .focusEffectDisabled()
            }
        }
        .frame(minHeight: 44)
    }

    // MARK: - Model row

    func speechModelCard(for model: SettingsStore.SpeechModel) -> some View {
        let isActive = self.mvIsActive(model)
        let isInstalled = self.viewModel.isSpeechModelInstalled(model)
        let canPick = isInstalled && !isActive && !self.viewModel.areSpeechModelActionsBlocked
            && self.viewModel.installations.canUseModelActions

        // Нажали на нескачанную модель: строка отмечена, пока спрашиваем «Да, скачать» и пока качается.
        let isPending = !isActive && (self.mvConfirmDownloadID == model.id || self.viewModel.downloadingModel == model
            || self.mvActivation.model == model)

        return HStack(alignment: .center, spacing: 12) {
            self.mvSelectionMark(isActive: isActive, enabled: isInstalled, pending: isPending)

            self.speechModelLogoView(for: model)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.mvName)
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(isActive ? Color(nsColor: .mvViolet) : .primary)
                        .lineLimit(1)
                    if let badge = model.mvBadge {
                        Text(badge)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color(nsColor: .mvViolet))
                            .padding(.horizontal, 6)
                            .frame(height: 16)
                            .background(Capsule().fill(Color(nsColor: .mvViolet).opacity(0.12)))
                            .fixedSize()
                    }
                }
                Text(self.mvModelSubtitle(for: model))
                    .font(self.theme.typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if model.hasPerformanceRatings {
                    // В узкой карточке (Главная без боковой панели) оценки встают друг под другом.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            self.mvRatingDots(title: String(localized: "Скорость"), value: model.speedPercent)
                            self.mvRatingDots(title: String(localized: "Точность"), value: model.accuracyPercent)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            self.mvRatingDots(title: String(localized: "Скорость"), value: model.speedPercent)
                            self.mvRatingDots(title: String(localized: "Точность"), value: model.accuracyPercent)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            self.speechModelActions(for: model)
        }
        .padding(.vertical, 10)
        // В панели выбора у строки свой отступ под заливку: так её углы не срезает прокрутка.
        .padding(.horizontal, self.pickerMode ? 10 : 0)
        .frame(minHeight: 60)
        // В панели выбора выбранная модель — заливкой строки, без рамки.
        // Наведение — лёгкая серая заливка, отмеченная — бледно-фиолетовая.
        .background {
            if self.pickerMode {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(self.mvRowFill(active: isActive, pending: isPending, hovered: self.mvHoveredModelID == model.id))
                    // Зазор, чтобы заливки соседних строк не слипались.
                    .padding(.vertical, 2)
            }
        }
        .onHover { inside in
            guard self.pickerMode else { return }
            withAnimation(.easeOut(duration: 0.12)) {
                if inside {
                    self.mvHoveredModelID = model.id
                } else if self.mvHoveredModelID == model.id {
                    self.mvHoveredModelID = nil
                }
            }
        }
        // Blinks when a model that isn't downloaded is picked on Главная.
        .modifier(RowFlashHighlight(key: RowFlash.modelKey(model.id), horizontalBleed: 10, verticalBleed: 0))
        .contentShape(Rectangle())
        .onTapGesture {
            if canPick {
                self.mvRememberInList(model)
                self.viewModel.activateSpeechModel(model)
            } else if self.mvCanDownload(model) {
                self.mvAskDownload(model)
            }
        }
        .contextMenu {
            if isInstalled, !model.usesAppleLogo {
                Button("Удалить модель", role: .destructive) {
                    self.viewModel.deleteSpeechModel(model)
                }
                .disabled(self.viewModel.areSpeechModelActionsBlocked)
            }
            if !self.pickerMode, SettingsStore.SpeechModel.mVoiceExtraModels.contains(model) {
                Button("Убрать из списка") {
                    withAnimation(Self.mvSpring) {
                        SettingsStore.SpeechModel.mVoiceExtraModels.removeAll { $0 == model }
                    }
                }
                .disabled(self.viewModel.isActiveSpeechModel(model))
            }
        }
        .opacity(self.viewModel.asr.isRunning ? 0.6 : 1.0)
        .allowsHitTesting(!self.viewModel.asr.isRunning)
    }

    private func mvRowFill(active: Bool, pending: Bool, hovered: Bool) -> Color {
        let dark = self.colorScheme == .dark
        if active { return Color(nsColor: .mvViolet).opacity(dark ? 0.18 : 0.09) }
        if pending { return Color(nsColor: .mvViolet).opacity(dark ? 0.10 : 0.05) }
        if hovered { return Color.primary.opacity(dark ? 0.06 : 0.04) }
        return .clear
    }

    /// Violet check for the model in use, an empty ring for the others (dimmed until downloaded).
    private func mvSelectionMark(isActive: Bool, enabled: Bool, pending: Bool = false) -> some View {
        ZStack {
            if pending {
                // Выбрана, но ещё не скачана: кольцо с фиолетовой точкой.
                Circle().strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1.5)
                Circle().fill(Color(nsColor: .mvViolet)).frame(width: 8, height: 8)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            } else if isActive {
                Circle().fill(Color(nsColor: .mvViolet))
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Circle().strokeBorder(Color.secondary.opacity(enabled ? 0.6 : 0.3), lineWidth: 1.5)
            }
        }
        .frame(width: 18, height: 18)
        .animation(Self.mvSpring, value: isActive)
        .animation(Self.mvSpring, value: pending)
        .accessibilityLabel(isActive ? String(localized: "Выбрана") : String(localized: "Не выбрана"))
    }

    /// Five dots instead of a bar: easy to compare at a glance.
    private func mvRatingDots(title: String, value: Double) -> some View {
        let filled = min(5, max(1, Int((value * 5).rounded())))
        return HStack(spacing: 6) {
            Text(title)
                .font(self.theme.typography.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { i in
                    Circle()
                        .fill(i < filled ? Color(nsColor: .mvViolet) : Color.primary.opacity(0.12))
                        .frame(width: 6, height: 6)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(filled) из 5")
    }

    /// Что сейчас показывает правый край строки. Смена — одной пружиной, без промежуточных кадров.
    private enum MVActionPhase: Hashable { case deleting, busy, checking, retry, installed, download }

    private struct MVActionsID: Hashable {
        let phase: MVActionPhase
        let epoch: Int
    }

    private func mvActionPhase(for model: SettingsStore.SpeechModel) -> MVActionPhase {
        if self.viewModel.asr.deletingModelID == model.id { return .deleting }
        if self.mvIsBusy(model) { return .busy }
        if !self.mvInstallationsKnown {
            return self.viewModel.installations.isChecking ? .checking : .retry
        }
        return self.viewModel.isSpeechModelInstalled(model) ? .installed : .download
    }

    /// Модель качается, ждёт включения после загрузки или загружается в память.
    private func mvIsBusy(_ model: SettingsStore.SpeechModel) -> Bool {
        self.viewModel.downloadingModel == model || self.mvActivation.model == model || self.mvIsPreparing(model)
    }

    /// Выбранная модель докачивается при включении. Простая загрузка в память скачанной модели
    /// сюда не входит: она обычно короче секунды, и полоса на миг только мигала бы.
    private func mvIsPreparing(_ model: SettingsStore.SpeechModel) -> Bool {
        let asr = self.viewModel.asr
        // Скачанная модель полосы не показывает никогда: при включении Parakeet приложение на миг
        // ставит «докачивается», хотя файлы на месте, и «Отменить» появлялась и исчезала.
        return self.viewModel.isActiveSpeechModel(model) && !self.viewModel.isSpeechModelInstalled(model)
            && !asr.isAsrReady && (asr.isDownloadingModel || asr.isCancellingModelPreparation)
    }

    /// Выбранная и скачанная модель, которая ещё не готова: показываем выбор языка сразу.
    /// Apple Speech без готового языка остаётся со своей кнопкой выбора языка.
    private func mvShowsPickerWhileLoading(_ model: SettingsStore.SpeechModel) -> Bool {
        let asr = self.viewModel.asr
        guard self.viewModel.isActiveSpeechModel(model), self.viewModel.isSpeechModelInstalled(model) else { return false }
        if model == .appleSpeechAnalyzer { return asr.hasActiveModelPreparation || asr.isLoadingModel }
        return true
    }

    /// Пока список скачанных перепроверяется, строки показывают прошлый результат, а не «Проверка…»:
    /// иначе после каждой загрузки и отмены во всех строках на миг появлялся круг загрузки.
    private var mvInstallationsKnown: Bool {
        let installations = self.viewModel.installations
        return installations.canUseModelActions || (installations.isChecking && !installations.installedIDs.isEmpty)
    }

    /// Как `areSpeechModelActionsBlocked`, но перепроверка списка скачанных (прошлый результат известен)
    /// кнопки не гасит: иначе при каждом открытии списка стрелки на миг тускнели.
    private var mvActionsBlocked: Bool {
        guard self.mvInstallationsKnown else { return true }
        let asr = self.viewModel.asr
        return asr.isRunning
            || asr.deletingModelID != nil
            || asr.activeExclusiveActivity != nil
            || self.viewModel.downloadingModel != nil
            || self.mvActivation.model != nil
            || asr.hasActiveModelDownload
            || asr.hasActiveModelPreparation
            || asr.isCancellingModelPreparation
            || (!asr.isAsrReady && (asr.isDownloadingModel || asr.isLoadingModel))
    }

    private func speechModelActions(for model: SettingsStore.SpeechModel) -> some View {
        let phase = self.mvActionPhase(for: model)
        return ZStack(alignment: .trailing) {
            // Как «Скачать» и стрелка: старое уходит вниз, новое въезжает сверху, надписи не накладываются.
            self.speechModelActionsContent(for: model, phase: phase)
                .transition(.push(from: .top))
                // Новая копия при каждом возвращении к кнопкам скачивания: иначе SwiftUI брал старую,
                // снятую посреди «Скачать», и после отмены загрузки проигрывал призрак «Отмена».
                .id(MVActionsID(phase: phase, epoch: phase == .download ? self.mvDownloadEpochs[model.id, default: 0] : 0))
        }
        // Своя ширина целиком: кнопки не сжимаются в «Отме…».
        .fixedSize()
        // Обрезка только по высоте строки кнопок (для push-перехода). По бокам не режем:
        // «Отмена» выезжает из-под «Скачать» влево целиком, а не срезанной.
        .mask(Rectangle().padding(.horizontal, -400))
        .animation(Self.mvSpring, value: phase)
    }

    @ViewBuilder
    private func speechModelActionsContent(for model: SettingsStore.SpeechModel, phase: MVActionPhase) -> some View {
        let isConfiguredActive = self.viewModel.isActiveSpeechModel(model)
        let isActive = isConfiguredActive && self.viewModel.isSpeechModelInstalled(model) && self.viewModel.asr.isAsrReady
        let blocked = self.mvActionsBlocked

        switch phase {
        case .deleting:
            self.mvStatusBar(fraction: nil, label: String(localized: "Удаление…"))
        case .busy:
            self.mvProgressActions(for: model)
        case .checking:
            self.mvStatusBar(fraction: nil, label: String(localized: "Проверка…"))
        case .retry:
            Button("Повторить") { self.viewModel.installations.refresh() }
                .buttonStyle(MVModelButtonStyle(prominent: false))
                .focusEffectDisabled()
        case .installed:
            self.mvInstalledActions(for: model, isActive: isActive, isConfiguredActive: isConfiguredActive, blocked: blocked)
        case .download:
            self.mvDownloadActions(for: model, blocked: blocked)
        }
    }

    @ViewBuilder
    private func mvInstalledActions(
        for model: SettingsStore.SpeechModel,
        isActive: Bool,
        isConfiguredActive: Bool,
        blocked: Bool
    ) -> some View {
            HStack(spacing: 10) {
                if self.viewModel.isSpeechModelUpdateAvailable(model) {
                    Button("Обновить") {
                        self.viewModel.downloadSpeechModel(model, updateWeights: true)
                    }
                    .buttonStyle(MVModelButtonStyle(prominent: false))
                    .focusEffectDisabled()
                    .disabled(blocked)
                }

                if isActive || self.mvShowsPickerWhileLoading(model) {
                    // Только что выбранная модель сразу показывает язык: пока она грузится в память,
                    // выбор языка лишь притушен (если загрузка дольше полсекунды), без промежуточных кадров.
                    self.speechModelLanguagePicker(for: model)
                        .disabled(blocked)
                        .modifier(MVDelayedDim(dimmed: blocked))
                } else if isConfiguredActive, model == .appleSpeechAnalyzer {
                    // A failed or cancelled locale download leaves Apple Speech configured but not ready.
                    self.appleSpeechLocalePickerButton
                        .disabled(blocked)
                } else if !isConfiguredActive {
                    Text("Скачана")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(.secondary)
                }
            }
    }

    @ViewBuilder
    private func mvDownloadActions(for model: SettingsStore.SpeechModel, blocked: Bool) -> some View {
            let confirming = self.mvConfirmDownloadID == model.id
            // Стандартные переходы SwiftUI: «Отмена» въезжает в ряд справа, содержимое кнопки
            // сменяется push-переходом сверху. Ряд анимируется одной пружиной.
            HStack(spacing: confirming ? 8 : 0) {
                // «Отмена» всегда в ряду, скрытая сжата до нулевой ширины. Её правый край прижат
                // к левому краю «Скачать» и едет вместе с ним, поэтому кнопки не пересекаются.
                Button("Отмена") {
                    withAnimation(Self.mvSpring) { self.mvConfirmDownloadID = nil }
                }
                .buttonStyle(MVModelButtonStyle(prominent: false))
                .focusEffectDisabled()
                .fixedSize()
                .frame(width: confirming ? nil : 0, alignment: .trailing)
                .opacity(confirming ? 1 : 0)
                .allowsHitTesting(confirming)
                .accessibilityHidden(!confirming)
                Button {
                    if confirming {
                        // Строка сразу встаёт в «качается»: полоса появляется в том же кадре, что уходит «Скачать».
                        withAnimation(Self.mvSpring) {
                            self.mvConfirmDownloadID = nil
                            self.mvActivation.start(model, viewModel: self.viewModel)
                            self.mvDownloadEpochs[model.id, default: 0] += 1
                        }
                        self.mvRememberInList(model)
                        self.viewModel.previewSpeechModel = model
                        self.viewModel.downloadSpeechModel(model, activateWhenDone: true)
                    } else {
                        self.mvAskDownload(model)
                    }
                } label: {
                    ZStack {
                        if confirming {
                            Text("Скачать").fixedSize()
                                .transition(.push(from: .top))
                        } else {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 16)
                                .transition(.push(from: .top))
                        }
                    }
                    .clipped()
                }
                .buttonStyle(MVModelButtonStyle(prominent: true))
                .focusEffectDisabled()
                .disabled(blocked)
                // Пока качается другая модель, стрелки плавно гаснут. Короткая занятость
                // (переключение на скачанную модель) их не трогает: гаснут только через полсекунды.
                .modifier(MVDelayedDim(dimmed: blocked))
                .accessibilityLabel("Скачать")
            }
            .fixedSize()
    }

    // MARK: - Download confirmation (in place) and adding models

    /// Пружина из библиотеки движений Second Brain (420 / 36).
    static var mvSpring: Animation {
        let spring = Animation.interpolatingSpring(stiffness: 420, damping: 36)
        // Отладка: defaults write com.kegfire.mvoice.debug MVScreenshotSlowMotion -bool true — в 10 раз медленнее.
        return UserDefaults.standard.bool(forKey: "MVScreenshotSlowMotion") ? spring.speed(0.1) : spring
    }

    private func mvCanDownload(_ model: SettingsStore.SpeechModel) -> Bool {
        !self.viewModel.isSpeechModelInstalled(model)
            && !self.mvActionsBlocked
            && self.viewModel.downloadingModel != model
    }

    private func mvAskDownload(_ model: SettingsStore.SpeechModel) {
        withAnimation(Self.mvSpring) {
            self.mvConfirmDownloadID = self.mvConfirmDownloadID == model.id ? nil : model.id
        }
    }

    /// Правое поле карточки: отступ ThemedCard (14) + отступ списка (16).
    static let mvRightGutter: CGFloat = 30

    @ViewBuilder
    private var mvAddScrollBar: some View {
        let content = self.mvAddScroll.width, box = self.mvAddScroll.height
        if content > box + 1, box > 0 {
            // Ход полосы — только по строкам: 6 pt от верхней строки и от нижней (под ней ещё 8 pt отступа списка).
            let top: CGFloat = 6, bottom: CGFloat = 8 + 6
            let track = box - top - bottom
            let thumb = max(28, track * box / content)
            let progress = min(1, max(0, self.mvAddScroll.minY / (content - box)))
            Capsule()
                .fill(Color.primary.opacity(0.25))
                .frame(width: 4, height: thumb)
                // Посередине правого поля карточки (14 pt карточки + 16 pt списка = 30 pt): по 13 pt слева и справа.
                .offset(x: Self.mvRightGutter / 2 + 2, y: top + (track - thumb) * progress)
                .allowsHitTesting(false)
        }
    }

    /// Затухание сверху, когда список прокручен, и снизу, пока ниже есть строки.
    private var mvAddScrollFade: some View {
        let scroll = self.mvAddScroll
        let fade: CGFloat = 24
        let hiddenAbove = min(1, max(0, scroll.minY / fade))
        let hiddenBelow = min(1, max(0, (scroll.width - scroll.height - scroll.minY) / fade))
        return VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(1 - hiddenAbove), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: fade)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(1 - hiddenBelow)], startPoint: .top, endPoint: .bottom)
                .frame(height: fade)
        }
    }

    /// Модель, выбранную или скачанную из панели, видно и на странице «Модель».
    private func mvRememberInList(_ model: SettingsStore.SpeechModel) {
        guard self.pickerMode, !SettingsStore.SpeechModel.availableModels.contains(model) else { return }
        SettingsStore.SpeechModel.mVoiceExtraModels.append(model)
    }

    /// Панель выбора модели: все модели этого Mac, те же строки, что на странице «Модель».
    /// Список раскрывается целиком: прокрутка одна, у всей страницы.
    var mvPickerList: some View {
        let live = SettingsStore.SpeechModel.mVoicePickerModels.filter { model in
            // Whisper Large слишком медленная: в списке только если уже скачана или выбрана.
            model != .whisperLarge || self.viewModel.isSpeechModelInstalled(model)
                || self.viewModel.isActiveSpeechModel(model)
        }
        // Порядок с момента открытия: скачанная модель попадает выше только при следующем открытии.
        let models = self.mvPickerOrder.filter(live.contains) + live.filter { !self.mvPickerOrder.contains($0) }
        return VStack(alignment: .leading, spacing: 0) {
            Divider().opacity(0.2)
            VStack(alignment: .leading, spacing: 0) {
                if !models.contains(where: { self.mvIsActive($0) }) {
                    self.noActiveModelRow.padding(.horizontal, 10)
                }
                ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                    if index > 0 {
                        Divider().opacity(0.2).padding(.horizontal, 10)
                    }
                    self.speechModelCard(for: model)
                }
            }
            .padding(.vertical, 6)
            // У строк свой отступ 10 pt под заливку: текст встаёт ровно под заголовком карточки.
            .padding(.horizontal, -10)
        }
        .onAppear {
            if self.mvPickerOrder.isEmpty { self.mvPickerOrder = live }
        }
    }

    /// «Добавить модель»: строка разворачивается на месте в список остальных моделей.
    private var mvAddModelsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .mvViolet))
                    .rotationEffect(.degrees(self.mvShowsAddModels ? 45 : 0))
                    .frame(width: 18, height: 18)
                Text(self.mvShowsAddModels ? String(localized: "Скрыть список") : String(localized: "Добавить модель"))
                    .font(.system(size: 13, weight: .semibold))
                    // Буквы перетекают одна в другую, две подписи не накладываются.
                    .contentTransition(.interpolate)
                    .foregroundStyle(Color(nsColor: .mvViolet))
                Spacer()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(Self.mvSpring) { self.mvShowsAddModels.toggle() }
            }
            #if DEBUG
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.kegfire.mvoice.dev.toggleAddModels"))) { note in
                guard UserDefaults.standard.bool(forKey: "MVoiceDebugRemoteToggleEnabled"), AppSlot.acceptsDebugNotification(note) else { return }
                withAnimation(Self.mvSpring) { self.mvShowsAddModels.toggle() }
            }
            #endif

            if self.mvShowsAddModels {
                let addable = SettingsStore.SpeechModel.mVoiceAddableModels
                // Своя прокрутка с ограниченной высотой: карточка целиком в окне, со скруглёнными углами.
                ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if addable.isEmpty {
                        Text("Все доступные модели уже в списке.")
                            .font(self.theme.typography.bodySmall)
                            .foregroundStyle(.secondary)
                            .frame(minHeight: 40)
                    }
                    ForEach(addable) { model in
                        HStack(spacing: 12) {
                            Color.clear.frame(width: 18, height: 18)
                            self.speechModelLogoView(for: model)
                                .frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 0) {
                                    Text(self.mvModelTitle(for: model))
                                        .font(self.theme.typography.bodyStrong)
                                    Text(" · " + self.mvModelSubtitle(for: model))
                                        .font(self.theme.typography.bodySmall)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Text(model.languageSupport)
                                    .font(self.theme.typography.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Добавить") {
                                withAnimation(Self.mvSpring) {
                                    SettingsStore.SpeechModel.mVoiceExtraModels.append(model)
                                }
                            }
                            .buttonStyle(MVModelButtonStyle(prominent: false))
                            .focusEffectDisabled()
                        }
                        .padding(.vertical, 8)
                    }
                }
                .padding(.bottom, 8)
                }
                .onScrollGeometryChange(for: CGRect.self) { geo in
                    CGRect(x: 0, y: geo.contentOffset.y, width: geo.contentSize.height, height: geo.containerSize.height)
                } action: { _, value in
                    self.mvAddScroll = value
                }
                .frame(maxHeight: min(CGFloat(max(addable.count, 1)) * 52 + 8, 300))
                // Строки плавно растворяются у краёв, где за ними есть ещё список.
                .mask(self.mvAddScrollFade)
                // Своя полоса прокрутки: видна всегда, стоит в правом поле карточки, не на кнопках.
                .overlay(alignment: .topTrailing) { self.mvAddScrollBar }
                // Раскрывается вниз из-под строки «Добавить модель»: высота растёт от 0, верх прибит.
                .transition(.modifier(active: MVRevealDown(collapsed: true), identity: MVRevealDown(collapsed: false)))
            }
        }
        .mask(Rectangle().padding(.trailing, -30))
    }

    /// Скачивание, включение и отмена — один и тот же ряд: полоса, подпись, «Отменить».
    /// Ширина не меняется от фазы к фазе, круга загрузки нет.
    private func mvProgressActions(for model: SettingsStore.SpeechModel) -> some View {
        let asr = self.viewModel.asr
        let downloadingThis = self.viewModel.downloadingModel == model
        let preparingThis = !downloadingThis && self.mvIsPreparing(model)
        let cancelling = downloadingThis ? self.viewModel.isCancellingModelDownload
            : (preparingThis && asr.isCancellingModelPreparation)
        let showsFraction = (downloadingThis || (preparingThis && asr.isDownloadingModel))
            && asr.modelPreparationPhase == .downloading
        let fraction = showsFraction ? asr.downloadProgress : nil
        let label: String = {
            if cancelling { return String(localized: "Отмена…") }
            if let fraction { return "\(Int(fraction * 100)) %" }
            if downloadingThis || preparingThis { return self.mvPreparationText }
            // Скачалась, теперь включается и загружается в память.
            return String(localized: "Подготовка к работе…")
        }()
        return HStack(spacing: 10) {
            self.mvStatusBar(fraction: fraction, label: label)
            Button("Отменить") {
                if downloadingThis {
                    // Отменили сами: после «Отмена…» строка сразу возвращается к стрелке,
                    // без «Подготовка к работе…», пока перепроверяется список скачанных.
                    self.mvActivation.cancel()
                    self.viewModel.cancelSpeechModelDownload()
                } else {
                    if preparingThis { self.viewModel.cancelActiveModelPreparation() }
                    self.mvActivation.cancel()
                }
            }
            .buttonStyle(MVModelButtonStyle(prominent: false))
            .focusEffectDisabled()
            .disabled(cancelling)
        }
    }

    /// Полоса с подписью справа: проценты, пока они известны, иначе бегущая полоса и слово.
    /// Подпись слева от полосы: длинный статус растёт влево, полоса и «Отменить» стоят на месте.
    private func mvStatusBar(fraction: Double?, label: String) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(self.theme.typography.bodySmall.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Group {
                if let fraction {
                    ProgressView(value: min(1, max(0, fraction)))
                } else {
                    ProgressView()
                }
            }
            .progressViewStyle(.linear)
            .tint(Color(nsColor: .mvViolet))
            .controlSize(.small)
            .frame(width: 80)
        }
    }

    private var mvPreparationText: String {
        switch self.viewModel.asr.modelPreparationPhase {
        case .preparingDownload: return String(localized: "Подготовка…")
        case .downloading: return String(localized: "Скачивание…")
        // После скачивания модель готовится к работе (большие компилируются до минуты): говорим это прямо.
        case .optimizing, .loading: return String(localized: "Подготовка к работе…")
        case nil: return self.viewModel.asr.isLoadingModel ? String(localized: "Подготовка к работе…") : String(localized: "Подготовка…")
        }
    }

    // MARK: - Russian names

    private func mvModelTitle(for model: SettingsStore.SpeechModel) -> String {
        model.mvName
    }

    /// «Размер · языки»: «461 МБ · 25 языков».
    private func mvModelSubtitle(for model: SettingsStore.SpeechModel) -> String {
        let parts = [model.brandName, self.mvSizeText(self.viewModel.speechModelDownloadSize(model)), model.mvLanguages]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func mvSizeText(_ raw: String) -> String? {
        SettingsStore.SpeechModel.mvSizeText(raw)
    }
}

extension SettingsStore.SpeechModel {
    /// Настоящее имя модели, коротко: «Parakeet v3», «Whisper Large Turbo».
    var mvName: String {
        switch self {
        case .parakeetTDT: return "Parakeet v3"
        case .parakeetTDTv2: return "Parakeet v2"
        case .parakeetRealtime: return String(localized: "Parakeet Flash")
        case .appleSpeech: return String(localized: "Apple ASR")
        case .appleSpeechAnalyzer: return String(localized: "Apple Speech")
        case .qwen3Asr: return "Qwen3 ASR"
        default: return self.displayName
        }
    }

    /// Метка у имени. «Выбор mVoice» — только у Parakeet v3.
    var mvBadge: String? {
        guard let badge = self.badgeText else { return nil }
        return badge == String(localized: "Выбор mVoice") && self != .parakeetTDT ? nil : badge
    }

    /// Языки по-русски.
    var mvLanguages: String {
        switch self {
        case .parakeetTDT: return String(localized: "25 языков")
        case .parakeetTDTv2: return String(localized: "Только английский")
        case .appleSpeechAnalyzer: return String(localized: "9 языков")
        default: return self.languageSupport
        }
    }

    /// Все модели для панели выбора: свои и добавленные сначала, дальше остальные.
    static var mVoicePickerModels: [SettingsStore.SpeechModel] {
        Self.availableModels + Self.mVoiceAddableModels
    }

    /// "~460.9 MiB" → "461 МБ", "1.6 GB" → "1,6 ГБ".
    static func mvSizeText(_ raw: String) -> String? {
        let pattern = #"([0-9]+(?:[.,][0-9]+)?)\s*([KMGT])i?B"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let numberRange = Range(match.range(at: 1), in: raw),
              let unitRange = Range(match.range(at: 2), in: raw),
              let value = Double(raw[numberRange].replacingOccurrences(of: ",", with: "."))
        else { return nil }
        switch raw[unitRange] {
        case "G", "T":
            let text = value.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(1)))
            return String(localized: "\(text) ГБ")
        case "K":
            return String(localized: "\(Int(value.rounded())) КБ")
        default:
            return String(localized: "\(Int(value.rounded())) МБ")
        }
    }
}

extension VoiceEngineSettingsView {
    @ViewBuilder
    private func speechModelLanguagePicker(for model: SettingsStore.SpeechModel) -> some View {
        if model.isWhisperModel {
            self.whisperLanguagePickerButton
        } else if model == .appleSpeechAnalyzer {
            self.appleSpeechLocalePickerButton
        }
    }

    private var appleSpeechLocalePickerButton: some View {
        Button {
            self.appleSpeechLocaleSearchText = ""
            self.isShowingAppleSpeechLocalePicker.toggle()
        } label: {
            self.languageChipLabel(self.selectedAppleSpeechLocaleName)
        }
        .buttonStyle(.plain)
        .popover(isPresented: self.$isShowingAppleSpeechLocalePicker, arrowEdge: .bottom) {
            self.appleSpeechLocalePickerPopover
        }
    }

    private var selectedAppleSpeechLocaleName: String {
        let localeIdentifier = self.settings.selectedAppleSpeechLocaleIdentifier
        return AppLanguage.current.locale.localizedString(forIdentifier: localeIdentifier) ?? localeIdentifier
    }

    private var filteredAppleSpeechLocaleOptions: [AppleSpeechLocaleOption] {
        let query = self.appleSpeechLocaleSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return self.appleSpeechLocaleOptions }
        return self.appleSpeechLocaleOptions.filter { option in
            option.displayName.lowercased().contains(query) || option.id.lowercased().contains(query)
        }
    }

    private var appleSpeechLocalePickerPopover: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(self.voiceEngineTertiaryText)
                TextField("Поиск языка", text: self.$appleSpeechLocaleSearchText)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)

            Divider()

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(self.filteredAppleSpeechLocaleOptions) { option in
                        Button {
                            self.viewModel.selectAppleSpeechLocale(option.id)
                            self.isShowingAppleSpeechLocalePicker = false
                        } label: {
                            self.whisperLanguagePickerRow(
                                title: option.displayName,
                                isSelected: option.id == self.settings.selectedAppleSpeechLocaleIdentifier
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .frame(width: 280, height: 420)
        .task {
            guard #available(macOS 26, *) else { return }
            let identifiers = await AppleSpeechAnalyzerProvider.supportedLocaleIdentifiers()
            self.appleSpeechLocaleOptions = VoiceEngineLanguageCatalog.appleSpeechLocaleOptions(identifiers: identifiers)
        }
    }

    private var whisperLanguagePickerButton: some View {
        Button {
            self.whisperLanguageSearchText = ""
            self.isShowingWhisperLanguagePicker.toggle()
        } label: {
            self.languageChipLabel(self.selectedWhisperLanguageName)
        }
        .buttonStyle(.plain)
        .popover(isPresented: self.$isShowingWhisperLanguagePicker, arrowEdge: .bottom) {
            self.whisperLanguagePickerPopover
        }
    }

    private var selectedWhisperLanguageName: String {
        guard let languageCode = self.settings.selectedWhisperLanguageCode,
              let language = VoiceEngineLanguageCatalog.whisperLanguage(forCode: languageCode)
        else {
            return String(localized: "Автоматически")
        }
        return language.displayName
    }

    private var filteredWhisperLanguages: [VoiceEngineLanguage] {
        let query = self.normalizedWhisperLanguageSearchText
        guard !query.isEmpty else { return VoiceEngineLanguageCatalog.whisperLanguages }
        return VoiceEngineLanguageCatalog.whisperLanguages.filter { language in
            language.displayName.lowercased().contains(query) ||
                language.id.lowercased().contains(query) ||
                language.aliases.contains { $0.lowercased().contains(query) }
        }
    }

    private var normalizedWhisperLanguageSearchText: String {
        self.whisperLanguageSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var whisperLanguagePickerPopover: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(self.voiceEngineTertiaryText)
                TextField("Поиск языка", text: self.$whisperLanguageSearchText)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)

            Divider()

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if self.normalizedWhisperLanguageSearchText.isEmpty ||
                        String(localized: "Автоматически").lowercased().contains(self.normalizedWhisperLanguageSearchText)
                    {
                        Button {
                            self.settings.selectedWhisperLanguageCode = nil
                            self.isShowingWhisperLanguagePicker = false
                        } label: {
                            self.whisperLanguagePickerRow(
                                title: String(localized: "Автоматически"),
                                isSelected: self.settings.selectedWhisperLanguageCode == nil
                            )
                        }
                        .buttonStyle(.plain)

                        Divider()
                            .padding(.vertical, 4)
                    }

                    ForEach(self.filteredWhisperLanguages) { language in
                        let languageCode = VoiceEngineLanguageCatalog.whisperLanguageCode(for: language.id)
                        Button {
                            self.settings.selectedWhisperLanguageCode = languageCode
                            self.isShowingWhisperLanguagePicker = false
                        } label: {
                            self.whisperLanguagePickerRow(
                                title: language.displayName,
                                isSelected: languageCode == self.settings.selectedWhisperLanguageCode
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .frame(width: 280, height: 420)
    }

    private func whisperLanguagePickerRow(title: String, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(.primary)
            Spacer(minLength: 12)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.accent)
            }
        }
        .contentShape(Rectangle())
        .padding(.horizontal, 12)
        .frame(height: 28)
    }

    private func languageChipLabel(_ title: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "globe").foregroundStyle(self.theme.palette.accent)
            Text(title).lineLimit(1)
            MVDropdownChevron()
        }
        .font(self.theme.typography.bodySmall)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .mvDropdownSurface()
    }

    // MARK: - Speech Model Logo View

    private func speechModelLogoView(for model: SettingsStore.SpeechModel) -> some View {
        let bgColor = self.speechModelBackgroundColor(for: model)
        let imageName = self.speechModelImageName(for: model)
        let isNvidia = model.brandName.lowercased().contains("nvidia")

        return ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(bgColor)

            if model.usesAppleLogo {
                Image(systemName: "apple.logo")
                    .font(.mvSystem(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
            } else if let imageName {
                Image(imageName)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    // NVIDIA logo larger to fill more of the container
                    .frame(width: isNvidia ? 24 : 18, height: isNvidia ? 24 : 18)
            } else {
                Text(String(model.brandName.prefix(2)).uppercased())
                    .font(.mvSystem(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(self.theme.palette.primaryText)
            }
        }
        .frame(width: 28, height: 28)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func speechModelBackgroundColor(for model: SettingsStore.SpeechModel) -> Color {
        let brand = model.brandName.lowercased()

        // Keep these provider marks on a light background in both appearances.
        if brand.contains("nvidia") || brand.contains("openai") || brand.contains("whisper") || brand.contains("qwen") {
            return Color(red: 0.97, green: 0.97, blue: 0.97)
        }
        if brand.contains("apple") || model.usesAppleLogo {
            return self.theme.palette.cardBackground.opacity(0.9)
        }
        return Color(hex: model.brandColorHex)?.opacity(0.2) ?? self.theme.palette.cardBackground
    }

    private func speechModelImageName(for model: SettingsStore.SpeechModel) -> String? {
        let brand = model.brandName.lowercased()

        if brand.contains("nvidia") {
            return "Provider_NVIDIA"
        }
        if brand.contains("qwen") {
            // Official organization mark from https://github.com/QwenLM.
            return "Provider_Qwen"
        }
        if brand.contains("openai") || brand.contains("whisper") {
            return "Provider_OpenAI"
        }
        return nil
    }
}

extension Notification.Name {
    static let openCustomDictionaryFromVoiceEngine = Notification.Name("OpenCustomDictionaryFromVoiceEngine")
}

/// Height reveal anchored to the top: content never slides over what is above it.
/// Модель, скачанная из списка, после загрузки становится выбранной и загружается в память.
/// Живёт отдельно от панели: закрыл список посреди загрузки — модель всё равно включится,
/// а открытый заново список покажет, на каком она шаге.
@MainActor
final class MVDownloadActivation: ObservableObject {
    static let shared = MVDownloadActivation()

    /// Модель между нажатием «Скачать» и моментом, когда она выбрана и готова.
    @Published private(set) var model: SettingsStore.SpeechModel?
    private var viewModel: VoiceEngineSettingsViewModel?
    private var sawDownload = false
    private var sawPreparation = false
    private var changes: AnyCancellable?

    func start(_ model: SettingsStore.SpeechModel, viewModel: VoiceEngineSettingsViewModel) {
        self.model = model
        self.viewModel = viewModel
        self.sawDownload = false
        self.sawPreparation = false
        self.changes = viewModel.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.check() }
        // Если загрузка так и не начнётся (её не пустили), строка не останется в «качается».
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.model == model, !self.sawDownload, viewModel.downloadingModel != model else { return }
            self.finish()
        }
    }

    func cancel() { self.finish() }

    private func check() {
        guard let model = self.model, let viewModel = self.viewModel else { return }
        let asr = viewModel.asr
        if viewModel.downloadingModel == model {
            self.sawDownload = true
            return
        }
        // Началась другая загрузка: эта уже не наша.
        if viewModel.downloadingModel != nil { return self.finish() }
        guard self.sawDownload else { return }
        // Загрузка упала (приложение показало ошибку): ничего не включаем.
        if asr.showError, !viewModel.isActiveSpeechModel(model) { return self.finish() }

        if viewModel.isActiveSpeechModel(model) {
            // Выбрана: ждём, пока загрузится в память (или загрузка прервётся).
            if asr.hasActiveModelPreparation || asr.isLoadingModel { self.sawPreparation = true }
            if asr.isAsrReady { return self.finish() }
            if self.sawPreparation, !asr.hasActiveModelPreparation, !asr.isLoadingModel { return self.finish() }
            return
        }
        guard !viewModel.installations.isChecking else { return }
        // Отменили или не скачалась.
        guard viewModel.isSpeechModelInstalled(model) else { return self.finish() }
        guard !viewModel.areSpeechModelActionsBlocked else { return }
        viewModel.activateSpeechModel(model)
    }

    private func finish() {
        self.changes = nil
        self.viewModel = nil
        self.model = nil
    }
}

/// Неактивное гаснет не сразу, а через полсекунды: короткая занятость не мигает кнопками.
/// Обратно — сразу. Стандартная анимация с задержкой, без своих таймеров.
struct MVDelayedDim: ViewModifier {
    let dimmed: Bool
    func body(content: Content) -> some View {
        content.animation(self.dimmed ? .easeOut(duration: 0.25).delay(0.5) : .easeOut(duration: 0.2), value: self.dimmed)
    }
}

struct MVRevealDown: ViewModifier {
    let collapsed: Bool
    func body(content: Content) -> some View {
        content
            .frame(height: self.collapsed ? 0 : nil, alignment: .top)
            .opacity(self.collapsed ? 0 : 1)
            // Обрезка шире на поля карточки: справа полоса прокрутки, слева заливка выбранной строки.
            .mask(Rectangle().padding(.horizontal, -30))
    }
}

/// Simple capsule button for the model list: no border, no hover change, no focus ring.
/// Model list buttons. Same height as «Новое слово» (28 pt); the neutral one is the glass
/// pill used by every neutral button and dropdown, the prominent one is violet.
struct MVModelButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.mvSystem(size: 13, weight: .medium))
            .foregroundStyle(self.prominent ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .frame(height: 28)
        Group {
            if self.prominent {
                label.background(Capsule().fill(Color(nsColor: .mvViolet)))
            } else {
                label.mvDropdownSurface()
            }
        }
        .contentShape(Capsule())
        .opacity(self.isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}
