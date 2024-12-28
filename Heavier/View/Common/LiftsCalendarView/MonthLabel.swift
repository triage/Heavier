//
//  MonthLabel.swift
//  Heavier
//
//  Created by Eric Schulte on 12/27/20.
//

import Foundation
import SwiftUI
import HorizonCalendar
import CoreText
import UIKit

struct MonthLabel: View {
    struct InvariantViewProperties: Hashable {}
    let viewModel: ViewModel
    
    private static let font = Theme.Font.SFDisplay(variation: .regular, size: Theme.Font.Size.large)
    
    struct ViewModel: Equatable {
        let month: MonthComponents
        var text: String {
            return "\(Calendar.current.monthSymbols[month.month - 1]) - \(month.year)"
        }
    }
    
    var body: some View {
        HStack {
            Text(viewModel.text)
                .foregroundStyle(Color(.calendarMonth))
                .modifier(MonthLabel.font)
                .padding(.leading, UI.List.separatorInset)
            Spacer()
        }
    }
}
