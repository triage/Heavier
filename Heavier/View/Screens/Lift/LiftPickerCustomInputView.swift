//
//  LiftPickerCustomInputView.swift
//  Overload
//
//  Created by Eric Schulte on 1/14/26.
//

import Foundation
import SwiftUI

struct LiftPickerCustomInputView: View {
    
    @Binding var customInput: String
    @Binding var isPresented: Bool
    @FocusState private var isTextFieldFocused: Bool
    
    let onSubmit: (Float) -> Void
    
    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                TextField("Weight", text: $customInput)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.plain)
                    .sfCompactDisplay(.regular, size: Theme.Font.Size.giga * 2)
                    .multilineTextAlignment(.center)
                    .focused($isTextFieldFocused)
                    .onAppear {
                        isTextFieldFocused = true
                    }
            }
            .padding()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        if let floatValue = Float(customInput) {
                            onSubmit(floatValue)
                        }
                        isPresented = false
                    } label: {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
