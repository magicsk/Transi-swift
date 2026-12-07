import Foundation

struct CheckCase {
    let label: String
    let from: String
    let to: String
    let iso: String
    let mode: ArrivalDeparture
    let minJourneys: Int
    let maxMs: Int
    let requiredLines: Set<String>
    let minUniqueLineSignatures: Int
    let requiredActiveFeed: String?
    let maxDepartureSpanSeconds: Int?

    init(
        label: String,
        from: String,
        to: String,
        iso: String,
        mode: ArrivalDeparture,
        minJourneys: Int,
        maxMs: Int,
        requiredLines: Set<String>,
        minUniqueLineSignatures: Int = 0,
        requiredActiveFeed: String? = nil,
        maxDepartureSpanSeconds: Int? = nil
    ) {
        self.label = label
        self.from = from
        self.to = to
        self.iso = iso
        self.mode = mode
        self.minJourneys = minJourneys
        self.maxMs = maxMs
        self.requiredLines = requiredLines
        self.minUniqueLineSignatures = minUniqueLineSignatures
        self.requiredActiveFeed = requiredActiveFeed
        self.maxDepartureSpanSeconds = maxDepartureSpanSeconds
    }
}

let cases: [CheckCase] = [
    CheckCase(label: "short_city", from: "Hronská", to: "Most SNP", iso: "2026-12-04T08:00:00+01:00", mode: .departure, minJourneys: 5, maxMs: 5000, requiredLines: ["70"], minUniqueLineSignatures: 2),
    CheckCase(label: "medium_city", from: "Zlaté piesky", to: "Hlavná stanica", iso: "2026-12-04T08:00:00+01:00", mode: .departure, minJourneys: 4, maxMs: 5000, requiredLines: ["61"]),
    CheckCase(label: "train_station_pair", from: "Hlavná stanica", to: "Stn. Petržalka", iso: "2026-12-04T08:00:00+01:00", mode: .departure, minJourneys: 5, maxMs: 5000, requiredLines: ["93"]),
    CheckCase(label: "regional_bus", from: "Autobusová stanica", to: "Rovinka, Obecný úrad", iso: "2026-12-04T08:00:00+01:00", mode: .departure, minJourneys: 5, maxMs: 5000, requiredLines: ["725", "727", "737"], requiredActiveFeed: "regional"),
    // The hour from 08:00 has three Pareto connections (S60>540, 61>3>S50, R50); the previous router found three too.
    CheckCase(label: "regional_train", from: "Hlavná stanica", to: "Pezinok, Žel. stanica", iso: "2026-12-04T08:00:00+01:00", mode: .departure, minJourneys: 3, maxMs: 5000, requiredLines: ["R50", "S50"]),
    CheckCase(label: "long_suburban", from: "Most SNP", to: "Senec, Žel. stanica", iso: "2026-12-04T08:00:00+01:00", mode: .departure, minJourneys: 4, maxMs: 5000, requiredLines: ["S60", "620"]),
    // N70 and N72 both leave Hronská A at 00:02 and reach Hodžovo nám. B at 00:20, so either is the same journey.
    CheckCase(label: "late_short", from: "Hronská", to: "Most SNP", iso: "2026-12-04T23:30:00+01:00", mode: .departure, minJourneys: 2, maxMs: 5000, requiredLines: ["N70", "N72"]),
    CheckCase(label: "arrival_city", from: "Hronská", to: "Most SNP", iso: "2026-12-04T08:40:00+01:00", mode: .arrival, minJourneys: 3, maxMs: 5000, requiredLines: ["70"]),
    CheckCase(label: "overnight_departure", from: "Hronská", to: "Most SNP", iso: "2026-12-05T00:30:00+01:00", mode: .departure, minJourneys: 1, maxMs: 5000, requiredLines: ["N33", "N70", "N72"]),
    CheckCase(label: "overnight_arrival", from: "Hronská", to: "Most SNP", iso: "2026-12-05T00:45:00+01:00", mode: .arrival, minJourneys: 1, maxMs: 5000, requiredLines: ["N70", "N72"]),
    CheckCase(label: "early_morning_departure", from: "Hronská", to: "Most SNP", iso: "2026-12-05T04:59:00+01:00", mode: .departure, minJourneys: 1, maxMs: 5000, requiredLines: ["72"]),
    // Journeys may end with a walk even where the destination has service (a ride to Zochova and the
    // walk up can arrive before the next direct bus), so these only require the direct lines.
    CheckCase(label: "hill_destination_direct", from: "Hodžovo nám.", to: "Hrad", iso: "2026-12-04T08:00:00+01:00", mode: .departure, minJourneys: 2, maxMs: 5000, requiredLines: ["47"]),
    CheckCase(label: "hill_destination_hub", from: "Hlavná stanica", to: "Hrad", iso: "2026-12-04T08:00:00+01:00", mode: .departure, minJourneys: 3, maxMs: 5000, requiredLines: ["44"]),
    CheckCase(label: "brodna_krce_afternoon", from: "Brodná", to: "Krče", iso: "2026-12-07T15:00:00+01:00", mode: .departure, minJourneys: 6, maxMs: 5000, requiredLines: ["219", "250"], maxDepartureSpanSeconds: 2 * 60 * 60),
    // Tram 4 goes there directly; 93>61>96>65 once saved a minute over it.
    CheckCase(label: "needless_transfers", from: "Hodžovo nám.", to: "Zlaté piesky", iso: "2026-12-07T08:00:00+01:00", mode: .departure, minJourneys: 5, maxMs: 5000, requiredLines: ["4"]),
    CheckCase(label: "hronska_zochova", from: "Hronská", to: "Zochova", iso: "2026-12-04T08:00:00+01:00", mode: .departure, minJourneys: 3, maxMs: 5000, requiredLines: ["72"]),
]

@main
enum OfflineRoutingCheck {
    static func main() {
        let selected = Set(CommandLine.arguments.dropFirst())
        let knownLabels = Set(cases.map(\.label))
        let unknownLabels = selected.subtracting(knownLabels)

        if !unknownLabels.isEmpty {
            for label in unknownLabels.sorted() {
                fputs("FAIL: unknown case label \(label)\n", stderr)
            }
            exit(1)
        }

        let basePath = ProcessInfo.processInfo.environment["TRANSI_BASE_DB"] ?? "/Users/magic_sk/Developer/js/api/public/timetable/base.db"
        let schedulePath = ProcessInfo.processInfo.environment["TRANSI_SCHEDULE_DB"] ?? "/Users/magic_sk/Developer/js/api/public/timetable/schedule.db"

        let stopsPath = ProcessInfo.processInfo.environment["TRANSI_STOPS_JSON"] ?? "/Users/magic_sk/Developer/js/api/data/stops.json"

        guard let baseDb = SQLiteDatabase(path: basePath), let scheduleDb = SQLiteDatabase(path: schedulePath) else {
            fatalError("Failed to open timetable databases")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let stopsData = FileManager.default.contents(atPath: stopsPath),
              let imhdStops = try? decoder.decode([Stop].self, from: stopsData) else {
            fatalError("Failed to read imhd stops from \(stopsPath)")
        }
        let imhdStopIdsByName = Dictionary(imhdStops.compactMap { stop in stop.name.map { ($0, stop.id) } }) { first, _ in first }
        let escapedBasePath = basePath.replacingOccurrences(of: "'", with: "''")
        scheduleDb.execute("ATTACH DATABASE '\(escapedBasePath)' AS base")

        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime]
        var failures = [String]()
        let environment = ProcessInfo.processInfo.environment
        let overrideIso = environment["TRANSI_CHECK_ISO"]
        let maxTransfers = Int(environment["TRANSI_MAX_TRANSFERS"] ?? "") ?? 3
        let maxWalkDuration = Int(environment["TRANSI_MAX_WALK_DURATION"] ?? "") ?? 15
        let skipFixedExpectations = environment["TRANSI_SKIP_EXPECTATIONS"] == "1"

        guard let contextDate = parser.date(from: overrideIso ?? "2026-12-04T08:00:00+01:00") else {
            fputs("FAIL: invalid TRANSI_CHECK_ISO \(overrideIso ?? "")\n", stderr)
            exit(1)
        }
        let context = OfflineRoutingContext.build(scheduleDb: scheduleDb, baseDb: baseDb, date: contextDate, maxWalkDuration: maxWalkDuration)
        if context.trips.isEmpty {
            failures.append("context: expected active trips")
        }
        if context.stops.isEmpty {
            failures.append("context: expected stops")
        }
        if context.routes.isEmpty {
            failures.append("context: expected routes")
        }
        if context.footpaths.allSatisfy(\.isEmpty) {
            failures.append("context: expected footpaths")
        }
        // The calendar's weekday columns, Monday 2 to Sunday 8 March 2026.
        for (offset, column) in ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"].enumerated() {
            let day = parser.date(from: "2026-03-0\(2 + offset)T12:00:00+01:00")!
            if OfflineRoutingContext.dayOfWeekColumn(for: day) != column {
                failures.append("context: 2026-03-0\(2 + offset) is not a \(column)")
            }
        }

        let checkCases = selected.isEmpty ? cases : cases.filter { selected.contains($0.label) }

        let resolver = OfflineStopResolver(baseDb: baseDb)
        let hlavna = resolver.resolveStops(named: "Hlavná stanica")
        let petrzalka = resolver.resolveStops(named: "Stn. Petržalka")
        let pezinok = resolver.resolveStops(named: "Pezinok, Žel. stanica")
        let resolverChecks: [(String, [OfflineStop], String)] = [
            ("Hlavná stanica", hlavna, "Bratislava hl.st."),
            ("Stn. Petržalka", petrzalka, "Bratislava-Petržalka"),
            ("Pezinok, Žel. stanica", pezinok, "Pezinok"),
        ]
        for (label, stops, expectedName) in resolverChecks where !stops.contains(where: { $0.name == expectedName }) {
            failures.append("\(label): missing alias candidate \(expectedName)")
        }

        for check in checkCases {
            guard let date = parser.date(from: overrideIso ?? check.iso) else {
                failures.append("\(check.label): invalid date")
                continue
            }

            let engine = OfflineRoutingEngine(scheduleDb: scheduleDb, baseDb: baseDb)
            let start = Date()
            let journeys: [Journey] = engine.planTrip(
                from: .stop(name: check.from),
                to: .stop(name: check.to),
                date: date,
                arrivalDeparture: check.mode,
                maxTransfers: maxTransfers,
                maxWalkDuration: maxWalkDuration,
                imhdStops: imhdStops
            ) ?? []
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
            let allLines = Set(journeys.flatMap { ($0.parts ?? []).compactMap(\.routeShortName) })
            let firstDeparture = journeys.compactMap { $0.parts?.first?.startDeparture }.min()
            let lastArrival = journeys.compactMap { $0.parts?.last?.endArrival }.max()
            let unavailableFeed = check.requiredActiveFeed.flatMap { feed in
                activeServiceIds(feed: feed, on: date, scheduleDb: scheduleDb).isEmpty ? feed : nil
            }

            print("\(check.label): count=\(journeys.count) elapsedMs=\(elapsedMs) lines=\(Array(allLines).sorted()) \(legStopsSummary(journeys))")
            if ProcessInfo.processInfo.environment["TRANSI_ROUTING_DEBUG"] == "1" {
                printJourneys(journeys)
            }

            if elapsedMs > check.maxMs {
                fputs("WARN: \(check.label): elapsed \(elapsedMs)ms > \(check.maxMs)ms budget\n", stderr)
            }
            if let unavailableFeed, !skipFixedExpectations {
                print("\(check.label): skipped unavailable feed=\(unavailableFeed) date=\(gtfsDateString(for: date))")
                continue
            }
            if !skipFixedExpectations, journeys.count < check.minJourneys {
                failures.append("\(check.label): count \(journeys.count) < \(check.minJourneys)")
            }
            if !skipFixedExpectations, check.requiredLines.isDisjoint(with: allLines) {
                failures.append("\(check.label): missing required lines \(Array(check.requiredLines).sorted())")
            }
            let signatures = journeys.map { journey in
                (journey.parts ?? [])
                    .filter { $0.routeType != 64 }
                    .compactMap(\.routeShortName)
                    .joined(separator: ">")
            }
            let uniqueSignatures = Set(signatures)
            if !skipFixedExpectations, check.minUniqueLineSignatures > 0 && uniqueSignatures.count < check.minUniqueLineSignatures {
                failures.append("\(check.label): unique line signatures \(uniqueSignatures.count) < \(check.minUniqueLineSignatures)")
            }
            for failure in legStopsFailures(in: journeys, imhdStopIdsByName: imhdStopIdsByName) {
                failures.append("\(check.label): \(failure)")
            }
            if let repeatedLineSignature = repeatedTransitLineSignature(in: journeys) {
                failures.append("\(check.label): repeated transit line \(repeatedLineSignature)")
            }
            if let dominatedSignature = dominatedJourneySignature(in: journeys, mode: check.mode) {
                failures.append("\(check.label): dominated journey \(dominatedSignature)")
            }
            if let needlessTransferSignature = needlessTransferSignature(in: journeys) {
                failures.append("\(check.label): needless transfers \(needlessTransferSignature)")
            }
            if journeys.contains(where: { $0.transferBuffers().values.contains { $0.minutes < 1 } }) {
                failures.append("\(check.label): a change without a minute to spare")
            }
            if let extremeDurationSignature = extremeDurationJourneySignature(in: journeys) {
                failures.append("\(check.label): extreme duration detour \(extremeDurationSignature)")
            }
            if check.mode == .departure, let outOfOrderSignature = outOfOrderDepartureSignature(in: journeys) {
                failures.append("\(check.label): departures not sorted by start time \(outOfOrderSignature)")
            }
            if let maxDepartureSpanSeconds = check.maxDepartureSpanSeconds,
               let departureSpan = departureSpanSeconds(in: journeys),
               departureSpan > maxDepartureSpanSeconds {
                failures.append("\(check.label): departure span \(departureSpan)s > \(maxDepartureSpanSeconds)s")
            }
            if check.mode == .departure, let firstDeparture, firstDeparture < date {
                failures.append("\(check.label): first departure \(firstDeparture) is before requested \(date)")
            }
            if check.mode == .arrival, let lastArrival, lastArrival > date {
                failures.append("\(check.label): last arrival \(lastArrival) is after requested \(date)")
            }
        }

        // Loading more arrive-by results continues after the list's last arrival, widening forward where service
        // is sparse; it never returns the journeys arriving by the bound, which the list already shows.
        if selected.isEmpty,
           let bound = parser.date(from: "2026-12-06T11:00:00+01:00"),
           !activeServiceIds(feed: "regional", on: bound, scheduleDb: scheduleDb).isEmpty {
            let page = OfflineRoutingEngine(scheduleDb: scheduleDb, baseDb: baseDb).planTrip(
                from: .stop(name: "Hlavná stanica"),
                to: .stop(name: "Bílkove Humence, Kostol"),
                date: bound,
                arrivalDeparture: .arrival,
                maxTransfers: maxTransfers,
                maxWalkDuration: maxWalkDuration,
                imhdStops: imhdStops,
                arrivingAfter: bound
            ) ?? []
            let arrivals = page.compactMap { $0.parts?.last?.endArrival }
            print("arrive_by_next_page: count=\(page.count)")
            if arrivals.isEmpty || arrivals.contains(where: { $0 <= bound }) {
                failures.append("arrive_by_next_page: expected journeys arriving after \(bound), got \(arrivals)")
            }
        }

        // A point, like the rider's location or a place: journeys walk from or to it, from or to every stop in
        // reach, and a destination that close is also walked to.
        if selected.isEmpty, let hronska = resolver.resolveStops(named: "Hronská").first {
            let engine = OfflineRoutingEngine(scheduleDb: scheduleDb, baseDb: baseDb)
            // About 170 m north of Hronská.
            let gps = StopGps(lon: hronska.lon, lat: hronska.lat + 0.0015)
            let here = OfflineTripEnd.point(name: "Current location", gps: gps)
            func plan(
                _ from: OfflineTripEnd, _ to: OfflineTripEnd, _ mode: ArrivalDeparture, continuing: Bool = false,
                maxWalk: Int = maxWalkDuration
            ) -> [Journey]? {
                engine.planTrip(
                    from: from, to: to, date: contextDate, arrivalDeparture: mode, maxTransfers: maxTransfers,
                    maxWalkDuration: maxWalk, imhdStops: imhdStops, continuing: continuing
                )
            }
            let fromPoint = plan(here, .stop(name: "Most SNP"), .departure) ?? []
            print("point_departure: count=\(fromPoint.count) lines=\(Set(fromPoint.flatMap { ($0.parts ?? []).compactMap(\.routeShortName) }).sorted())")
            if fromPoint.isEmpty || !fromPoint.allSatisfy({ journey in
                let first = journey.parts?.first
                return first?.routeType == 64 && first?.startStopName == "Current location" && first?.startStopGps == gps
                    && first?.startStopCode == nil && first.map { $0.endArrival.timeIntervalSince($0.startDeparture) >= 60 } == true
            }) {
                failures.append("point_departure: every journey must start with the walk from the point")
            }
            if fromPoint.contains(where: { $0.parts!.first!.startDeparture < contextDate }) {
                failures.append("point_departure: a journey leaves the point before \(contextDate)")
            }
            let toPoint = plan(.stop(name: "Most SNP"), .point(name: "Home", gps: gps), .arrival) ?? []
            print("point_arrival: count=\(toPoint.count)")
            if toPoint.isEmpty || !toPoint.allSatisfy({
                $0.parts?.last?.routeType == 64 && $0.parts?.last?.endStopName == "Home"
                    && $0.parts?.last?.endStopGps == gps && $0.parts!.last!.endArrival <= contextDate
            }) {
                failures.append("point_arrival: every journey must end with the walk to the point by \(contextDate)")
            }
            let walkable = plan(here, .stop(name: "Hronská"), .departure) ?? []
            let walkOnly = walkable.filter { $0.parts?.count == 1 && $0.parts?.first?.routeType == 64 }
            print("point_walk: count=\(walkable.count) walkOnly=\(walkOnly.count)")
            if walkOnly.count != 1 || walkOnly.first?.parts?.first?.startDeparture != contextDate
                || walkOnly.first?.parts?.first?.endStopName.map({ $0.contains("Hronská") }) != true {
                failures.append("point_walk: expected the whole way on foot, leaving now")
            }
            if (plan(here, .stop(name: "Hronská"), .departure, continuing: true) ?? [])
                .contains(where: { $0.parts?.count == 1 && $0.parts?.first?.routeType == 64 }) {
                failures.append("point_walk: a later page walks the whole way again")
            }
            // In a field in Austria, nowhere near a stop, or with no walking at all: the app asks another planner, as
            // it does when our server can't plan the trip.
            if let nowhere = plan(.point(name: "Field", gps: StopGps(lon: 16.70, lat: 48.30)), .stop(name: "Most SNP"), .departure) {
                failures.append("point_unreachable: expected no plan, got \(nowhere.count) journeys")
            }
            if let noWalk = plan(here, .stop(name: "Most SNP"), .departure, maxWalk: 0) {
                failures.append("point_no_walk: expected no plan, got \(noWalk.count) journeys")
            }
            if let unknown = plan(.stop(name: "No such stop anywhere"), .stop(name: "Most SNP"), .departure) {
                failures.append("unknown_stop: expected no plan, got \(unknown.count) journeys")
            }

            // From a named stop to a place within a long walk of it: the stop's own footpaths as long as the whole walk
            // can't beat it either, so they are left out too.
            let pristavna = Date()
            let toPlace = plan(
                .stop(name: "Prístavná"), .point(name: "Place", gps: StopGps(lon: 17.13711, lat: 48.13999)), .arrival,
                maxWalk: 60
            )
            let pristavnaMs = Int(Date().timeIntervalSince(pristavna) * 1000)
            print("stop_to_place_arrival_60: count=\(toPlace?.count ?? -1) elapsedMs=\(pristavnaMs)")
            if toPlace?.contains(where: { $0.parts?.count == 1 && $0.parts?.first?.routeType == 64 }) != true {
                failures.append("stop_to_place_arrival_60: expected the whole way on foot among the journeys")
            }
            if pristavnaMs > 1000 {
                fputs("WARN: stop_to_place_arrival_60: elapsed \(pristavnaMs)ms > 1000ms budget\n", stderr)
            }

            // Two points 300 m apart, north of Hronská, with a long walk limit: no ride beats the walk, so the search
            // must not widen to hours of departures from the hundreds of stops in reach. The walk is all there is.
            let neighbor = OfflineTripEnd.point(name: "Neighbor", gps: StopGps(lon: gps.lon, lat: gps.lat + 0.0027))
            for (mode, walkMinutes) in [(ArrivalDeparture.departure, 30), (.departure, 60), (.arrival, 60)] {
                let start = Date()
                let pair = engine.planTrip(
                    from: here, to: neighbor, date: contextDate, arrivalDeparture: mode, maxTransfers: maxTransfers,
                    maxWalkDuration: walkMinutes, imhdStops: imhdStops
                ) ?? []
                let later = engine.planTrip(
                    from: here, to: neighbor, date: contextDate, arrivalDeparture: mode, maxTransfers: maxTransfers,
                    maxWalkDuration: walkMinutes, imhdStops: imhdStops, continuing: true
                ) ?? []
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                print("point_pair_\(mode)_\(walkMinutes): count=\(pair.count) later=\(later.count) elapsedMs=\(elapsedMs)")
                if pair.count != 1 || pair.first?.parts?.count != 1 || pair.first?.parts?.first?.routeType != 64 {
                    failures.append("point_pair_\(mode)_\(walkMinutes): expected only the whole walk, got \(pair.count)")
                }
                if !later.isEmpty {
                    failures.append("point_pair_\(mode)_\(walkMinutes): a later page found \(later.count) journeys")
                }
                if elapsedMs > 1000 {
                    fputs("WARN: point_pair_\(mode)_\(walkMinutes): elapsed \(elapsedMs)ms > 1000ms budget\n", stderr)
                }
            }
        }

        if !failures.isEmpty {
            for failure in failures {
                fputs("FAIL: \(failure)\n", stderr)
            }
            exit(1)
        }
    }

    private static func activeServiceIds(feed: String, on date: Date, scheduleDb: SQLiteDatabase) -> Set<String> {
        let dateString = gtfsDateString(for: date)
        let dayColumn = dayOfWeekColumn(for: date)
        let calendarRows = scheduleDb.query("""
            SELECT service_id FROM calendar
            WHERE feed = ? AND start_date <= ? AND end_date >= ? AND \(dayColumn) = 1
        """, params: [feed, dateString, dateString])
        var ids = Set(calendarRows.compactMap { $0["service_id"] as? String })
        let exceptionRows = scheduleDb.query(
            "SELECT service_id, exception_type FROM calendar_dates WHERE feed = ? AND date = ?",
            params: [feed, dateString]
        )
        for row in exceptionRows {
            guard let serviceId = row["service_id"] as? String,
                  let type = row["exception_type"] as? Int else { continue }
            if type == 1 { ids.insert(serviceId) }
            if type == 2 { ids.remove(serviceId) }
        }
        return ids
    }

    private static func dayOfWeekColumn(for date: Date) -> String {
        switch bratislavaCalendar.component(.weekday, from: date) {
        case 1: return "sunday"
        case 2: return "monday"
        case 3: return "tuesday"
        case 4: return "wednesday"
        case 5: return "thursday"
        case 6: return "friday"
        case 7: return "saturday"
        default: return "monday"
        }
    }

    private static func gtfsDateString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = bratislavaCalendar
        formatter.timeZone = bratislavaTimeZone
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }

    private static var bratislavaCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = bratislavaTimeZone
        return calendar
    }

    private static var bratislavaTimeZone: TimeZone {
        TimeZone(identifier: "Europe/Bratislava")!
    }

    private static func printJourneys(_ journeys: [Journey]) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.timeZone = bratislavaTimeZone
        for (index, journey) in journeys.enumerated() {
            let parts = journey.parts ?? []
            let signature = parts.map { part -> String in
                let line = part.routeShortName ?? "walk"
                let start = part.startStopName ?? "?"
                let end = part.endStopName ?? "?"
                return "\(line):\(start)->\(end)"
            }.joined(separator: " | ")
            let start = parts.first.map { formatter.string(from: $0.startDeparture) } ?? "?"
            let end = parts.last.map { formatter.string(from: $0.endArrival) } ?? "?"
            print("  [\(index + 1)] \(start)-\(end) \(signature)")
            for part in parts where part.routeType != 64 {
                let stops = (part.stops ?? []).map { stop in
                    "\(formatter.string(from: stop.time)) \(stop.name) \(stop.platform ?? "-") z\(stop.zone ?? "-") #\(stop.stopId.map(String.init) ?? "-")\(stop.isRequestStop ? " x" : "")"
                }
                print("      \(part.routeShortName ?? "?") lowFloor=\(part.lowFloor.map(String.init) ?? "-"): \(stops.joined(separator: ", "))")
            }
        }
    }

    /// Every transit leg lists its stops from boarding to alighting, timed like the leg; city stops
    /// carry platforms and zones; stops named like an imhd stop carry its id. Every part has end coordinates.
    private static func legStopsFailures(in journeys: [Journey], imhdStopIdsByName: [String: Int]) -> [String] {
        var failures = [String]()
        for part in journeys.flatMap({ $0.parts ?? [] }) {
            let leg = "\(part.routeShortName ?? "walk"):\(part.startStopName ?? "?")->\(part.endStopName ?? "?")"
            if part.startStopGps == nil || part.endStopGps == nil {
                failures.append("\(leg) has no start or end coordinates")
            }
            if part.routeType == 64 { continue }
            guard let stops = part.stops, stops.count >= 2, let first = stops.first, let last = stops.last else {
                failures.append("\(leg) has no stops")
                continue
            }
            if first.name != part.startStopName || first.platform != part.startStopCode
                || first.gps != part.startStopGps || first.time != part.startDeparture {
                failures.append("\(leg) stops do not start at the boarding stop and time")
            }
            if last.name != part.endStopName || last.platform != part.endStopCode
                || last.gps != part.endStopGps || last.time != part.endArrival {
                failures.append("\(leg) stops do not end at the alighting stop and time")
            }
            if zip(stops, stops.dropFirst()).contains(where: { $0.time > $1.time }) {
                failures.append("\(leg) stop times decrease")
            }
            if stops.contains(where: { $0.gps == nil }) {
                failures.append("\(leg) has a stop without coordinates")
            }
            // Only city stops have platform letters, and city trips stay on city stops.
            if part.startStopCode != nil, stops.contains(where: { $0.platform == nil || $0.zone == nil }) {
                failures.append("\(leg) has a city stop without platform or zone")
            }
            for stop in stops {
                let expected = imhdStopIdsByName[stop.name]
                    ?? imhdStopIdsByName[stop.name.replacingOccurrences(of: "Bratislava, ", with: "")]
                if stop.stopId != expected {
                    failures.append("\(leg) stop \(stop.name) has imhd id \(stop.stopId.map(String.init) ?? "nil"), expected \(expected.map(String.init) ?? "nil")")
                }
            }
        }
        return failures
    }

    private static func legStopsSummary(_ journeys: [Journey]) -> String {
        let legs = journeys.flatMap { $0.parts ?? [] }.filter { $0.routeType != 64 }
        let stops = legs.flatMap { $0.stops ?? [] }
        return "legs=\(legs.count) stops=\(stops.count) imhdIds=\(stops.filter { $0.stopId != nil }.count) requestStops=\(stops.filter(\.isRequestStop).count) lowFloorKnown=\(legs.filter { $0.lowFloor != nil }.count)"
    }

    private static func repeatedTransitLineSignature(in journeys: [Journey]) -> String? {
        for journey in journeys {
            let lines = transitLines(journey)
            var seen = Set<String>()
            for line in lines {
                if seen.contains(line) {
                    return lines.joined(separator: ">")
                }
                seen.insert(line)
            }
        }
        return nil
    }

    private static func dominatedJourneySignature(in journeys: [Journey], mode: ArrivalDeparture) -> String? {
        let metrics = journeys.compactMap(JourneyMetrics.init)
        for candidate in metrics {
            if metrics.contains(where: { other in
                other.id != candidate.id && dominates(other, candidate, mode: mode)
            }) {
                return candidate.signature
            }
        }
        return nil
    }

    /// A journey another one with fewer transfers matches within 3 minutes at both ends and 3 minutes of walking.
    private static func needlessTransferSignature(in journeys: [Journey]) -> String? {
        let metrics = journeys.compactMap(JourneyMetrics.init)
        return metrics.first { journey in
            metrics.contains { other in
                other.transferCount < journey.transferCount
                    && other.startName == journey.startName && other.endName == journey.endName
                    && minutesBetween(other.departure, journey.departure) <= 3
                    && minutesBetween(journey.arrival, other.arrival) <= 3
                    && other.walkSeconds <= journey.walkSeconds + 180
            }
        }?.signature
    }

    private static func extremeDurationJourneySignature(in journeys: [Journey]) -> String? {
        let metrics = journeys.compactMap(JourneyMetrics.init)
        let durations = metrics.map(\.durationSeconds).filter { $0 > 0 }
        guard let bestDuration = durations.min() else { return nil }
        let limit = max(bestDuration + 30 * 60, bestDuration * 2)
        return metrics.first { $0.durationSeconds > limit }?.signature
    }

    private static func outOfOrderDepartureSignature(in journeys: [Journey]) -> String? {
        var previous: Date?
        for journey in journeys {
            guard let departure = journey.parts?.first?.startDeparture else { continue }
            if let previous, departure < previous {
                return JourneyMetrics(journey)?.signature ?? "unknown"
            }
            previous = departure
        }
        return nil
    }

    private static func departureSpanSeconds(in journeys: [Journey]) -> Int? {
        let departures = journeys.compactMap { $0.parts?.first?.startDeparture }
        guard let first = departures.min(), let last = departures.max() else { return nil }
        return Int(last.timeIntervalSince(first))
    }

    private static func dominates(_ lhs: JourneyMetrics, _ rhs: JourneyMetrics, mode: ArrivalDeparture) -> Bool {
        guard lhs.startName == rhs.startName, lhs.endName == rhs.endName else { return false }
        guard isPrefix(lhs.lines, of: rhs.lines) else { return false }
        let noWorseCore: Bool
        switch mode {
        case .departure:
            noWorseCore = lhs.departure >= rhs.departure && lhs.arrival <= rhs.arrival
        case .arrival:
            noWorseCore = lhs.departure >= rhs.departure && lhs.arrival <= rhs.arrival
        }
        guard noWorseCore,
              lhs.transferCount <= rhs.transferCount,
              lhs.walkSeconds <= rhs.walkSeconds else {
            return false
        }
        return lhs.departure > rhs.departure ||
            lhs.arrival < rhs.arrival ||
            lhs.transferCount < rhs.transferCount ||
            lhs.walkSeconds < rhs.walkSeconds
    }

    private static func isPrefix(_ prefix: [String], of lines: [String]) -> Bool {
        guard !prefix.isEmpty, prefix.count < lines.count else { return false }
        return Array(lines.prefix(prefix.count)) == prefix
    }

    private static func transitLines(_ journey: Journey) -> [String] {
        (journey.parts ?? [])
            .filter { $0.routeType != 64 }
            .compactMap(\.routeShortName)
    }

    private struct JourneyMetrics {
        let id: String
        let startName: String
        let endName: String
        let departure: Date
        let arrival: Date
        let transferCount: Int
        let walkSeconds: Int
        let durationSeconds: Int
        let lines: [String]
        let signature: String

        init?(_ journey: Journey) {
            guard let parts = journey.parts,
                  let first = parts.first,
                  let last = parts.last else {
                return nil
            }
            id = journey.id
            startName = first.startStopName ?? ""
            endName = last.endStopName ?? ""
            departure = first.startDeparture
            arrival = last.endArrival
            durationSeconds = max(0, Int(arrival.timeIntervalSince(departure)))
            let transitParts = parts.filter { $0.routeType != 64 }
            transferCount = max(0, transitParts.count - 1)
            lines = transitParts.compactMap(\.routeShortName)
            walkSeconds = parts
                .filter { $0.routeType == 64 }
                .reduce(0) { total, part in
                    total + max(0, Int(part.endArrival.timeIntervalSince(part.startDeparture)))
                }
            signature = lines.joined(separator: ">")
        }
    }
}
