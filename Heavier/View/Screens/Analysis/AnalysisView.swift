//
//  AnalysisView.swift
//  Heavier
//
//  Created by Eric Schulte on 8/22/26.
//

import Foundation
import SwiftUI

/// Placeholder for the on-device history analysis screen. Intentionally empty
/// until the analysis surface lands; it exists now so the tab it backs is real
/// navigation rather than a stub wired up later.
struct AnalysisView: View {
    var body: some View {
        VStack {
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AnalysisView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            AnalysisView()
                .previewDisplayName("Light")
            AnalysisView()
                .colorScheme(.dark)
                .previewDisplayName("Dark")
        }
    }
}
