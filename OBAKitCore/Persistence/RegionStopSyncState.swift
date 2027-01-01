//
//  RegionStopSyncState.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import GRDB

/// HTTP conditional validation tokens (`ETag` and `Last-Modified`) for a single
/// `(regionID, agencyID)` pair.
struct AgencySyncValidator: Codable, Equatable, Sendable {
    let etag: String?
    let lastModified: String?

    init(etag: String? = nil, lastModified: String? = nil) {
        self.etag = etag?.isEmpty == true ? nil : etag
        self.lastModified = lastModified?.isEmpty == true ? nil : lastModified
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedETag = try container.decodeIfPresent(String.self, forKey: .etag)
        let decodedLastModified = try container.decodeIfPresent(String.self, forKey: .lastModified)
        self.init(etag: decodedETag, lastModified: decodedLastModified)
    }

    var isEmpty: Bool {
        etag == nil && lastModified == nil
    }
}

/// What happened the last time a region's stops were synced from
/// `stops-for-agency` (#1555). One row per region.
struct RegionStopSyncState: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "regionStopSync"

    enum Outcome: String, Codable, Sendable {
        /// Every agency's stops were written, and stops the server no longer
        /// lists were deleted.
        case complete

        /// Some agencies failed. What arrived was written; nothing was deleted.
        case partial

        /// Nothing usable arrived: agencies-with-coverage failed or listed no
        /// agencies, every agency failed, or Low Data Mode refused the download. Also
        /// a server without the endpoint that didn't answer for every agency's routes.
        case failed

        /// The first agency's answer was an HTML page: the server lacks the endpoint.
        /// Every agency's routes were written instead.
        case unsupported

        /// A maglev server with more than one agency. maglev lists a stop shared
        /// by two agencies twice, under two IDs, so the map would show both.
        case skippedMultiAgency
    }

    let regionId: Int
    let outcome: Outcome
    let lastAttemptAt: Date

    /// When a full sync last completed. A 304 doesn't move it: the rows keep
    /// that sync's stamp, and a full sync must restamp them every week, well
    /// before the 30-day purge would remove them. Nil until the first one.
    let lastSuccessAt: Date?

    /// maglev's feed fingerprint from the first agency of the last complete sync,
    /// sent back as `If-None-Match` when no per-agency entry overrides it. Always
    /// nil for Java servers, whose ETag changes on every response.
    let etag: String?

    /// maglev's HTTP `Last-Modified` header from the first agency of the last
    /// complete sync, sent back as `If-Modified-Since`. Always nil for Java servers.
    let lastModified: String?

    /// The app version that recorded this, so an update re-probes a server
    /// recorded as unsupported.
    let appVersion: String

    /// Identifier of the staged stop snapshot readers should use. Staged rows
    /// become visible when this marker is published, not while they are written.
    let publishedSyncID: String?

    /// Per-agency conditional validators (`ETag` and `Last-Modified`) for maglev
    /// servers, keyed by `agencyID` and scoped to this `regionId` row. Always empty
    /// for Java servers, whose ETag changes on every response and never answers 304.
    let agencyValidators: [String: AgencySyncValidator]

    init(
        regionId: Int,
        outcome: Outcome,
        lastAttemptAt: Date,
        lastSuccessAt: Date?,
        etag: String?,
        appVersion: String,
        publishedSyncID: String? = nil,
        lastModified: String? = nil,
        agencyValidators: [String: AgencySyncValidator] = [:]
    ) {
        self.regionId = regionId
        self.outcome = outcome
        self.lastAttemptAt = lastAttemptAt
        self.lastSuccessAt = lastSuccessAt
        self.etag = etag?.isEmpty == true ? nil : etag
        self.lastModified = lastModified?.isEmpty == true ? nil : lastModified
        self.appVersion = appVersion
        self.publishedSyncID = publishedSyncID
        self.agencyValidators = agencyValidators.filter { !$0.value.isEmpty }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        regionId = try container.decode(Int.self, forKey: .regionId)
        outcome = try container.decode(Outcome.self, forKey: .outcome)
        lastAttemptAt = try container.decode(Date.self, forKey: .lastAttemptAt)
        lastSuccessAt = try container.decodeIfPresent(Date.self, forKey: .lastSuccessAt)
        let decodedETag = try container.decodeIfPresent(String.self, forKey: .etag)
        etag = decodedETag?.isEmpty == true ? nil : decodedETag
        let decodedLastModified = try container.decodeIfPresent(String.self, forKey: .lastModified)
        lastModified = decodedLastModified?.isEmpty == true ? nil : decodedLastModified
        appVersion = try container.decode(String.self, forKey: .appVersion)
        publishedSyncID = try container.decodeIfPresent(String.self, forKey: .publishedSyncID)
        let decodedValidators = try container.decodeIfPresent([String: AgencySyncValidator].self, forKey: .agencyValidators) ?? [:]
        agencyValidators = decodedValidators.filter { !$0.value.isEmpty }
    }

    var hasConditionalValidators: Bool {
        etag != nil || lastModified != nil || agencyValidators.values.contains { !$0.isEmpty }
    }

    /// Returns stored conditional validators for `(regionId, agencyID)`, falling
    /// back to the top-level `etag`/`lastModified` for the first agency when
    /// reading legacy rows created before `agencyValidators` existed.
    func validator(forAgencyID agencyID: String, isFirstAgency: Bool = false) -> AgencySyncValidator? {
        if let validator = agencyValidators[agencyID], !validator.isEmpty {
            return validator
        }
        if isFirstAgency {
            let legacy = AgencySyncValidator(etag: etag, lastModified: lastModified)
            return legacy.isEmpty ? nil : legacy
        }
        return nil
    }

    // Seconds since 1970, like `cachedStop.lastUpdated`, rather than GRDB's
    // millisecond date strings.
    static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSince1970
    }

    static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSince1970
    }
}
