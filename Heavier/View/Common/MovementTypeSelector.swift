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
    let movementTypesSelected: Set<MovementType>?
    let movementType: MovementType
    let accessoryView: Accessory

    init(
        movementTypeSelected: MovementType?,
        movementTypesSelected: Set<MovementType>?,
        movementType: MovementType,
        @ViewBuilder accessoryView: () -> Accessory
    ) {
        self.movementTypeSelected = movementTypeSelected
        self.movementTypesSelected = movementTypesSelected
        self.movementType = movementType
        self.accessoryView = accessoryView()
    }

    var isSelected: Bool {
        if let selected = movementTypeSelected {
            return selected == movementType
        } else if let selectedSet = movementTypesSelected {
            return selectedSet.contains(movementType)
        } else {
            return false
        }
    }

    var color: Color {
        if movementTypeSelected != nil || movementTypesSelected != nil {
            return isSelected ? movementType.color : Color(.groupUnselected)
        } else {
            // nothing selected
            return movementType.color
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(movementType.localizedDescription ?? "")
                .sfCompactDisplay(isSelected ? .bold : .regular, size: 15.0)
                .padding(9.0)
                .padding([.trailing, .leading], 8.0)
            accessoryView
        }.background(
            RoundedRectangle(cornerRadius: 18.0)
                .foregroundStyle(color)
                .overlay(
                    RoundedRectangle(cornerRadius: 18.0)
                        .stroke(.white.opacity(0.8), lineWidth: isSelected ? 2.0 : 0.0)
                        .padding(3.0)
                )
        )
    }
}

extension MovementTypeItem where Accessory == EmptyView {
    init(
        movementTypeSelected: MovementType?,
        movementTypesSelected: Set<MovementType>?,
        movementType: MovementType
    ) {
        self.init(movementTypeSelected: movementTypeSelected, movementTypesSelected: movementTypesSelected, movementType: movementType) { EmptyView() }
    }
}

struct MovementTypeSelector: View {
    @Binding private var movementTypeSelected: MovementType?
    @Binding private var movementTypesSelected: Set<MovementType>?
    private let isMultiSelect: Bool

    // Single selection initializer
    init(movementTypeSelected: Binding<MovementType?>) {
        self._movementTypeSelected = movementTypeSelected
        self._movementTypesSelected = .constant(nil)
        self.isMultiSelect = false
    }

    // Multi selection initializer
    init(movementTypesSelected: Binding<Set<MovementType>?>) {
        self._movementTypesSelected = movementTypesSelected
        self._movementTypeSelected = .constant(nil)
        self.isMultiSelect = true
    }

    var body: some View {
        HStack {
            ForEach(MovementType.allCases.filter { $0 != .unknown }, id: \.rawValue) { movementType in
                MovementTypeItem(
                    movementTypeSelected: isMultiSelect ? nil : movementTypeSelected,
                    movementTypesSelected: isMultiSelect ? movementTypesSelected : nil,
                    movementType: movementType
                )
                .onTapGesture {
                    withAnimation {
                        if isMultiSelect {
                            if var selectedSet = movementTypesSelected {
                                if selectedSet.contains(movementType) {
                                    selectedSet.remove(movementType)
                                } else {
                                    selectedSet.insert(movementType)
                                }
                                movementTypesSelected = selectedSet
                            } else {
                                movementTypesSelected = [movementType]
                            }
                        } else {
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
}

struct MovementTypeSelectorPreview: PreviewProvider {
    static var previews: some View {
        Group {
            MovementTypeSelector(movementTypeSelected: .constant(.legs))
                .previewDisplayName("Single Select - Legs")
            MovementTypeSelector(movementTypeSelected: .constant(.core))
                .previewDisplayName("Single Select - Core")
            MovementTypeSelector(movementTypesSelected: .constant([.push, .pull]))
                .previewDisplayName("Multi Select - Push & Pull")
            MovementTypeSelector(movementTypesSelected: .constant([]))
                .previewDisplayName("Multi Select - None")
        }
    }
}
// MARK: - Display Only Component

/// A read-only display of movement types (no interaction)
struct MovementTypeBadges: View {
    let movementTypes: [MovementType]
    
    var body: some View {
        HStack(spacing: 8) {
            ForEach(movementTypes.filter { $0 != .unknown }, id: \.rawValue) { movementType in
                HStack(spacing: 0) {
                    Text(movementType.localizedDescription ?? "")
                        .sfCompactDisplay(.bold, size: 15.0)
                        .padding(9.0)
                        .padding([.trailing, .leading], 8.0)
                }
                .background(
                    RoundedRectangle(cornerRadius: 18.0)
                        .foregroundStyle(movementType.color)
                        .overlay(
                            RoundedRectangle(cornerRadius: 18.0)
                                .stroke(.white.opacity(0.8), lineWidth: 2.0)
                                .padding(3.0)
                        )
                )
            }
        }
    }
}

#Preview("Movement Type Badges") {
    VStack(spacing: 20) {
        MovementTypeBadges(movementTypes: [.push, .pull])
        MovementTypeBadges(movementTypes: [.legs])
        MovementTypeBadges(movementTypes: [.core, .push, .legs])
    }
    .padding()
}

