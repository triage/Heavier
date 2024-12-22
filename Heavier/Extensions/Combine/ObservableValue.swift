//
//  ObservableValue.swift
//  Heavier
//
//  Created by Eric Schulte on 12/26/20.
//

import Foundation
import Combine

@Observable class ObservableValue<Type: Any> {
    var value: Type
    init(value: Type) {
        self.value = value
    }
}
