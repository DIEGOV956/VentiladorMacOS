import AppKit
import SwiftUI

enum AppWindowRole: Hashable {
    case dashboard
    case settings
    case learningReport
    case automationReview
}

/// Tracks actual AppKit windows: SwiftUI can create a suppressed scene before it
/// is visible, so a view's onAppear/onDisappear is not a window lifecycle signal.
@MainActor
final class AppWindowCoordinator: NSObject {
    static let shared = AppWindowCoordinator()

    private final class WindowReference {
        weak var window: NSWindow?
        var isClosed = false
        init(_ window: NSWindow) { self.window = window }
    }

    private var windows: [AppWindowRole: WindowReference] = [:]
    private var requestedRole: AppWindowRole?
    private let setRegular: (Bool) -> Void
    private let activate: () -> Void
    private let present: (NSWindow) -> Void

    init(
        setRegular: @escaping (Bool) -> Void = {
            NSApplication.shared.setActivationPolicy($0 ? .regular : .accessory)
        },
        activate: @escaping () -> Void = {
            NSApplication.shared.activate(ignoringOtherApps: true)
        },
        present: @escaping (NSWindow) -> Void = {
            if $0.isMiniaturized { $0.deminiaturize(nil) }
            $0.makeKeyAndOrderFront(nil)
        }
    ) {
        self.setRegular = setRegular
        self.activate = activate
        self.present = present
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification, object: nil
        )
    }

    func open(_ role: AppWindowRole, using openScene: () -> Void) {
        requestedRole = role
        setRegular(true)
        // A known window can be restored directly, including after minimization.
        // Otherwise SwiftUI creates it and the bridge below completes the focus.
        if let reference = windows[role], !reference.isClosed, let window = reference.window {
            show(window, role: role)
        } else {
            openScene()
            activate()
        }
    }

    func register(_ window: NSWindow, as role: AppWindowRole) {
        windows[role] = WindowReference(window)
        if requestedRole == role {
            show(window, role: role)
        }
    }

    func synchronizeActivationPolicy() {
        let hasUserWindow = windows.values.contains {
            guard !$0.isClosed else { return false }
            guard let window = $0.window else { return false }
            return window.isVisible || window.isMiniaturized
        }
        setRegular(requestedRole != nil || hasUserWindow)
    }

    /// A process activation (including an intent or a login launch) is not a
    /// request to open the dashboard. Returning false also prevents AppKit's
    /// default reopen behavior from creating an untitled user window.
    func handleApplicationReopen() -> Bool {
        synchronizeActivationPolicy()
        return false
    }

    private func show(_ window: NSWindow, role: AppWindowRole) {
        requestedRole = nil
        windows[role]?.isClosed = false
        setRegular(true)
        present(window)
        activate()
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let role = windows.first(where: { $0.value.window === window })?.key else { return }
        // SwiftUI may retain a closed Settings window and reuse its content
        // without another viewDidMoveToWindow. Keep only a weak identity so its
        // next key notification can complete a fresh openSettings() request.
        windows[role]?.isClosed = true
        synchronizeActivationPolicy()
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let role = windows.first(where: { $0.value.window === window })?.key else { return }
        windows[role]?.isClosed = false
        if requestedRole == role { requestedRole = nil }
        setRegular(true)
    }
}

/// Identifies the destination without relying on localized titles, private
/// SwiftUI window identifiers, or delayed scans of every application window.
struct AppWindowRegistration: NSViewRepresentable {
    let role: AppWindowRole

    func makeNSView(context: Context) -> RegistrationView {
        RegistrationView(role: role)
    }

    func updateNSView(_ nsView: RegistrationView, context: Context) {}

    final class RegistrationView: NSView {
        let role: AppWindowRole

        init(role: AppWindowRole) {
            self.role = role
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                AppWindowCoordinator.shared.register(window, as: role)
            }
        }
    }
}
