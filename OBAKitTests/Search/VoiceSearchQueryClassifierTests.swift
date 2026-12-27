//
//  VoiceSearchQueryClassifierTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
@testable import OBAKit

/// Pure mapping from a spoken utterance to a `SearchRequest`.
@Suite(.serialized)
struct VoiceSearchQueryClassifierTests {

    @Test
    func `Mostly digits become a stop-number search`() {
        let request = VoiceSearchQueryClassifier.request(from: "  1234  ")

        #expect(request.searchType == .stopNumber)
        #expect(request.query == "1234")
    }

    @Test(arguments: ["1 0 2 0", "stop 1 0 2 0", "show me the bus stop 1 0 2 0", "정류장 1 0 2 0 보기"])
    func `Individually spoken digits become one stop code`(utterance: String) {
        let request = VoiceSearchQueryClassifier.request(from: utterance)

        #expect(request.searchType == .stopNumber)
        #expect(request.query == "1020")
    }

    @Test(arguments: ["12-34", "12 34", "1_390"])
    func `Structured stop IDs keep their separators`(code: String) {
        let request = VoiceSearchQueryClassifier.request(from: "stop \(code)")

        #expect(request.searchType == .stopNumber)
        #expect(request.query == code)
    }

    @Test
    func `Stop IDs with underscores stay stop-number searches`() {
        let request = VoiceSearchQueryClassifier.request(from: "1_390")

        #expect(request.searchType == .stopNumber)
        #expect(request.query == "1_390")
    }

    @Test
    func `Route cue strips the cue and searches by route`() {
        let request = VoiceSearchQueryClassifier.request(from: "route 40")

        #expect(request.searchType == .route)
        #expect(request.query == "40")
    }

    @Test
    func `Bus cue searches by route`() {
        let request = VoiceSearchQueryClassifier.request(from: "bus 8")

        #expect(request.searchType == .route)
        #expect(request.query == "8")
    }

    @Test
    func `English line cue searches by route`() {
        let request = VoiceSearchQueryClassifier.request(from: "line 40")

        #expect(request.searchType == .route)
        #expect(request.query == "40")
    }

    @Test
    func `Vehicle cue searches by vehicle ID`() {
        let request = VoiceSearchQueryClassifier.request(from: "vehicle 4351")

        #expect(request.searchType == .vehicleID)
        #expect(request.query == "4351")
    }

    /// Typed search offers a vehicle search only where the region has one.
    @Test
    func `Vehicle cue is no cue where vehicle search isn't available`() {
        let request = VoiceSearchQueryClassifier.request(from: "vehicle 4351", allowsVehicleSearch: false)

        #expect(request.searchType == .address)
        #expect(request.query == "vehicle 4351")
    }

    @Test
    func `A spoken route still searches routes where vehicle search isn't available`() {
        let request = VoiceSearchQueryClassifier.request(from: "route 40", allowsVehicleSearch: false)

        #expect(request.searchType == .route)
        #expect(request.query == "40")
    }

    @Test
    func `Plain place names default to address search`() {
        let request = VoiceSearchQueryClassifier.request(from: "Pike Place Market")

        #expect(request.searchType == .address)
        #expect(request.query == "Pike Place Market")
    }

    @Test
    func `Whitespace-only utterances stay empty address searches`() {
        let request = VoiceSearchQueryClassifier.request(from: "   ")

        #expect(request.searchType == .address)
        #expect(request.query.isEmpty)
    }

    @Test
    func `Route cue preserves remainder case`() {
        let request = VoiceSearchQueryClassifier.request(from: "Route Rapid Ride D")

        #expect(request.searchType == .route)
        #expect(request.query == "Rapid Ride D")
    }

    @Test
    func `Route cue with punctuation strips the separator`() {
        let request = VoiceSearchQueryClassifier.request(from: "route: 40")

        #expect(request.searchType == .route)
        #expect(request.query == "40")
    }

    @Test
    func `Business is not treated as a bus cue`() {
        let request = VoiceSearchQueryClassifier.request(from: "business district")

        #expect(request.searchType == .address)
        #expect(request.query == "business district")
    }

    @Test(arguments: [
        ("ruta 40", "40"),          // es
        ("Autobús 8", "8"),         // es
        ("linha 509", "509"),       // pt-BR
        ("ônibus 8", "8"),          // pt-BR
        ("autobus 64", "64"),       // it
        ("tuyến 32", "32"),         // vi
        ("خط 7", "7"),              // ar
        ("linya 4", "4"),           // fil
        ("버스 720", "720")          // ko
    ])
    func `Locale route cues search by route`(utterance: String, query: String) {
        let request = VoiceSearchQueryClassifier.request(from: utterance)

        #expect(request.searchType == .route)
        #expect(request.query == query)
    }

    @Test
    func `Multi-word cue wins over its shorter prefix`() {
        // "tuyến" alone would leave "xe buýt 32" as the query.
        let request = VoiceSearchQueryClassifier.request(from: "tuyến xe buýt 32")

        #expect(request.searchType == .route)
        #expect(request.query == "32")
    }

    @Test(arguments: [
        ("veículo 4351", "4351"),   // pt-BR
        ("veicolo 4351", "4351"),   // it
        ("phương tiện 4351", "4351"), // vi
        ("مركبة 4351", "4351"),     // ar
        ("sasakyan 4351", "4351")   // fil
    ])
    func `Locale vehicle cues search by vehicle ID`(utterance: String, query: String) {
        let request = VoiceSearchQueryClassifier.request(from: utterance)

        #expect(request.searchType == .vehicleID)
        #expect(request.query == query)
    }

    @Test
    func `Rutabaga is not treated as a ruta cue`() {
        let request = VoiceSearchQueryClassifier.request(from: "rutabaga farm")

        #expect(request.searchType == .address)
    }

    @Test(arguments: [
        ("stop 1020", "1020"),              // en
        ("bus stop 1020", "1020"),          // en
        ("parada 1020", "1020"),            // es / pt-BR
        ("arrêt 1020", "1020"),             // fr
        ("fermata 1020", "1020"),           // it
        ("przystanek 1020", "1020"),        // pl
        ("ponto 1020", "1020"),             // pt-BR
        ("остановка 1020", "1020"),         // ru
        ("trạm 1020", "1020"),              // vi
        ("محطة 1020", "1020"),              // ar
        ("hintuan 1020", "1020"),           // fil
        ("정류장 1020", "1020"),             // ko
        ("站点 1020", "1020"),               // zh-Hans
        ("站牌 1020", "1020")                // zh-Hant
    ])
    func `Direct stop cues search by stop number`(utterance: String, query: String) {
        let request = VoiceSearchQueryClassifier.request(from: utterance)

        #expect(request.searchType == .stopNumber)
        #expect(request.query == query)
    }

    @Test(arguments: [
        ("take bus 8", "8"),                        // en
        ("find route 44", "44"),                    // en
        ("catch line 40", "40"),                    // en
        ("take the bus 8", "8"),                    // en
        ("Take Route Rapid Ride D", "Rapid Ride D"), // en (case preserved)
        ("tomar el autobús 8", "8"),                // es
        ("buscar ruta 44", "44"),                   // es
        ("prendre le bus 8", "8"),                  // fr
        ("trouver la ligne 44", "44"),              // fr
        ("prendi l'autobus 8", "8"),                // it
        ("trova la linea 44", "44"),                // it
        ("jedź autobusem 8", "8"),                  // pl
        ("znajdź linię 44", "44"),                  // pl
        ("pegar o ônibus 8", "8"),                  // pt-BR
        ("encontrar a linha 509", "509"),           // pt-BR
        ("поехать на автобусе 8", "8"),             // ru
        ("найти маршрут 44", "44"),                 // ru
        ("đi xe buýt 8", "8"),                      // vi
        ("tìm tuyến 32", "32"),                     // vi
        ("اركب الحافلة 8", "8"),                    // ar
        ("ابحث عن خط 7", "7"),                      // ar
        ("sumakay sa bus 8", "8"),                  // fil
        ("hanapin ang ruta 44", "44"),              // fil
        ("버스 8 타기", "8"),                        // ko
        ("노선 44 찾기", "44"),                      // ko
        ("坐公交8", "8"),                            // zh-Hans
        ("找线路 44", "44"),                         // zh-Hans
        ("搭公車 8", "8"),                           // zh-Hant
        ("尋找路線44", "44")                         // zh-Hant
    ])
    func `Conversational route commands classify as route`(utterance: String, query: String) {
        let request = VoiceSearchQueryClassifier.request(from: utterance)

        #expect(request.searchType == .route)
        #expect(request.query == query)
    }

    @Test(arguments: [
        ("show stop 1020", "1020"),                 // en
        ("go to stop 1020", "1020"),                // en
        ("go to the bus stop 1020", "1020"),        // en
        ("show stop #1020", "1020"),                // en
        ("ir a la parada 1020", "1020"),            // es
        ("aller à l'arrêt 1020", "1020"),           // fr
        ("vai alla fermata 1020", "1020"),          // it
        ("pokaż przystanek 1020", "1020"),          // pl
        ("mostrar parada 1020", "1020"),            // pt-BR
        ("ir para o ponto 1020", "1020"),           // pt-BR
        ("показать остановку 1020", "1020"),        // ru
        ("xem trạm 1020", "1020"),                  // vi
        ("اعرض محطة 1020", "1020"),                 // ar
        ("اذهب إلى الموقف 1020", "1020"),           // ar
        ("ipakita ang hintuan 1020", "1020"),       // fil
        ("정류장 1020 보기", "1020"),                 // ko
        ("정류장 1020 보여줘", "1020"),               // ko
        ("查看站点1020", "1020"),                    // zh-Hans
        ("去公交站1020", "1020"),                    // zh-Hans
        ("查看站牌 1020", "1020")                    // zh-Hant
    ])
    func `Conversational stop commands classify as stop number`(utterance: String, query: String) {
        let request = VoiceSearchQueryClassifier.request(from: utterance)

        #expect(request.searchType == .stopNumber)
        #expect(request.query == query)
    }

    @Test(arguments: [
        ("find vehicle 4351", "4351"),              // en
        ("find vehicle 1234", "1234"),              // en
        ("find vehicle KCM_7001", "KCM_7001"),      // en (agency-prefixed token)
        ("show me the vehicle 4351", "4351"),       // en
        ("buscar vehículo 4351", "4351"),           // es
        ("trouver le véhicule 4351", "4351"),       // fr
        ("trova il veicolo 4351", "4351"),          // it
        ("znajdź pojazd 4351", "4351"),             // pl
        ("encontrar veículo 4351", "4351"),         // pt-BR
        ("найти транспорт 4351", "4351"),           // ru
        ("tìm phương tiện 4351", "4351"),           // vi
        ("اعثر على مركبة 4351", "4351"),            // ar
        ("hanapin ang sasakyan 4351", "4351"),      // fil
        ("차량 4351 찾기", "4351"),                  // ko
        ("查找车辆4351", "4351"),                    // zh-Hans
        ("尋找車輛 4351", "4351")                    // zh-Hant
    ])
    func `Conversational vehicle commands classify as vehicle ID`(utterance: String, query: String) {
        let request = VoiceSearchQueryClassifier.request(from: utterance)

        #expect(request.searchType == .vehicleID)
        #expect(request.query == query)
    }

    @Test(arguments: [
        "go to Pike Place Market",
        "Take 5 Oil Change",
        "Catch 22",
        "Showbox Market",
        "Stop & Shop",
        "Stop & Shop 3rd Avenue",
        "go to Stop & Shop on 3rd Ave",
        "stop at 45th and University",
        "bus stop near Pike",
        "take the bus to Seattle Center",
        "go to the bus station",
        "find a bus to downtown",
        "go to Route 66 Diner",
        "catch the bus",
        "find vehicle",
        "go to vehicle inspection station",
        "найти транспорт до центра",
        "Trasa Łazienkowska",
        "강남역 가기",
        "坐公交公司"
    ])
    func `Addresses and place names without transit cues stay address queries`(utterance: String) {
        let request = VoiceSearchQueryClassifier.request(from: utterance)

        #expect(request.searchType == .address)
        #expect(request.query == utterance)
    }
}
