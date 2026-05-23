//
//  SafeAreaInsets.swift
//  Heavier
//

import SwiftUI

struct SafeAreaInsetsKey: PreferenceKey {
    static var defaultValue: EdgeInsets = .init()
    static func reduce(value: inout EdgeInsets, nextValue: () -> EdgeInsets) {
        value = nextValue()
    }
}

extension View {
    /// Reads the receiving view's safe area insets and writes them into the binding.
    /// Works anywhere a SwiftUI view hierarchy is rendered — including previews — because
    /// it uses a background GeometryReader and PreferenceKey rather than UIKit lookups.
    func readSafeAreaInsets(into binding: Binding<EdgeInsets>) -> some View {
        background(
            GeometryReader { geo in
                Color.clear.preference(key: SafeAreaInsetsKey.self, value: geo.safeAreaInsets)
            }
        )
        .onPreferenceChange(SafeAreaInsetsKey.self) { binding.wrappedValue = $0 }
    }
}
