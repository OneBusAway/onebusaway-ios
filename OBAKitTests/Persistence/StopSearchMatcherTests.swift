//
//  StopSearchMatcherTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class StopSearchMatcherTests: OBATestCase {

    private func makeStop(
        id: String,
        name: String,
        code: String = "100",
        lat: Double = 47.6,
        lon: Double = -122.3,
        regionId: Int = 1
    ) -> Stop {
        Stop(
            id: id,
            name: name,
            code: code,
            direction: "N",
            location: CLLocation(latitude: lat, longitude: lon),
            regionIdentifier: regionId
        )
    }

    @Test func `Intersection and acronym normalization matches expected stops`() {
        let uw = makeStop(id: "s1", name: "University of Washington Station", code: "10980")
        let intersection = makeStop(id: "s2", name: "15th Ave NW & NW Market St", code: "14010")
        let unrelated = makeStop(id: "s3", name: "Rainier Ave S & Henderson", code: "22000")

        let acronyms = StopSearchAcronyms(["uw": ["university of washington"]])
        let uwResults = StopSearchMatcher.rank(stops: [unrelated, uw, intersection], query: "UW", acronyms: acronyms)
        #expect(uwResults.map(\.id) == ["s1"])

        let intResults = StopSearchMatcher.rank(stops: [unrelated, intersection, uw], query: "15th and market")
        #expect(intResults.first?.id == "s2")
    }

    @Test func `A region without acronyms gets none of another region's`() {
        let stops = [
            "University of Washington Station", "U District Station", "Airport Terminal 2",
            "Seattle Central", "Westlake Ave N & South Lake Union", "Salt Lake Blvd"
        ].enumerated().map { makeStop(id: "s\($0.offset)", name: $0.element, code: "\(500 + $0.offset)") }

        // Not "slu": it is also the initials of a name here, and those match in every region.
        for query in ["uw", "slc", "sccc", "seatac"] {
            #expect(StopSearchMatcher.rank(stops: stops, query: query).map(\.name) == [], "\(query)")
        }
    }

    @Test func `Full street and direction names find abbreviated stop signs`() {
        let exact = makeStop(id: "exact", name: "Northwest Market Street")
        let abbreviated = makeStop(id: "abbreviated", name: "15th Ave NW & NW Market St")
        let unrelated = makeStop(id: "unrelated", name: "NW Market Station")
        let matches = StopSearchMatcher.rank(
            stops: [abbreviated, unrelated, exact], query: "Northwest Market Street",
            allowTypoTolerance: false
        )
        #expect(matches.map(\.id) == ["exact", "abbreviated"])
    }

    @Test func `Common abbreviations match without any acronyms`() {
        let stop = makeStop(id: "s1", name: "Northwest Market Street")
        #expect(StopSearchMatcher.rank(stops: [stop], query: "nw market st").map(\.id) == ["s1"])
    }

    @Test func `An acronym matches whatever case and accents the app wrote it in`() {
        let stop = makeStop(id: "s1", name: "Plac Dąbrowskiego")
        let acronyms = StopSearchAcronyms(["PŁD": ["Dąbrowskiego"]])
        #expect(StopSearchMatcher.rank(stops: [stop], query: "płd", acronyms: acronyms).map(\.id) == ["s1"])
    }

    @Test func `An empty expansion matches nothing`() {
        let stop = makeStop(id: "s1", name: "Rainier Ave S & Henderson")
        #expect(StopSearchMatcher.rank(stops: [stop], query: "uw", acronyms: StopSearchAcronyms(["uw": [""]])).isEmpty)
    }

    @Test func `Diacritic folding maps Polish L-stroke to ASCII with zero allowed edits`() throws {
        #expect(StopSearchMatcher.fold("Łódź") == "lodz")
        #expect(StopSearchMatcher.normalizedTokens("Plac Dąbrowskiego Łódź") == ["plac", "dabrowskiego", "lodz"])

        let lodz = makeStop(id: "p1", name: "Plac Dąbrowskiego Łódź", code: "902")
        let exactFoldMatch = try #require(
            StopSearchMatcher.score(stop: lodz, query: "lodz dabrowskiego", allowTypoTolerance: false)
        )
        #expect(exactFoldMatch.score == 400)
    }

    @Test func `Typo tolerance and code matching rank relevant stops first`() {
        let belltown = makeStop(id: "b1", name: "3rd Ave & Belltown Commons", code: "501")
        let other = makeStop(id: "o1", name: "Beacon Hill Station", code: "300")

        let typoResults = StopSearchMatcher.rank(stops: [other, belltown], query: "Belltwn")
        #expect(typoResults.first?.id == "b1")

        let codeResults = StopSearchMatcher.rank(stops: [other, belltown], query: "501")
        #expect(codeResults.first?.id == "b1")
    }

    @Test func `Distance tie-breaker orders closer stops first on equal text score`() {
        let near = makeStop(id: "near", name: "Pine St", code: "1", lat: 47.610, lon: -122.330)
        let far = makeStop(id: "far", name: "Pine St", code: "2", lat: 47.690, lon: -122.330)
        let origin = CLLocationCoordinate2D(latitude: 47.609, longitude: -122.330)

        let ranked = StopSearchMatcher.rank(stops: [far, near], query: "Pine", around: origin)
        #expect(ranked.map(\.id) == ["near", "far"])
    }

    @Test func `StopCacheRepository searchStopsMatching executes bounded SQL narrowing and ranking end to end`() {
        let db = makeStopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: db)

        let uw = makeStop(id: "uw", name: "University of Washington Station", code: "10980")
        let intersection = makeStop(id: "int", name: "15th Ave NW & NW Market St", code: "14010")
        let lodz = makeStop(id: "lodz", name: "Plac Dąbrowskiego Łódź", code: "902")
        let belltown = makeStop(id: "bell", name: "3rd Ave & Belltown Commons", code: "501")
        let otherRegion = makeStop(id: "other", name: "University of Washington Annex", code: "10981", regionId: 2)

        repository.saveStops([uw, intersection, lodz, belltown], regionId: 1)
        repository.saveStops([otherRegion], regionId: 2)

        let acronyms = StopSearchAcronyms(["uw": ["university of washington"]])
        #expect(repository.searchStopsMatching("UW", regionId: 1, acronyms: acronyms).map(\.id) == ["uw"])
        #expect(repository.searchStopsMatching("UW", regionId: 1).isEmpty)
        #expect(repository.searchStopsMatching("15th and market", regionId: 1).first?.id == "int")
        #expect(repository.searchStopsMatching("lodz", regionId: 1).first?.id == "lodz")
        #expect(repository.searchStopsMatching("Belltwn", regionId: 1).first?.id == "bell")
        #expect(repository.searchStopsMatching("1098", regionId: 1).map(\.id) == ["uw"])
        #expect(repository.searchStopsMatching("   ", regionId: 1).isEmpty)
    }

    @Test func `StopCacheRepository searchStopsMatching preserves recall past 250 common-token stops and for distant diacritics`() {
        let db = makeStopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: db)

        // 300 nearby stops all containing "St" near Seattle center so any fixed candidate cap
        // on "St" or nearest-N fallback would miss stops inserted later or farther away.
        var decoyStops: [Stop] = []
        for i in 0..<300 {
            decoyStops.append(
                makeStop(
                    id: String(format: "decoy_%04d", i),
                    name: "\(i)th St & Oak Ave",
                    code: String(format: "20%03d", i),
                    lat: 47.610 + Double(i) * 0.0001,
                    lon: -122.330
                )
            )
        }
        let targetPineSt = makeStop(
            id: "zz_pine_st",
            name: "Pine St & 3rd Ave",
            code: "99100",
            lat: 47.611,
            lon: -122.331
        )
        let distantDiacritic = makeStop(
            id: "zz_distant_lodz",
            name: "Plac Dąbrowskiego Łódź",
            code: "99200",
            lat: 48.200,
            lon: -122.900
        )

        repository.saveStops(decoyStops + [targetPineSt, distantDiacritic], regionId: 1)

        let center = CLLocationCoordinate2D(latitude: 47.610, longitude: -122.330)
        let pineResults = repository.searchStopsMatching("Pine St", regionId: 1, around: center, limit: 20)
        #expect(pineResults.first?.id == targetPineSt.id)

        let diacriticResults = repository.searchStopsMatching("lodz dabrowskiego", regionId: 1, around: center, limit: 20)
        #expect(diacriticResults.first?.id == distantDiacritic.id)
    }
}
