//
//  MuscleGroupSelector.swift
//  Heavier
//
//  Created by Eric Schulte on 12/30/24.
//

import Foundation
import SwiftUI

extension MovementType {
    var localizedDescription: String? {
        switch self {
        case .core:
            return String(localized: "Core")
        case .pull:
            return String(localized: "Pull")
        case .legs:
            return String(localized: "Legs")
        case .push:
            return String(localized: "Push")
        default:
            return nil
        }
    }
}

struct MovementTypeItem<Accessory: View>: View {
    let movementTypeSelected: MovementType?
    let movementType: MovementType
    let accessoryView: Accessory

    init(
        movementTypeSelected: MovementType?,
        movementType: MovementType,
        @ViewBuilder accessoryView: () -> Accessory
    ) {
        self.movementTypeSelected = movementTypeSelected
        self.movementType = movementType
        self.accessoryView = accessoryView()
    }

    var color: Color {
        if let movementTypeSelected = movementTypeSelected {
            if movementTypeSelected == movementType {
                return movementType.color
            }
            return Color(.groupUnselected)
        } else {
            // nothing selected
            return movementType.color
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(movementType.localizedDescription ?? "")
                .sfCompactDisplay(movementTypeSelected == movementType ? .bold : .regular, size: 15.0)
                .padding(9.0)
                .padding([.trailing, .leading], 8.0)
            accessoryView
        }.background(
            RoundedRectangle(cornerRadius: 18.0)
                .foregroundStyle(color)
                .overlay(
                    RoundedRectangle(cornerRadius: 18.0)
                        .stroke(.white.opacity(0.8), lineWidth: movementTypeSelected == movementType ? 2.0 : 0.0)
                        .padding(3.0)
                )
        )
    }
}

extension MovementTypeItem where Accessory == EmptyView {
    init(movementTypeSelected: MovementType?, movementType: MovementType) {
        self.init(movementTypeSelected: movementTypeSelected, movementType: movementType) { EmptyView() }
    }
}

struct MovementTypeSelector: View {
    @Binding var movementTypeSelected: MovementType?
    
    var body: some View {
        HStack {
            ForEach(MovementType.allCases.filter { $0 != .unknown }, id: \.rawValue) { movementType in
                MovementTypeItem(
                    movementTypeSelected: movementTypeSelected,
                    movementType: movementType
                )
                .onTapGesture {
                    withAnimation {
                        if movementTypeSelected == movementType {
                            movementTypeSelected = nil
                        } else {
                            movementTypeSelected = movementType
                        }
                    }
                }
            }
        }
    }
}

struct MovementTypeSelectorPreview: PreviewProvider {
    static var previews: some View {
        Group {
            MovementTypeSelector(movementTypeSelected: .constant(.legs))
                .previewDisplayName("Legs")
            MovementTypeSelector(movementTypeSelected: .constant(.core))
                .previewDisplayName("Core")
        }
    }
}
