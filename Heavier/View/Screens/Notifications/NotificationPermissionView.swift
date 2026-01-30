//
//  NotificationPermissionView.swift
//  Heavier
//
//  Created by Claude on 2026-01-30.
//

import SwiftUI

struct NotificationPermissionView: View {
    let onDismiss: () -> Void

    @StateObject private var notificationManager = NotificationManager.shared

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Spacer()

            // Icon
            Image(systemName: "sparkles")
                .sfDisplay(.bold, size: Theme.Font.Size.giga)
                .foregroundStyle(Color(.accent))
                .padding(.bottom, Theme.Spacing.medium)

            // Title
            Text("Get Notifications from your AI Coach")
                .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Spacing.edgesDefault)

            // Body
            Text("Subscribe to notifications, and your coach will provide you a daily summary of how you did!")
                .sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Spacing.edgesDefault)
                .padding(.top, Theme.Spacing.small)

            Spacer()

            // Primary Button
            Button(action: {
                Task {
                    await notificationManager.requestPermission()
                    UserDefaults.notificationPermissionPromptShown = true
                    onDismiss()
                }
            }) {
                HStack {
                    Image(systemName: "bell")
                    Text("Let's do this")
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                }
                .padding(Theme.Spacing.medium)
                .frame(maxWidth: .infinity)
                .foregroundColor(Color(.textInverse))
                .background(Color(.accent))
                .cornerRadius(Theme.Spacing.medium * 2.0)
            }
            .padding(.horizontal, Theme.Spacing.edgesDefault)

            // Dismiss button
            Button(action: {
                UserDefaults.notificationPermissionPromptShown = true
                onDismiss()
            }) {
                Text("Maybe later")
                    .sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, Theme.Spacing.large)
        }
        .background(Color(.systemBackground))
    }
}

// MARK: - Previews
struct NotificationPermissionView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            NotificationPermissionView(onDismiss: {})
                .previewDisplayName("Light")

            NotificationPermissionView(onDismiss: {})
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark")
        }
    }
}
