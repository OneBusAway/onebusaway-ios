//
//  VoiceSearchQueryClassifier.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Maps a spoken utterance to a `SearchRequest` for voice search (#1129).
enum VoiceSearchQueryClassifier {

    /// - Parameter allowsVehicleSearch: Whether the region can look vehicles up.
    ///   Typed search only offers a vehicle search when it can; without it a
    ///   vehicle cue is no cue, and the utterance goes on to the other cues and,
    ///   failing those, an address search.
    static func request(from utterance: String, allowsVehicleSearch: Bool = true) -> SearchRequest {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SearchRequest(query: "", type: .address)
        }

        if let withoutSuffix = strippingSuffix(from: trimmed, suffixes: Self.commandSuffixes),
           !withoutSuffix.isEmpty,
           let matched = classifyCue(in: withoutSuffix, fallback: trimmed, isCommandPath: true, allowsVehicleSearch: allowsVehicleSearch) {
            return matched
        }

        if let matched = classifyCue(in: trimmed, fallback: trimmed, allowsVehicleSearch: allowsVehicleSearch) {
            return matched
        }

        if let withoutCommand = strippingCue(
            from: trimmed,
            cues: Self.commandPrefixes,
            allowIdeographicBoundary: true
        ), !withoutCommand.isEmpty {
            let candidate = strippingCue(from: withoutCommand, cues: Self.connectors) ?? withoutCommand
            if let matched = classifyCue(in: candidate, fallback: trimmed, isCommandPath: true, allowsVehicleSearch: allowsVehicleSearch) {
                return matched
            }
        }

        if isMostlyStopNumber(trimmed) {
            return stopNumberRequest(for: trimmed)
        }

        return SearchRequest(query: trimmed, type: .address)
    }

    private static func classifyCue(
        in text: String,
        fallback: String,
        isCommandPath: Bool = false,
        allowsVehicleSearch: Bool
    ) -> SearchRequest? {
        if allowsVehicleSearch, let remainder = strippingCue(from: text, cues: Self.vehicleCues) {
            if isCommandPath {
                guard !remainder.isEmpty, isLikelyVehicleIdentifier(remainder) else {
                    return nil
                }
                return SearchRequest(query: remainder, type: .vehicleID)
            }
            return SearchRequest(query: remainder.isEmpty ? fallback : remainder, type: .vehicleID)
        }

        // Check stop cues before route cues so compound phrases like "bus stop 1020"
        // or "公交站 1020" do not lose to "bus" / "公交". Require the remainder to
        // look like a stop number so addresses and place names such as "Stop & Shop
        // 3rd Avenue" or "stop at 45th and University" stay address queries.
        if let remainder = strippingCue(from: text, cues: Self.stopCues) {
            if isMostlyStopNumber(remainder) {
                return stopNumberRequest(for: remainder)
            }
            return nil
        }

        if let remainder = strippingCue(from: text, cues: Self.routeCues) {
            if isCommandPath {
                guard !remainder.isEmpty, isLikelyRouteIdentifier(remainder) else {
                    return nil
                }
                return SearchRequest(query: remainder, type: .route)
            }
            return SearchRequest(query: remainder.isEmpty ? fallback : remainder, type: .route)
        }

        return nil
    }

    // Conversational command prefixes that may precede a vehicle, stop, or route cue.
    // Sorted longest-first so multi-word phrases ("take me to", "go to", "show me")
    // match ahead of single-word verbs.
    private static let commandPrefixes = longestFirst([
        "take me to", "search for", "look for", "look up", "show me", "go to",
        "take", "find", "show", "catch", "search", "get", "ride",                   // en
        "muéstrame", "muestrame", "encontrar", "encuentra", "mostrar", "muestra",
        "agarrar", "agarra", "buscar", "busca", "tomar", "toma", "voy a",
        "ir a", "ve a", "ir", "ver", "coger", "coge",                               // es
        "montre-moi", "afficher", "affiche", "attraper", "attrape", "chercher",
        "cherche", "trouver", "trouve", "prendre", "prends", "montrer", "montre",
        "aller à", "aller a", "va à", "va a", "aller", "voir",                      // fr
        "mostrami", "prendere", "prendi", "trovare", "trova", "cercare", "cerca",
        "mostrare", "mostra", "andare a", "andare", "vedere", "vedi", "vai a",
        "vai",                                                                      // it
        "wsiądź w", "wsiadz w", "wyświetl", "wyswietl", "wyszukaj", "jedź do",
        "jedz do", "idź do", "idz do", "pojedź", "pojedz", "znajdź", "znajdz",
        "szukaj", "pokaż", "pokaz", "jedź", "jedz", "złap", "zlap",                 // pl
        "encontrar", "encontra", "encontre", "procurar", "procura", "procure",
        "mostrar", "mostra", "mostre", "ir para", "vai para", "buscar", "busca",
        "busque", "pegar", "pega", "pegue", "tomar", "tome", "ir ao", "ir à",
        "ir", "ver",                                                                // pt-BR
        "перейти к", "поехать на", "сесть на", "ехать на", "показать", "поймать",
        "пойти к", "идти к", "покажи", "поймай", "искать", "найти", "найди",
        "поиск",                                                                    // ru
        "tìm kiếm", "hiển thị", "tìm", "xem", "bắt", "đi", "đến", "tới",            // vi
        "اعثر على", "ابحث عن", "اذهب إلى", "اذهب الى", "استقل", "اركب", "ابحث",
        "اعرض", "أظهر", "اظهر", "أرني", "ارني", "اذهب", "الحق", "خذ", "جد",         // ar
        "pumunta sa", "maghanap ng", "sumakay sa", "sumakay ng", "punta sa",
        "maghanap", "sumakay", "hanapin", "ipakita", "tingnan", "habulin",
        "sakay",                                                                    // fil
        "搭乘", "乘坐", "坐上", "查找", "搜索", "查看", "显示", "前往",
        "坐", "乘", "找", "看", "去", "赶",                                         // zh-Hans
        "尋找", "搜尋", "顯示", "搭", "趕"                                           // zh-Hant (rest shared with zh-Hans)
    ])

    // Korean puts conversational verbs at the end ("버스 8 타기", "정류장 1020 보기").
    private static let commandSuffixes = longestFirst([
        "찾아줘", "보여줘", "타기", "찾기", "찾아", "검색", "보기", "보여", "가기",
        "이동", "타"                                                                // ko
    ])

    // Optional articles / prepositions between a command prefix and a cue
    // (e.g., "take the bus 8", "aller à l'arrêt 1020", "hanapin ang ruta 44").
    // Stripped only after a command prefix so route names like "A Line" are unaffected.
    private static let connectors = longestFirst([
        "the", "an", "to", "for", "a",                  // en
        "los", "las", "una", "el", "la", "al", "un",
        "de",                                           // es
        "les", "le", "au", "du", "l", "à",              // fr
        "alla", "allo", "gli", "il", "lo", "i",         // it
        "ten", "tę", "te", "na", "do", "w",             // pl
        "para", "uma", "os", "as", "um", "ao", "no",
        "o",                                            // pt-BR
        "к", "в",                                       // ru
        "chuyến", "các", "đến", "tới",                  // vi
        "إلى", "الى", "على", "عن", "في",                // ar
        "ang", "ng", "sa"                               // fil
    ])

    // A few cues per language the app ships. Matching is first-prefix-wins, so
    // the lists are sorted longest-first: "tuyến xe buýt 7" must strip the whole
    // phrase, not just "tuyến", and "línea" must not lose to a shorter cue.
    private static let stopCues = longestFirst([
        "transit stop", "stop number", "bus stop", "stop",              // en
        "parada de autobús", "parada de autobus", "parada",             // es
        "arrêt de bus", "arret de bus", "arrêt", "arret",               // fr
        "fermata autobus", "fermata",                                   // it
        "przystanek autobusowy", "przystanek", "przystanku",            // pl
        "parada de ônibus", "parada de onibus",
        "ponto de ônibus", "ponto de onibus", "ponto",                  // pt-BR ("parada" above)
        "остановка автобуса", "остановка", "остановку", "остановки",    // ru
        "trạm xe buýt", "điểm dừng", "trạm dừng", "trạm", "bến",        // vi
        "موقف الحافلات", "موقف حافلة", "الموقف", "موقف",
        "المحطة", "محطة",                                               // ar
        "hintuan ng bus", "hintuan", "hintoan",                         // fil
        "버스 정류장", "정류장", "정거장",                                  // ko
        "公交车站", "公交站", "车站", "站点", "站台",                      // zh-Hans
        "公車站牌", "公車站", "公交車站", "車站", "站牌", "站點"            // zh-Hant
    ])

    private static let routeCues = longestFirst([
        "route", "bus", "line",                                 // en (also fr/it/fil "bus")
        "ruta", "línea", "linea", "autobús", "autobus",
        "camión", "camion",                                     // es
        "ligne",                                                // fr
        "autobus",                                              // it ("linea" above)
        "linia", "linię", "linie", "autobusem",                 // pl
        "linha", "rota", "ônibus", "onibus",                    // pt-BR
        "маршрут", "линия", "линию", "автобус", "автобусе",     // ru
        "tuyến xe buýt", "tuyến", "xe buýt",                    // vi
        "الحافلة", "حافلة", "الخط", "خط", "المسار", "مسار",
        "الباص", "باص",                                         // ar
        "linya",                                                // fil ("ruta", "bus" above)
        "노선", "버스",                                          // ko
        "公交线路", "公交车", "线路", "路线", "公交", "巴士",        // zh-Hans
        "公車路線", "公交路線", "路線", "線路", "公車"              // zh-Hant
    ])

    private static let vehicleCues = longestFirst([
        "vehicle",
        "vehículo", "vehiculo",
        "véhicule", "vehicule",
        "veicolo",
        "pojazd", "pojazdu",
        "veículo", "veiculo",
        "транспорт",
        "phương tiện",
        "المركبة", "مركبة",
        "sasakyan",
        "车辆", "車輛", "차량"
    ])

    private static func longestFirst(_ cues: [String]) -> [String] {
        // Dedupe (es and it share "autobus") and keep the order stable for ties.
        var seen = Set<String>()
        return cues.filter { seen.insert($0).inserted }
            .enumerated()
            .sorted { ($0.element.count, $1.offset) > ($1.element.count, $0.offset) }
            .map(\.element)
    }

    /// Cue match is case-insensitive; the returned remainder keeps the original
    /// casing (so "Route Rapid Ride D" searches `Rapid Ride D`, not lowercased).
    private static func strippingCue(
        from original: String,
        cues: [String],
        allowIdeographicBoundary: Bool = false
    ) -> String? {
        let lowercased = original.lowercased()
        for cue in cues {
            guard lowercased.hasPrefix(cue) else { continue }
            if lowercased.count == cue.count {
                return ""
            }
            let boundaryIndex = lowercased.index(lowercased.startIndex, offsetBy: cue.count)
            let boundary = lowercased[boundaryIndex]
            let isIdeographicTransition = allowIdeographicBoundary
                && (cue.unicodeScalars.last?.properties.isIdeographic == true)
                && (boundary.unicodeScalars.first?.properties.isIdeographic == true)
            // Avoid matching "business" as "bus".
            guard isIdeographicTransition || boundary.isWhitespace || boundary.isPunctuation || boundary.isNumber else {
                continue
            }
            let remainder = original.dropFirst(cue.count)
                .drop(while: { $0.isWhitespace || $0.isPunctuation })
            return String(remainder).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func strippingSuffix(from original: String, suffixes: [String]) -> String? {
        let lowercased = original.lowercased()
        for suffix in suffixes {
            guard lowercased.hasSuffix(suffix) else { continue }
            if lowercased.count == suffix.count {
                return ""
            }
            let boundaryIndex = lowercased.index(lowercased.endIndex, offsetBy: -suffix.count)
            let boundary = lowercased[lowercased.index(before: boundaryIndex)]
            guard boundary.isWhitespace || boundary.isPunctuation else {
                continue
            }
            let prefix = original.dropLast(suffix.count)
            var trimmedEnd = prefix.endIndex
            while trimmedEnd > prefix.startIndex {
                let prev = prefix.index(before: trimmedEnd)
                if prefix[prev].isWhitespace || prefix[prev].isPunctuation {
                    trimmedEnd = prev
                } else {
                    break
                }
            }
            return String(prefix[..<trimmedEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static let routeNameQualifiers: Set<String> = [
        "rapid", "ride", "line", "express", "link", "local", "shuttle", "loop", "swift"
    ]

    private static func isRouteToken(_ token: String) -> Bool {
        if token.allSatisfy(\.isNumber) {
            return true
        }
        if token.count == 1, token.first?.isLetter == true {
            return true
        }
        return token.count <= 6
            && token.contains(where: \.isNumber)
            && token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    private static func isLikelyRouteIdentifier(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.count == 1 {
            return isRouteToken(tokens[0])
        }

        guard tokens.count <= 3 else { return false }
        return tokens.contains(where: isRouteToken)
            && tokens.allSatisfy { isRouteToken($0) || Self.routeNameQualifiers.contains($0.lowercased()) }
    }

    private static func isLikelyVehicleIdentifier(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if isMostlyStopNumber(trimmed) {
            return true
        }

        // Single short alphanumeric token with at least one digit (e.g., "7", "KCM_7001", "EV-04").
        guard !trimmed.contains(where: \.isWhitespace) else { return false }
        return trimmed.count <= 16
            && trimmed.contains(where: \.isNumber)
            && trimmed.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func stopNumberRequest(for text: String) -> SearchRequest {
        // Speech can separate individually dictated digits with spaces. Only
        // join that pattern so agency prefixes and grouped codes keep their form.
        let parts = text.split(whereSeparator: \.isWhitespace)
        let digitsWereDictatedSeparately = parts.count > 1 && parts.allSatisfy { part in
            part.count == 1 && part.first?.isNumber == true
        }
        return SearchRequest(query: digitsWereDictatedSeparately ? parts.joined() : text, type: .stopNumber)
    }

    private static func isMostlyStopNumber(_ text: String) -> Bool {
        let compact = text.filter { !$0.isWhitespace }
        guard !compact.isEmpty else { return false }
        let digits = compact.filter(\.isNumber)
        guard digits.count >= 2 else { return false }
        let significant = compact.filter { $0.isNumber || $0 == "_" || $0 == "-" }
        return Double(significant.count) / Double(compact.count) >= 0.7
    }
}
