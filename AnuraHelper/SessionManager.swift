import Foundation
import SwiftUI
import Combine
import UIKit

/// App-wide session/inactivity tracking.
///
/// Contract:
/// - Call `recordActivity()` whenever the user interacts.
/// - Call `appDidEnterBackground()` on background.
/// - Call `appWillEnterForeground()` on foreground. It will flip `requiresReauth` if idle > timeout.
/// - UI should present a biometric gate when `requiresReauth == true`.
@MainActor
final class SessionManager: ObservableObject {
    static let shared = SessionManager()

    var inactivityTimeout: TimeInterval = 15 * 60

    @Published private(set) var requiresReauth: Bool = false

    private var lastActiveAt: Date = Date()
    private var backgroundEnteredAt: Date? = nil

    private init() {}

    func recordActivity(now: Date = Date()) {
        lastActiveAt = now
    }

    func appDidEnterBackground(now: Date = Date()) {
        backgroundEnteredAt = now
        lastActiveAt = now
        #if DEBUG
        NSLog("[Session] enter background at %@", String(describing: now))
        #endif
    }

    func appWillEnterForeground(now: Date = Date()) {
        // Prefer background timestamp if available (more reliable for idle checks).
        let reference = backgroundEnteredAt ?? lastActiveAt
        let idle = now.timeIntervalSince(reference)
        #if DEBUG
        NSLog("[Session] will enter foreground at %@, idle=%.2fs, timeout=%.2fs", String(describing: now), idle, inactivityTimeout)
        #endif
        if idle > inactivityTimeout {
            requiresReauth = true
            #if DEBUG
            NSLog("[Session] requiresReauth = true")
            #endif
        }
        backgroundEnteredAt = nil
    }

    func unlock() {
        recordActivity()
        requiresReauth = false
        #if DEBUG
        NSLog("[Session] unlocked")
        #endif
    }

    func forceLock() {
        requiresReauth = true
    }
}

/// A view modifier that records basic user activity.
///
/// IMPORTANT: Avoid attaching gestures here because it can interfere with `NavigationLink`/list row tap handling.
struct ActivityReporterModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            // Record typing activity only.
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidChangeNotification)) { _ in
                SessionManager.shared.recordActivity()
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidChangeNotification)) { _ in
                SessionManager.shared.recordActivity()
            }
    }
}

extension View {
    func reportUserActivity() -> some View {
        modifier(ActivityReporterModifier())
    }
}
