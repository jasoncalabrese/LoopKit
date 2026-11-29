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

/// Rescue carbs (custom, ns-analysis docs/loop-assistant.md, situation 2): logged, but never
/// counted, so Loop never doses for them (Jason, 2026-12-03: rescue carbs are for logging and for
/// holding back more carb advice). Tagged by food type, like Afrezza's potency factor.
public enum RescueCarbTag {
    public static let foodType = "🧃"
    /// Before 2026-12-03: "🧃 -Ng", where only grams beyond N counted
    private static let legacyPrefix = "🧃 -"

    public static func isRescue(_ foodType: String?) -> Bool {
        foodType == Self.foodType || foodType?.hasPrefix(legacyPrefix) == true
    }

    static func counted(_ quantity: HKQuantity, foodType: String?) -> HKQuantity {
        guard let foodType, isRescue(foodType) else { return quantity }
        var uncounted = Double.infinity
        if foodType.hasPrefix(legacyPrefix), foodType.hasSuffix("g"), let grams = Double(foodType.dropFirst(legacyPrefix.count).dropLast()) {
            uncounted = grams
        }
        return HKQuantity(unit: .gram(), doubleValue: max(quantity.doubleValue(for: .gram()) - uncounted, 0))
    }
}

