//
//  TappableTipView.swift
//  Heavier
//

import SwiftUI
import TipKit

/// A wrapper around `TipView` that presents a sheet with the tip's
/// message when the user taps the tip's action button.
struct TappableTipView<T: Tip>: View {
    let tip: T
    @State private var showSheet = false

    var body: some View {
        TipView(tip) { action in
            if action.id == Constants.learnMoreActionID {
                showSheet = true
            }
        }
        .sheet(isPresented: $showSheet) {
            VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
                tip.title
                    .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                if let message = tip.message {
                    message
                }
                Spacer()
            }
            .padding(Theme.Spacing.large)
            .frame(maxWidth: .infinity, alignment: .leading)
            .presentationDetents([.medium])
        }
    }

    private enum Constants {
        static let learnMoreActionID = "learn-more"
    }
}
