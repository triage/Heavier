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

public enum MovementType: String, CaseIterable, Decodable {
    case core
    case legs
    case push
    case pull
    case unknown
    
    var color: Color {
        Color(self.rawValue)
    }
}

public extension Array where Element == Lift {
    var movementTypes: Set<MovementType> {
        return Set(self.compactMap { $0.exercise?.movementType }.compactMap { MovementType(rawValue: $0) })
    }
}

struct DayLabel: View {
    
    /// Properties that are set once when we initialize the view.
    struct InvariantViewProperties: Hashable {}
    
    private static let fontDefault = Theme.Font.SFDisplay(variation: .regular, size: Theme.Font.Size.mediumPlus)
    private static let fontHasLifts = Theme.Font.SFDisplay(variation: .medium, size: Theme.Font.Size.mediumPlus)
    
    /// Properties that will vary depending on the particular date being displayed.
    struct ViewModel: Equatable {
        let lifts: [Lift]?
        let day: DayComponents
        let movementTypeSelected: MovementType?
        
        var hasLifts: Bool {
            guard let count = lifts?.count else {
                return false
            }
            return count > 0
        }
        
        var font: some ViewModifier {
            (hasLifts ? DayLabel.fontHasLifts : DayLabel.fontDefault)
        }
        
        var textColor: Color {
            if let movementTypeSelected = movementTypeSelected {
                return groups.contains(movementTypeSelected) ? Color(.calendarDayLifts) : Color(.calendarDayDefault)
            }
            return hasLifts ? Color(.calendarDayLifts) : Color(.calendarDayDefault)
        }
        
        var text: String {
            "\(day.day)"
        }
        
        var borderColor: Color {
            if let movementTypeSelected = movementTypeSelected {
                return groups.contains(movementTypeSelected) ? Color(.calendarDayLifts) : .clear
            }
            return hasLifts ? Color(.calendarDayLifts) : .clear
        }
        
        var borderWidth: CGFloat {
            hasLifts ? 2.0 : 0.0
        }
        
        var groups: [MovementType] {
            guard let lifts = lifts else {
                return [MovementType]()
            }
            let groups = Array(lifts.movementTypes)
            if let movementTypeSelected = movementTypeSelected {
                if groups.contains(movementTypeSelected) {
                    return [movementTypeSelected]
                }
                return []
            }
            return groups
        }
    }
    
    let viewModel: ViewModel
    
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
            .overlay(
                ForEach(Array(viewModel.groups.enumerated()), id: \.element) { item, element in
                    let width = 43 - CGFloat(item) * 8.0
                    Circle()
                        .stroke(element.color, lineWidth: 5.0)
                        .frame(width: width, height: width)
                }
            )
    }
}
