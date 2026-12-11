//
//  EpochModel.swift
//  EVA
//
//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.
//

import Foundation

nonisolated struct EpochSegment: Identifiable, Sendable {
    let startSample: Int
    let endSample: Int
    let stimulusOffsetSamples: Int
    var category: String
    let sourceCode: String
    let sourceTimeSeconds: Double
    let colorIndex: Int
    let contributingEpochCount: Int
    /// Contributing subject/group id for grand-average segments (one seg per
    /// subject per category). `nil` for ordinary averages/epochs. `var` with a
    /// default so it joins the memberwise init while existing sites omit it.
    var subject: String? = nil

    /// Other averages fed by this trial. Its visible category is the pooled group.
    var additionalCategories: [String] = []

    var averageCategories: [String] { [category] + additionalCategories }

    var id: String {
        // `subject` disambiguates grand-average segments that share category +
        // sample range across subjects.
        "\(startSample)-\(endSample)-\(category)-\(sourceCode)-\(sourceTimeSeconds)-\(contributingEpochCount)-\(subject ?? "")"
    }
}

extension Array where Element == EpochSegment {
    /// Category-based analyses share the original sample ranges without copying signal data.
    nonisolated var categoryContributions: [EpochSegment] {
        guard contains(where: { !$0.additionalCategories.isEmpty }) else { return self }
        return flatMap { segment in
            segment.averageCategories.map { category in
                var contribution = segment
                contribution.category = category
                contribution.additionalCategories = []
                return contribution
            }
        }
    }
}

// Stored as a string key on grouped raw segments in categories.xml.
nonisolated struct EpochCategoryMembership: Codable, Sendable {
    let sourceCode: String
    let sourceTimeSeconds: Double
    let additionalCategories: [String]
}
