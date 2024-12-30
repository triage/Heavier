//
//  MuscleGroupSelector.swift
//  Heavier
//
//  Created by Eric Schulte on 12/30/24.
//

import Foundation
import SwiftUI

extension MuscleGroup {
    var localizedDescription: String {
        switch self {
        case .core:
            return String(localized: "Core")
        case .pull:
            return String(localized: "Pull")
        case .legs:
            return String(localized: "Legs")
        case .push:
            return String(localized: "Push")
        }
    }
}

struct MuscleGroupItem: View {
    let groupSelected: MuscleGroup?
    let group: MuscleGroup
    
    var color: Color {
        if let groupSelected = groupSelected {
            if groupSelected == group {
                return group.color
            }
            return Color(.groupUnselected)
        } else {
            // nothing selected
            return group.color
        }
    }
    
    var body: some View {
        HStack {
            Text(group.localizedDescription)
                .sfCompactDisplay(groupSelected == group ? .bold : .regular, size: 15.0)
                .padding(9.0)
                .padding([.trailing, .leading], 8.0)
        }.background(
            RoundedRectangle(cornerRadius: 18.0)
                .foregroundStyle(color)
                .overlay(
                    RoundedRectangle(cornerRadius: 18.0)
                        .stroke(.white.opacity(0.8), lineWidth: groupSelected == group ? 2.0 : 0.0)
                        .padding(3.0)
                )
        )
    }
}

struct MuscleGroupSelector: View {
    @Binding var groupSelected: MuscleGroup?
    
    var body: some View {
        HStack {
            ForEach(MuscleGroup.allCases, id: \.rawValue) { group in
                MuscleGroupItem(
                    groupSelected: groupSelected,
                    group: group
                )
                .onTapGesture {
                    withAnimation {
                        if groupSelected == group {
                            groupSelected = nil
                        } else {
                            groupSelected = group
                        }
                    }
                }
            }
        }
    }
}

struct MuscleGroupSelectorPreview: PreviewProvider {
    static var previews: some View {
        Group {
            MuscleGroupSelector(groupSelected: .constant(.legs))
                .previewDisplayName("Legs")
            MuscleGroupSelector(groupSelected: .constant(.core))
                .previewDisplayName("Core")
        }
    }
}
