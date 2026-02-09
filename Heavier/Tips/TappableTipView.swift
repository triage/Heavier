//
//  TappableTipView.swift
//  Heavier
//

import SwiftUI
import TipKit

/// A Tip that provides Siri invocation phrases for display in a detail sheet.
protocol SiriTip: Tip {
    var invocationPhrases: [String] { get }
    var examples: [String] { get }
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
            SheetContent(tip: tip)
        }
    }
    
    private struct SheetContent: View {
        let tip: T
        
        var body: some View {
            VStack(alignment: .center, spacing: Theme.Spacing.medium) {
                Image("tip")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 40, height: 40)
                    .padding(.bottom, Theme.Font.Size.large)
                ForEach(tip.invocationPhrases, id: \.self) { phrase in
                    Text("\"\(phrase)\"")
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                        .padding(.bottom, Theme.Spacing.small)
                }

                Spacer()
                    .frame(height: Theme.Spacing.large)

                ForEach(tip.examples, id: \.self) { example in
                    Text("\"\(example)\"")
                        .font(.system(size: 20))
                        .italic()
                        .padding(.bottom, Theme.Spacing.small)
                }

                Spacer()
            }
            .padding(Theme.Spacing.large)
            .frame(maxWidth: .infinity, alignment: .center)
            .presentationDetents([.medium])
        }
    }
}
