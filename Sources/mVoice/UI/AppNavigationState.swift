//
//  AppNavigationState.swift
//  mVoice
//
//  Navigation state of the main window's single sidebar.
//

import Foundation

enum SidebarItem: Hashable {
    case voiceEngine
    case customDictionary
    case history

    var title: String {
        switch self {
        case .voiceEngine: String(localized: "Модель")
        case .customDictionary: String(localized: "Словарь")
        case .history: String(localized: "Главная")
        }
    }
}

/// Read-only projection; changing chrome cannot navigate or alter a page's state.
struct AppPagePresentation: Equatable {
    let title: String
    let showsPageActions: Bool

    init(destination: SidebarItem?, settings: SettingsNavigationState) {
        self.title = settings.selectedSection?.title ?? (destination ?? .history).title
        self.showsPageActions = !settings.isPresented
    }
}

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general
    case dictation
    case shortcuts
    case snapshots

    var id: Self {
        self
    }

    var title: String {
        switch self {
        case .general: return String(localized: "Основные")
        case .dictation: return String(localized: "Диктовка")
        case .shortcuts: return String(localized: "Сочетания")
        case .snapshots: return String(localized: "Снимки")
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .dictation: return "mic"
        case .shortcuts: return "keyboard"
        case .snapshots: return "viewfinder"
        }
    }
}

/// Which settings section fills the page. Sections are rows of the app menu,
/// so there is no separate settings menu and nothing to go back to.
struct SettingsNavigationState: Equatable {
    var selectedSection: SettingsSection?

    var isPresented: Bool {
        self.selectedSection != nil
    }

    func isLeaving(_ section: SettingsSection, for destination: SettingsSection?) -> Bool {
        self.selectedSection == section && destination != section
    }

    mutating func present(_ section: SettingsSection) {
        self.selectedSection = section
    }

    mutating func leaveForApp() {
        self.selectedSection = nil
    }
}
