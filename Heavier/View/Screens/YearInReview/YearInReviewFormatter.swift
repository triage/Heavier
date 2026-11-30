//
//  YearInReviewFormatter.swift
//  Heavier
//
//  Created by Claude on 2026-11-25.
//

import Foundation

/// Every number a Year in Review slide shows, formatted for the user's locale
/// and unit setting. The server sends raw values in kilograms; nothing on a
/// slide interpolates one directly.
struct YearInReviewFormatter {

    private typealias MetricImperial = Constants.Measurement.Conversion.MetricImperialConversion

    let units: Settings.Units
    let locale: Locale

    init(units: Settings.Units = Settings.shared.units, locale: Locale = .current) {
        self.units = units
        self.locale = locale
    }

    /// 1,234 — grouped, no decimals.
    func integer(_ value: Double) -> String {
        number(value, fractionDigits: 0)
    }

    /// 3.1 — one decimal place, dropped when zero.
    func oneDecimal(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 1
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// 34% — a share, whole percent.
    func percent(_ fraction: Double) -> String {
        percentFormatter(signed: false).string(from: NSNumber(value: fraction)) ?? ""
    }

    /// +30% — a gain, always signed.
    func signedPercent(_ fraction: Double) -> String {
        percentFormatter(signed: true).string(from: NSNumber(value: fraction)) ?? ""
    }

    /// A weight the server sent in kilograms, converted to the user's unit.
    /// Just the number; pair it with `unitLabel` or `unitName`.
    func weight(kilograms: Double) -> String {
        integer(convert(kilograms: kilograms))
    }

    func convert(kilograms: Double) -> Double {
        units == .imperial ? kilograms * Double(MetricImperial.factor) : kilograms
    }

    /// "lb" / "kg".
    var unitLabel: String {
        units.label
    }

    /// "pounds" / "kilograms".
    var unitName: String {
        units.pluralName
    }

    /// The month's standalone name ("March", "März", "3月"), for 1–12.
    func monthName(_ month: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        let symbols = formatter.standaloneMonthSymbols ?? []
        guard symbols.indices.contains(month - 1) else {
            return ""
        }
        return symbols[month - 1].localizedCapitalized
    }

    private func number(_ value: Double, fractionDigits: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.maximumFractionDigits = fractionDigits
        return formatter.string(from: NSNumber(value: value)) ?? String(Int(value))
    }

    private func percentFormatter(signed: Bool) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .percent
        formatter.maximumFractionDigits = 0
        if signed {
            formatter.positivePrefix = formatter.plusSign + formatter.positivePrefix
        }
        return formatter
    }
}
