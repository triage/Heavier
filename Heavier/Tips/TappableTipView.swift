//
//  TappableTipView.swift
//  Heavier
//

import SwiftUI
import TipKit

/// A Tip that provides Siri invocation phrases for display in a detail sheet.
protocol SiriTip: Tip {
    var invocationPhrases: [String] { get }
}

/// A wrapper around `TipView` that presents a sheet with the tip's
/// invocation phrases and message when the user taps the tip's action button.
struct TappableTipView<T: SiriTip>: View {
    let tip: T
    @State private var showSheet = false

    var body: some View {
        TipView(tip) { action in
            showSheet = true
        }
        .foregroundStyle(Color(.textInverseBackground))
        .tint(Color(.textInverse))
        .sheet(isPresented: $showSheet) {
            VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
                ForEach(tip.invocationPhrases, id: \.self) { phrase in
                    Text("\"\(phrase)\"")
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                }

                Spacer()
                    .frame(height: Theme.Spacing.large)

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
}
