//
//  NumberFormatter+Weight.swift
//  Heavier
//
//  Created by Eric Schulte on 12/3/24.
//

import Foundation

extension NumberFormatter {
    enum Heavier {
        private enum Constants {
            /// Fraction digits kept for the weight of a single lift. Two keeps the
            /// fractional plates people load (17.5 lb, 11.25 kg, 45.25 lb) exact, and
            /// still hides the noise of converting through stored kilograms
            /// (17.5 lb comes back as 17.4999…).
            static let liftWeightMaximumFractionDigits = 2
        }

        /// Whole numbers, for totals (daily volume, volume remaining) and weights that
        /// were converted between units, where a fraction is noise. Don't use it for the
        /// weight of a single lift: it speaks 17.5 as 18. Use `liftWeightFormatter`.
        static var weightFormatter: NumberFormatter {
            let numberFormatter = NumberFormatter()
            numberFormatter.maximumFractionDigits = 0
            numberFormatter.usesGroupingSeparator = true
            return numberFormatter
        }

        /// The weight of a single lift, as the user loaded it: 17.5 stays 17.5, 135 stays 135.
        static var liftWeightFormatter: NumberFormatter {
            let numberFormatter = NumberFormatter()
            numberFormatter.numberStyle = .decimal
            numberFormatter.minimumFractionDigits = 0
            numberFormatter.maximumFractionDigits = Constants.liftWeightMaximumFractionDigits
            numberFormatter.usesGroupingSeparator = true
            return numberFormatter
        }

        static var ordinalDayFormatter: NumberFormatter {
            let numberFormatter = NumberFormatter()
            numberFormatter.numberStyle = .ordinal
            numberFormatter.locale = Locale.current
            return numberFormatter
        }
    }
}
