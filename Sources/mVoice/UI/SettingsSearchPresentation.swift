//
//  SettingsSearchPresentation.swift
//  mVoice
//
//  Search highlighting and programmatic reveal support for Settings.
//

import AppKit
import SwiftUI

final class SettingsSearchScrollCoordinator {
    private final class WeakAnchor {
        weak var view: NSView?

        init(_ view: NSView) {
            self.view = view
        }
    }

    private weak var scrollView: NSScrollView?
    private var anchors: [SettingsSearchTarget: WeakAnchor] = [:]
    private var requestedTarget: SettingsSearchTarget?
    private var requestedID: Int?

    func attach(_ scrollView: NSScrollView) {
        self.scrollView = scrollView
        self.scheduleRequestedScroll()
    }

    func register(_ view: NSView, for target: SettingsSearchTarget) {
        self.anchors[target] = WeakAnchor(view)
        if target == self.requestedTarget {
            self.scheduleRequestedScroll()
        }
    }

    func requestScroll(to target: SettingsSearchTarget?, requestID: Int) {
        guard self.requestedTarget != target || self.requestedID != requestID else { return }
        self.requestedTarget = target
        self.requestedID = requestID
        self.scheduleRequestedScroll()
    }

    private func scheduleRequestedScroll() {
        DispatchQueue.main.async { [weak self] in
            self?.performRequestedScroll()
        }
    }

    private func performRequestedScroll() {
        guard let target = self.requestedTarget,
              let scrollView = self.scrollView,
              let documentView = scrollView.documentView,
              let anchorView = self.anchors[target]?.view,
              anchorView.window != nil
        else { return }

        // Scroll the match to just below the toolbar. scrollToVisible ignores the
        // toolbar inset, which left matches hidden under the glass.
        let targetRect = anchorView.convert(anchorView.bounds, to: documentView)
        let clipView = scrollView.contentView
        let topInset = scrollView.contentInsets.top
        let maxY = max(documentView.bounds.height - clipView.bounds.height + topInset, -topInset)
        let y = min(max(targetRect.minY - topInset - 16, -topInset), maxY)
        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clipView)
    }
}

struct SettingsSearchPresentation {
    let matchedTargets: Set<SettingsSearchTarget>
    let primaryTarget: SettingsSearchTarget
    let scrollCoordinator: SettingsSearchScrollCoordinator
}

private struct SettingsSearchPresentationKey: EnvironmentKey {
    static let defaultValue: SettingsSearchPresentation? = nil
}

extension EnvironmentValues {
    var settingsSearchPresentation: SettingsSearchPresentation? {
        get { self[SettingsSearchPresentationKey.self] }
        set { self[SettingsSearchPresentationKey.self] = newValue }
    }
}

private struct SettingsSearchAnchor: NSViewRepresentable {
    let target: SettingsSearchTarget
    let scrollCoordinator: SettingsSearchScrollCoordinator

    func makeNSView(context _: Context) -> NSView {
        let view = NSView()
        self.scrollCoordinator.register(view, for: self.target)
        return view
    }

    func updateNSView(_ view: NSView, context _: Context) {
        self.scrollCoordinator.register(view, for: self.target)
    }
}

private struct SettingsSearchTargetModifier: ViewModifier {
    let target: SettingsSearchTarget

    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Environment(\.settingsSearchPresentation) private var presentation

    private var isMatched: Bool {
        self.presentation?.matchedTargets.contains(self.target) == true
    }

    private var isPrimary: Bool {
        self.presentation?.primaryTarget == self.target
    }

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    if self.isMatched {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.mvGreen.opacity(self.isPrimary ? 0.12 : 0.07))
                            .padding(-6)
                    }

                    if let presentation {
                        SettingsSearchAnchor(
                            target: self.target,
                            scrollCoordinator: presentation.scrollCoordinator
                        )
                    }
                }
            }
            .overlay {
                if self.isMatched {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            Color.mvGreen.opacity(self.isPrimary ? 0.72 : 0.38),
                            lineWidth: self.isPrimary ? 1.5 : 1
                        )
                        .padding(-6)
                        .allowsHitTesting(false)
                }
            }
            .animation(
                self.accessibilityReduceMotion ? nil : .easeOut(duration: 0.16),
                value: self.isMatched
            )
            .accessibilityHint(self.isMatched ? String(localized: "Matches Settings search") : "")
    }
}

extension View {
    func settingsSearchTarget(_ target: SettingsSearchTarget) -> some View {
        modifier(SettingsSearchTargetModifier(target: target))
    }
}

struct SettingsPersistentScrollView<Content: View>: NSViewRepresentable {
    private let theme: AppTheme
    private let colorScheme: ColorScheme
    private let searchScrollCoordinator: SettingsSearchScrollCoordinator
    private let searchScrollTarget: SettingsSearchTarget?
    private let searchScrollRequest: Int
    private let onScrolledChange: (Bool) -> Void
    private let content: Content

    init(
        theme: AppTheme,
        colorScheme: ColorScheme,
        searchScrollCoordinator: SettingsSearchScrollCoordinator,
        searchScrollTarget: SettingsSearchTarget?,
        searchScrollRequest: Int,
        onScrolledChange: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder content: () -> Content
    ) {
        self.onScrolledChange = onScrolledChange
        self.theme = theme
        self.colorScheme = colorScheme
        self.searchScrollCoordinator = searchScrollCoordinator
        self.searchScrollTarget = searchScrollTarget
        self.searchScrollRequest = searchScrollRequest
        self.content = content()
    }

    final class Coordinator {
        var heightConstraint: NSLayoutConstraint?
        var onScrolledChange: (Bool) -> Void = { _ in }
        private var scrolled = false
        private var observer: NSObjectProtocol?

        /// Tells the page whether it is scrolled away from the top (for the edge shadow).
        func observe(_ clipView: NSClipView) {
            clipView.postsBoundsChangedNotifications = true
            self.observer = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
            ) { [weak self, weak clipView] _ in
                guard let self, let clipView else { return }
                let scrolled = clipView.bounds.origin.y > 1
                guard scrolled != self.scrolled else { return }
                self.scrolled = scrolled
                self.onScrolledChange(scrolled)
            }
        }

        deinit { self.observer.map(NotificationCenter.default.removeObserver) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// The content at its natural height, measured and fed back as the document height.
    /// (NSHostingView's own intrinsic height is computed for an unconstrained width, so with
    /// lots of wrapping text it came out too short: the page was centred and clipped top and
    /// bottom, cards lost their rounded corners.)
    private func hostedContent(_ coordinator: Coordinator) -> AnyView {
        AnyView(
            self.content
                // Its own hosting view: the window's locale doesn't reach it.
                .mvLiveLanguage()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .top)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    guard let c = coordinator.heightConstraint, abs(c.constant - height) > 0.5 else { return }
                    c.constant = height
                }
                // minHeight 0: while the page grows (a card opening) the content is taller than
                // the document view for a frame, until the height above catches up. Without it the
                // root took the taller size and the hosting view centred it: the page jumped down.
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .appTheme(self.theme)
                .environment(\.colorScheme, self.colorScheme)
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        // SwiftUI already keeps this view below the toolbar. Left on, AppKit adds a second
        // toolbar-height inset on macOS 26 and paints its blurred edge effect in the gap.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.scrollerInsets = NSEdgeInsetsZero
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        // Overlay scroller: no track, shows only while scrolling.
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none

        let hostingView = NSHostingView(rootView: self.hostedContent(context.coordinator))
        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostingView.setContentHuggingPriority(.required, for: .vertical)

        scrollView.documentView = hostingView
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            hostingView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
        ])
        let height = hostingView.heightAnchor.constraint(equalToConstant: 600)
        height.isActive = true
        context.coordinator.heightConstraint = height
        context.coordinator.onScrolledChange = self.onScrolledChange
        context.coordinator.observe(scrollView.contentView)

        self.updateSearchScrolling(for: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        (scrollView.documentView as? NSHostingView<AnyView>)?.rootView = self.hostedContent(context.coordinator)
        context.coordinator.onScrolledChange = self.onScrolledChange
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        self.updateSearchScrolling(for: scrollView)
    }

    private func updateSearchScrolling(for scrollView: NSScrollView) {
        self.searchScrollCoordinator.attach(scrollView)
        self.searchScrollCoordinator.requestScroll(
            to: self.searchScrollTarget,
            requestID: self.searchScrollRequest
        )
    }
}
