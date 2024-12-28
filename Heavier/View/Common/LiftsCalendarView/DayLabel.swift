//
//  DayLabel.swift
//  Heavier
//
//  Created by Eric Schulte on 12/27/20.
//

import Foundation
import SwiftUI
import HorizonCalendar
import UIKit

struct DayLabel: View {
    
    /// Properties that are set once when we initialize the view.
    struct InvariantViewProperties: Hashable {}
    
    private static let fontDefault = Theme.Font.SFDisplay(variation: .regular, size: Theme.Font.Size.mediumPlus)
    private static let fontHasLifts = Theme.Font.SFDisplay(variation: .medium, size: Theme.Font.Size.mediumPlus)
    
    /// Properties that will vary depending on the particular date being displayed.
    struct ViewModel: Equatable {
        let lifts: [Lift]?
        let day: DayComponents
        
        private var hasLifts: Bool {
            guard let count = lifts?.count else {
                return false
            }
            return count > 0
        }
        
        var font: some ViewModifier {
            (hasLifts ? DayLabel.fontHasLifts : DayLabel.fontDefault)
        }
        
        var textColor: Color {
            hasLifts ? Color(.calendarDayLifts) : Color(.calendarDayDefault)
        }
        
        var text: String {
            "\(day.day)"
        }
        
        var borderColor: Color {
            hasLifts ? Color(.calendarDayLifts) : .clear
        }
        
        var borderWidth: CGFloat = 2.0
    }
    
    let viewModel: ViewModel
    
    init(viewModel: ViewModel) {
        self.viewModel = viewModel
    }
    
    var body: some View {
        Text(viewModel.text)
            .modifier(viewModel.font)
            .multilineTextAlignment(.center)
            .clipped()
            .foregroundColor(viewModel.textColor)
            .frame(width: 100.0, height: 100.0)
            .overlay(
                Circle()
                    .stroke(viewModel.borderColor, lineWidth: viewModel.borderWidth)
                    .frame(width: 50.0, height: 50.0)
            )
    }
}
