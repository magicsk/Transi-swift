#!/bin/bash
set -euo pipefail

transi_root="$(cd "$(dirname "$0")/.." && pwd)"
transi_test_cache="$(mktemp -d "${TMPDIR:-/tmp}/transi-trip-list-delays-check.XXXXXX")"
trap 'rm -r -- "$transi_test_cache"' EXIT

# Compile the results list's production delays with stub boards: which boards open and close, and which delay each
# journey gets.
sed -n '/^\/\/ Swift regression checks/,/^SWIFT$/ { /^SWIFT$/!p; }' "$0" > "$transi_test_cache/main.swift"
{
    printf '%s\n' 'import Combine' 'import SwiftUI' 'class TripPlannerController {}'
    awk '/^final class DepartureDelays/,/^}/' "$transi_root/Transi/Trip Planner/TripPlannerList.swift"
    awk '/^extension Connection \{/,/^}/' "$transi_root/Shared/Models/TripProgress.swift"
} > "$transi_test_cache/stubs.swift"
shared="$transi_root/Shared"
xcrun swiftc -module-cache-path "$transi_test_cache" -target "$(uname -m)-apple-macosx14.0" \
    -o "$transi_test_cache/check" \
    "$shared/Models/Trip.swift" "$shared/Models/StopGps.swift" "$shared/Models/ApiModels.swift" \
    "$shared/Models/AnyCodable.swift" "$shared/Models/Stops.swift" "$shared/Models/Table.swift" "$shared/Models/VehicleInfo.swift" \
    "$shared/Util/DateTime.swift" "$shared/Extensions/Date.swift" "$shared/Extensions/String.swift" \
    "$shared/Extensions/CLLocationCoordinate2D.swift" \
    "$shared/Controllers/TripPlannerController+Mapping.swift" "$shared/Controllers/PartLiveTracker.swift" \
    "$transi_test_cache/stubs.swift" "$transi_test_cache/main.swift"
"$transi_test_cache/check"
exit

: <<'SWIFT'
// Swift regression checks
import Combine
import SwiftUI

final class AppState { @Published var phase = ScenePhase.active }
final class StopsList { var stops = [Stop]() }
enum GlobalController {
    static let appState = AppState()
    static let stopsListProvider = StopsList()
    static func getStopById(_ id: Int) -> Stop? { stopsListProvider.stops.first { $0.id == id } }
}

final class SimpleVirtualTableController {
    static var open = [Int: SimpleVirtualTableController]()
    static var opened = 0
    var onUpdate: (() -> Void)?
    var hasWholeBoard = false
    var connections = [Connection]()
    var board = [Connection]()
    var vehicleInfo = [VehicleInfo]()
    let stop: Int
    init(stop: Int, updatesLiveActivities: Bool) {
        assert(!updatesLiveActivities && Self.open[stop] == nil, "One read-only board per stop")
        self.stop = stop
        Self.open[stop] = self
        Self.opened += 1
    }
    func disconnect() { Self.open[stop] = nil }
    func load(_ connections: [Connection]) {
        hasWholeBoard = true
        self.connections = connections
        board = connections
        onUpdate?()
    }
}
typealias Board = SimpleVirtualTableController
var openStops: [Int] { Board.open.keys.sorted() }

let now = Date()
func at(_ minutes: Double) -> Date { now + minutes * 60 }
func journey(_ line: String, from stop: Int, in minutes: Double, walkFirst: Bool = false, then next: String? = nil) -> Journey {
    var parts = [Part(
        startStopName: "Stop \(stop)", endStopName: "End", startDeparture: at(minutes), endArrival: at(minutes + 10),
        routeType: 3, tripHeadsign: "End", routeShortName: line,
        stops: [PartStop(name: "Stop \(stop)", time: at(minutes), stopId: stop)]
    )]
    if walkFirst {
        parts.insert(Part(startDeparture: at(minutes - 5), endArrival: at(minutes), routeType: 64), at: 0)
    }
    if let next {
        parts.append(Part(startDeparture: at(minutes + 15), endArrival: at(minutes + 20), routeType: 3, routeShortName: next))
    }
    return Journey(id: "\(line) \(stop) \(minutes) \(next ?? "")", parts: parts)
}
func row(_ line: String, in minutes: Double, delay: Int, type: String = "online", busID: String = "1") -> Connection {
    var connection = Connection.example
    connection.line = line
    connection.platform = -1
    connection.departureTimeCP = at(minutes).timeIntervalSince1970
    connection.delay = delay
    connection.type = type
    connection.busID = busID
    return connection
}

GlobalController.stopsListProvider.stops = (1 ... 5).map { Stop(id: $0, name: "Stop \($0)") }

// Boards: one per boarding stop, for the 3 soonest stops a first vehicle leaves from within the hour.
let soon = journey("1", from: 1, in: 10)
let sameRide = journey("1", from: 1, in: 10, then: "9")
let afterWalk = journey("2", from: 2, in: 5, walkFirst: true)
let third = journey("3", from: 3, in: 20)
let fourth = journey("4", from: 4, in: 30)
let boardCases: [(String, [Journey], [Int])] = [
    ("nothing", [], []),
    ("shared stop", [soon, sameRide, journey("5", from: 1, in: 25)], [1]),
    ("the 3 soonest, in any order", [fourth, third, soon, afterWalk], [1, 2, 3]),
    ("left, as in old restored results", [journey("1", from: 1, in: -1)], []),
    ("over an hour away", [journey("1", from: 1, in: 61), journey("2", from: 2, in: 59)], [2]),
    ("only walks", [Journey(id: "walk", parts: [Part(startDeparture: at(1), endArrival: at(9), routeType: 64)])], []),
    ("unknown stop", [journey("1", from: 99, in: 5), soon], [1]),
]
for (name, journeys, stops) in boardCases {
    let live = DepartureDelays()
    live.follow(journeys)
    assert(openStops == stops, "\(name): \(openStops)")
    live.follow([])
    assert(openStops.isEmpty, "\(name): closes")
}
print("PASS: \(boardCases.count) choices of boards")

// Delays: unknown until the board loads and while the vehicle isn't live, which is not "on time".
var live: DepartureDelays? = DepartureDelays()
live!.follow([soon, sameRide, afterWalk, third, fourth])
func delay(_ journey: Journey) -> Int?? { live!.seconds[journey] }
assert(delay(soon) == .some(nil) && delay(fourth) == .none, "Followed journeys have a place for the delay, others none")
Board.open[1]!.load([row("1", in: 10, delay: 3), row("1", in: 12, delay: 0, busID: "2")])
Board.open[2]!.load([row("2", in: 5, delay: 0)])
Board.open[3]!.load([row("3", in: 20, delay: 0, type: "cp")])
assert(delay(soon) == 180 && delay(sameRide) == 180 && delay(afterWalk) == 0 && delay(third) == .some(nil),
       "Late, on time, and not live yet")
let opened = Board.opened
live!.follow([soon, sameRide, afterWalk, third, fourth])
assert(Board.opened == opened, "More results keep the boards open")
Board.open[1]!.hasWholeBoard = false
Board.open[1]!.connections = []
Board.open[1]!.onUpdate?()
assert(delay(soon) == 180, "A board loading again keeps the last delay")
Board.open[1]!.load([row("1", in: 12, delay: 0, busID: "2")])
assert(delay(soon) == .some(nil), "The line's next vehicle doesn't take the place of the one that left")
print("PASS: late, on time and unknown delays")

// Lifetime: closed in the background, reopened after, and closed with the list.
GlobalController.appState.phase = .inactive
assert(openStops == [1, 2, 3], "Control Center keeps them")
GlobalController.appState.phase = .background
assert(openStops.isEmpty && delay(afterWalk) == .some(nil), "Closed in the background, without a stale delay")
live!.follow([afterWalk])
assert(openStops.isEmpty, "Results arriving in the background wait")
GlobalController.appState.phase = .active
assert(openStops == [2], "Reopened")
live = nil
assert(openStops.isEmpty, "Closed with the list")

// A late vehicle is followed past its scheduled time.
live = DepartureDelays()
let late = journey("1", from: 1, in: 0.01 + Date().timeIntervalSince(now) / 60)
live!.follow([late])
Board.open[1]!.load([row("1", in: 0, delay: 4)])
Thread.sleep(forTimeInterval: 1)
live!.follow([late, third])
assert(openStops == [1, 3] && delay(late) == 240, "Late past its scheduled time")
print("PASS: background, foreground, the list going away and a late vehicle")
SWIFT
