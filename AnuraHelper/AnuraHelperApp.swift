//
//  AnuraHelperApp.swift
//  AnuraHelper
//
//  Created by Michael Xu on 2026/2/8.
//

import SwiftUI
import Foundation

@main
struct AnuraHelperApp: App {
    @StateObject private var session = SessionManager.shared
    @Environment(\.scenePhase) private var scenePhase

    /// When true, show billing list; otherwise show login.
    @State private var isLoggedIn: Bool = false

    /// Token to force rebuilding LoginView after logout.
    @State private var loginViewResetToken = UUID()

    @State private var backgroundEnteredAt: Date? = nil

    var body: some Scene {
        WindowGroup {
            ZStack {
                if isLoggedIn {
                    BillingListView()
                } else {
                    LoginView()
                        .id(loginViewResetToken)
                }
            }
            .environmentObject(session)
            .reportUserActivity()
            .onAppear {
                let users = UserStorage.load()
                if !users.isEmpty {
                    SharedUsers = users
                    isLoggedIn = true
                } else {
                    isLoggedIn = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AppNotifications.didLogin)) { _ in
                isLoggedIn = true
            }
            .onReceive(NotificationCenter.default.publisher(for: AppNotifications.didLogout)) { _ in
                isLoggedIn = false
                // Force a fresh LoginView instance so @State resets.
                loginViewResetToken = UUID()
            }
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .background:
                session.appDidEnterBackground()
                backgroundEnteredAt = Date()
            case .active:
                // Auto-logout if the app stayed in background >= 15 minutes.
                if let backgroundEnteredAt {
                    let elapsed = Date().timeIntervalSince(backgroundEnteredAt)
                    if elapsed >= 15 * 60 {
                        performLogout()
                    }
                }
                backgroundEnteredAt = nil
            default:
                break
            }
        }
    }

    private func performLogout() {
        UserStorage.clear()

        let keys = SharedUsers.map { $0.key }
        SharedUsers.removeAll()

        for key in keys {
            try? AccessTokenStore.delete(for: key)
            try? RefreshTokenStore.delete(for: key)
        }

        session.unlock()
        NotificationCenter.default.post(name: AppNotifications.didLogout, object: nil)
    }
}
