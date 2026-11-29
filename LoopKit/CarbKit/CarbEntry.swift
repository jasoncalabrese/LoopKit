//
//  CarbEntry.swift
//  CarbKit
//
//  Created by Nathan Racklyeft on 1/3/16.
//  Copyright © 2016 Nathan Racklyeft. All rights reserved.
//

import Foundation
import HealthKit


public protocol CarbEntry: SampleValue {
    var absorptionTime: TimeInterval? { get }
    /// What the carb math counts: the whole quantity, except for rescue carbs (custom, RescueCarbTag)
    var countedQuantity: HKQuantity { get }
}

extension CarbEntry {
    public var countedQuantity: HKQuantity { quantity }
}

/// Rescue carbs (custom, ns-analysis docs/loop-assistant.md, situation 2). They're recorded in
/// full, but the part that treats a low is never counted, so Loop never doses for it; only an
/// overtreatment counts. Like Afrezza's potency factor, but the uncounted part is set per entry,
/// in its food type, and only by code (Loop's assistant). An edited food type counts in full.
public enum RescueCarbTag {
    private static let prefix = "🧃 -"
    private static let suffix = "g"

    /// The food type for rescue carbs whose first `uncountedGrams` treat the low
    public static func foodType(uncountedGrams: Int) -> String {
        "\(prefix)\(uncountedGrams)\(suffix)"
    }

    /// The grams a food type says aren't counted, or nil when it isn't a rescue tag
    public static func uncountedGrams(in foodType: String?) -> Double? {
        guard let foodType, foodType.hasPrefix(prefix), foodType.hasSuffix(suffix),
              let grams = Double(foodType.dropFirst(prefix.count).dropLast(suffix.count)), grams >= 0
        else {
            return nil
        }
        return grams
    }

    public static func isRescue(_ foodType: String?) -> Bool {
        uncountedGrams(in: foodType) != nil
    }

    static func counted(_ quantity: HKQuantity, foodType: String?) -> HKQuantity {
        guard let uncounted = uncountedGrams(in: foodType), uncounted > 0 else { return quantity }
        return HKQuantity(unit: .gram(), doubleValue: max(quantity.doubleValue(for: .gram()) - uncounted, 0))
    }
}

