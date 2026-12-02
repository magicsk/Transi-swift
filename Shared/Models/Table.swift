//
//  Table.swift
//  Transi
//
//  Created by magic_sk on 13/11/2022.
//

import Foundation

struct Connection: Codable, Identifiable, Hashable {
    var id: String
    var line: String
    var platform: Int
    var stopId: Int
    var busID: String
    var headsign: String
    var departureTimeCP: TimeInterval
    var departureTime: String
    var departureTimeRaw: TimeInterval
    var departureTimeRemaining: String
    var departureTimeRemainingShortened: String
    var delay: Int
    var delayText: String
    var type: String
    var currentStopId: Int
    var lastStopId: Int
    var lastStopName: String
    var stuck: Bool
    var expanded: Bool = false

    static let example = Connection(
        id: "1:099", line: "72", platform: 099, stopId: 82, busID: "1:2552", headsign: "Čiližská",
        departureTimeCP: TimeInterval(1_680_959_460_000), departureTime: "22:30",
        departureTimeRaw: TimeInterval(1_680_959_460_000), departureTimeRemaining: "now",
        departureTimeRemainingShortened: "now", delay: 23, delayText: "23 minutes delay",
        type: "online", currentStopId: 12, lastStopId: 12, lastStopName: "Cintorín Vrakuňa",
        stuck: false
    )
    static let example2 = Connection(
        id: "2:099", line: "71", platform: 099, stopId: 82, busID: "1:6722", headsign: "Hlavná stanica",
        departureTimeCP: TimeInterval(1_680_959_460_000), departureTime: "22:36",
        departureTimeRaw: TimeInterval(1_680_959_470_000), departureTimeRemaining: "2 min",
        departureTimeRemainingShortened: "2m", delay: 0, delayText: "on time", type: "online",
        currentStopId: 0, lastStopId: 0, lastStopName: "none", stuck: true
    )
    static let example3 = Connection(
        id: "3:099", line: "736", platform: 099, stopId: 82, busID: "1:2552",
        headsign: "Bratislava, Autobusová stanica", departureTimeCP: TimeInterval(1_680_959_460_000),
        departureTime: "22:40", departureTimeRaw: TimeInterval(1_680_959_480_000),
        departureTimeRemaining: "~17 min", departureTimeRemainingShortened: "17m", delay: 0,
        delayText: "offline", type: "offline", currentStopId: 0, lastStopId: 0, lastStopName: "none",
        stuck: true
    )
    static let empty = Connection(
        id: "-1:-1", line: "", platform: -1, stopId: -1, busID: "", headsign: "",
        departureTimeCP: TimeInterval(1_000_000_000_000_000), departureTime: "",
        departureTimeRaw: TimeInterval(1_000_000_000_000_000), departureTimeRemaining: "",
        departureTimeRemainingShortened: "", delay: -1, delayText: "", type: "", currentStopId: -1,
        lastStopId: -1, lastStopName: "", stuck: false
    )
}

struct LiveActivityConnectionReference: Hashable {
    let connectionId: String
    let line: String
    let departureTimeCP: TimeInterval
    let stopId: Int
    let platform: Int

    init(connection: Connection) {
        self.connectionId = connection.id
        self.line = connection.line
        self.departureTimeCP = connection.departureTimeCP
        self.stopId = connection.stopId
        self.platform = connection.platform
    }

    init(connectionId: String, line: String, departureTimeCP: TimeInterval, stopId: Int, platform: Int) {
        self.connectionId = connectionId
        self.line = line
        self.departureTimeCP = departureTimeCP
        self.stopId = stopId
        self.platform = platform
    }
}

extension Connection {
    func matchesLiveActivityReference(_ reference: LiveActivityConnectionReference) -> Bool {
        guard stopId == reference.stopId else { return false }
        if id == reference.connectionId { return true }
        // A train row's id names its train: another row of its line, like the board's timetable one, is not it.
        return !reference.connectionId.hasPrefix(trainDepartureIdPrefix) && line == reference.line
            && departureTimeCP == reference.departureTimeCP
    }
}

extension Connection {
    init?(json: [String: Any], platform: Int, stopId: Int, expanded: Bool = false) {
        let id = "\(json["i"] as? Int ?? 0):\(platform)"
        let line = json["linka"] as? String ?? "Error"
        let busID = json["issi"] as? String ?? "Offline"
        let headsign = json["cielStr"] as? String ?? json["konecnaZstr"] as? String ?? "Error"
        let departureTimeCP = (json["casCP"] as? Double ?? 0) / 1000.0
        let departureTimeRaw = (json["cas"] as? Double ?? 0) / 1000.0
        let delay = json["casDelta"] as? Int ?? 0
        let type = json["typ"] as? String ?? "cp"
        let currentStopId = json["tuZidx"] as? Int ?? -1
        let lastStopId = json["predoslaZidx"] as? Int ?? -1
        let lastStopName = json["predoslaZstr"] as? String ?? "none"
        let stuck = json["uviaznute"] as? Bool ?? false

        let departureTime = Date(timeIntervalSince1970: TimeInterval(departureTimeRaw)).formatted(
            date: .omitted, time: .shortened
        )

        self.id = id
        self.line = line
        self.platform = platform
        self.stopId = stopId
        self.busID = busID
        self.headsign = headsign
        self.departureTimeCP = (departureTimeCP / 60.0).rounded() * 60.0
        self.departureTime = departureTime
        self.departureTimeRaw = departureTimeRaw
        departureTimeRemaining = getDepartureTimeRemainingText(
            departureTime, departureTimeRaw, type
        )
        departureTimeRemainingShortened = getShortDepartureTimeRemainingText(
            departureTime, departureTimeRaw, type
        )
        self.delay = delay
        self.type = type
        self.currentStopId = currentStopId
        self.lastStopId = lastStopId
        self.lastStopName = lastStopName.replacingOccurrences(of: "Bratislava, ", with: "")
        self.stuck = stuck
        delayText = getDelayText(delay, type)
        self.expanded = expanded
    }
}

func getDelayText(_ delay: Int, _ type: String) -> String {
    if type != "online" {
        return "offline"
    }
    let isDelay = delay > 0
    let isInAdvance = delay < 0
    if isDelay {
        return "\(delay) min delay"
    } else if isInAdvance {
        let advance = delay * -1
        return "\(advance) min in advance"
    } else {
        return "no delay"
    }
}

/// What is left until the departure at `now`: "3 min", "<1 min", "now", or the clock time after an hour; "~" marks
/// timetable-only departures.
func getDepartureTimeRemainingText(
    _ departureTime: String, _ departureTimeRaw: TimeInterval, _ type: String, now: Date = Date()
) -> String {
    let departureTimeRemainingRaw = Int(departureTimeRaw - now.timeIntervalSince1970)
    let timeInMins = departureTimeRemainingRaw / 60
    let departureTimeRemaining =
        departureTimeRemainingRaw > 59
            ? timeInMins > 59 ? departureTime : "\(timeInMins) min"
            : departureTimeRemainingRaw > 0 ? "<1 min" : "now"

    if type != "online" {
        return "~\(departureTimeRemaining)"
    }
    return departureTimeRemaining
}

func getShortDepartureTimeRemainingText(
    _ departureTime: String, _ departureTimeRaw: TimeInterval, _: String, now: Date = Date()
) -> String {
    let departureTimeRemainingRaw = Int(departureTimeRaw - now.timeIntervalSince1970)
    let timeInMins = departureTimeRemainingRaw / 60
    let shortenedFullTime = ":" + (departureTime.components(separatedBy: ":").last ?? "?")
    return departureTimeRemainingRaw > 59
        ? timeInMins > 59 ? shortenedFullTime : "\(timeInMins)m"
        : departureTimeRemainingRaw > 0 ? "<1" : "now"
}

// A vehicle stuck near the stop bounces its ETA (2→1→2 min) and grows its delay on every update.
// Live Activity alerts need real progress: another last stop, or fewer minutes left than at the
// last alert. Returns the minutes left (0 for "<1 min", -1 for "now") on progress, nil otherwise.
func getLiveActivityProgressMinutes(
    from old: Connection?, to new: Connection, lastAlertMinutes: Int?
) -> Int? {
    let departureTimeRemainingRaw = Int(new.departureTimeRaw - Date().timeIntervalSince1970)
    let minutes = departureTimeRemainingRaw > 0 ? departureTimeRemainingRaw / 60 : -1
    let isProgress = old?.lastStopName != new.lastStopName || minutes < lastAlertMinutes ?? .max
    return isProgress ? minutes : nil
}

// The socket and regional feeds share no trip id and their timetables can be up to 3 minutes
// apart. That is close enough to hide a live duplicate, but some lines run every 2 minutes, so a
// timetable-only row takes over, and hides, live data only on the exact schedule. Regional
// platforms can be unknown (-1).
func isSameDeparture(_ a: Connection, _ b: Connection, within tolerance: TimeInterval = 180) -> Bool {
    a.line == b.line && (a.platform == b.platform || a.platform == -1 || b.platform == -1)
        && abs(a.departureTimeCP - b.departureTimeCP) <= tolerance
}

// The regional feed also lists trips arriving at their last stop, which nobody can board there.
// It has no flag for them, so compare the headsign; it shortens the bus station to "AS".
func terminates(_ connection: Connection, at stopName: String?) -> Bool {
    terminates(headsign: connection.headsign, at: stopName)
}

func terminates(headsign: String, at stopName: String?) -> Bool {
    let headsign = headsign.replacingOccurrences(of: "Bratislava, ", with: "")
    return headsign == stopName || (headsign == "AS" && stopName == "Autobusová stanica")
}

/// IDS BK's live departures from `stop` that can still be caught: without timetable-only ones, those leaving within
/// 15 s, and trips ending here.
func liveRegionalDepartures(
    _ response: RegionalConnectionsResponse, at stop: Stop, now: TimeInterval
) -> [Connection] {
    response.current.map { Connection(from: $0, for: stop) }.filter { connection in
        connection.departureTimeRaw >= now + 15 && connection.type == "online" && !terminates(connection, at: stop.name)
    }
}

/// The socket's board with IDS BK's live departures (`liveRegionalDepartures`): a timetable-only row takes IDS BK's
/// live data for the same departure, keeping its platform, and IDS BK's rows past their schedule that the board no
/// longer lists are added.
func mergeRegionalDepartures(_ regional: [Connection], into board: [Connection], now: TimeInterval) -> [Connection] {
    let merged = board.map { connection in
        if connection.type != "online",
           var regionalConnection = regional.first(where: { isSameDeparture($0, connection, within: 0) })
        {
            regionalConnection.platform = connection.platform
            return regionalConnection
        }
        return connection
    }
    let late = regional.filter { regionalConnection in
        regionalConnection.departureTimeCP < now
            && !board.contains {
                $0.type == "online"
                    ? isSameDeparture($0, regionalConnection)
                    : isSameDeparture($0, regionalConnection, within: 0)
            }
    }
    return merged + late
}

struct RegionalConnectionsResponse: Codable {
    let current: [RegionalConnection]
}

struct RegionalConnection: Codable, Hashable {
    let tripId: Int
    let tripHeadsign: String
    let routeShortName: String
    let departure: Int
    let stopId: Int
    let stopCode: String?
    let tripDelay: Int?
    let lastStation: String?
    let lastStationId: Int?
}

extension Connection {
    init(from connection: RegionalConnection, for stop: Stop) {
        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        let delayMinutes = (connection.tripDelay ?? 0) / 60
        let departureDateCP =
            calendar.date(byAdding: .minute, value: connection.departure, to: startOfToday)
                ?? startOfToday
        let departureDate =
            calendar.date(byAdding: .minute, value: delayMinutes, to: departureDateCP) ?? startOfToday
        let departureTimeRaw = departureDate.timeIntervalSince1970
        let departureTime = departureDate.formatted(date: .omitted, time: .shortened)

        line = connection.routeShortName

        if let platformCode = connection.stopCode,
           let platform = stop.platformLabels?.first(where: { $0.label == platformCode })
        {
            self.platform = Int(platform.id) ?? -1
        } else {
            platform = -1
        }

        stopId = stop.id
        busID = "0:0"
        headsign = connection.tripHeadsign
        departureTimeCP = departureDateCP.timeIntervalSince1970
        id = "\(connection.tripId):\(connection.stopId):\(departureTimeCP)"
        self.departureTime = departureTime
        self.departureTimeRaw = departureTimeRaw
        delay = delayMinutes
        type = connection.tripDelay == nil ? "cp" : "online"

        departureTimeRemaining = getDepartureTimeRemainingText(
            departureTime, departureTimeRaw, type
        )
        departureTimeRemainingShortened = getShortDepartureTimeRemainingText(
            departureTime, departureTimeRaw, type
        )
        delayText = getDelayText(delayMinutes, type)

        currentStopId = -1
        lastStopId = connection.lastStationId ?? -1
        lastStopName = connection.lastStation ?? "none"
        stuck = false
        expanded = false
    }
}

// MARK: - Train departures

/// Trains: S and R lines (like "S20", "R 805") and AT lines into Austria.
func isTrain(_ lineNum: String) -> Bool {
    lineNum.starts(with: "S") || lineNum.starts(with: "R") || lineNum.starts(with: "AT")
}

/// Trains named by category and number as on station boards, like "Ex 604" or "Os 3015": the only line names
/// with a space. The train departures name trains without an IDS BK line so, and unlike those lines (`isTrain`),
/// not every one takes IDS BK tickets.
func isNamedTrain(_ lineNum: String) -> Bool {
    lineNum.contains(" ")
}

// Every train leaving a railway station, from the national timetable with ŽSR's live delays.
struct TrainDeparturesResponse: Decodable {
    let departures: [TrainDeparture]
}

struct TrainDeparture: Decodable {
    let train: String
    /// The IDS BK line ("S20") when the train has one, else its category and number ("Ex 604").
    let line: String
    let headsign: String
    /// Scheduled, in seconds since 1970.
    let departure: TimeInterval
    /// Minutes, nil until the train reports to ŽSR.
    let delay: Int?
    let lastStation: String?

    /// Departs `delay` minutes after its schedule, or by the timetable while the delay is unknown.
    func connection(at stopId: Int) -> Connection {
        let scheduled = (departure / 60).rounded() * 60
        let type = delay == nil ? "cp" : "online"
        let raw = scheduled + TimeInterval((delay ?? 0) * 60)
        let time = Date(timeIntervalSince1970: raw).formatted(date: .omitted, time: .shortened)
        return Connection(
            id: "\(trainDepartureIdPrefix)\(train):\(Int(departure))", line: line, platform: -1, stopId: stopId,
            busID: "0:0", headsign: headsign, departureTimeCP: scheduled, departureTime: time, departureTimeRaw: raw,
            departureTimeRemaining: getDepartureTimeRemainingText(time, raw, type),
            departureTimeRemainingShortened: getShortDepartureTimeRemainingText(time, raw, type),
            delay: delay ?? 0, delayText: getDelayText(delay ?? 0, type), type: type, currentStopId: -1,
            lastStopId: -1, lastStopName: lastStation ?? "none", stuck: false
        )
    }
}

/// Train rows' ids start with it: a Live Activity follows such a row until the train departures, not the
/// socket's board, lose it.
let trainDepartureIdPrefix = "train:"

// At a railway station the train departures list every train, by number, with ŽSR's delay, so they take the
// place of the board's and IDS BK's train rows, up to their last train, whose time the board may have up to
// 3 minutes later. Without them, or past that, the board keeps its own. A row live from IDS BK stays too while
// ŽSR has no delay for its train (still abroad, or waiting at its first station), in place of the timetable-only
// train. A train stays until a minute after it leaves.
func mergeTrainDepartures(
    _ departures: [TrainDeparture], at stopId: Int, into board: [Connection], now: TimeInterval
) -> [Connection] {
    guard let lastTrain = departures.map(\.departure).max() else { return board }
    let trains = departures.map { $0.connection(at: stopId) }.filter { $0.departureTimeRaw > now - 60 }
    let kept = board.filter { row in
        !(isTrain(row.line) || isNamedTrain(row.line)) || row.departureTimeCP > lastTrain + 180
            || row.type == "online" && !trains.contains { train in train.type == "online" && isSameDeparture(train, row) }
    }
    let shown = trains.filter { train in !kept.contains { row in row.standsIn(for: train) } }
    return kept + shown
}

extension Connection {
    /// A train row live from IDS BK takes the place of `train` while ŽSR has no delay for it.
    func standsIn(for train: Connection) -> Bool {
        type == "online" && (isTrain(line) || isNamedTrain(line)) && isSameDeparture(self, train)
    }
}
