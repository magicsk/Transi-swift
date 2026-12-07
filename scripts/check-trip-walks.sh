#!/bin/bash
set -euo pipefail

transi_root="$(cd "$(dirname "$0")/.." && pwd)"
transi_test_cache="$(mktemp -d "${TMPDIR:-/tmp}/transi-trip-walks-check.XXXXXX")"
trap 'rm -r -- "$transi_test_cache"' EXIT

# Compile what the planner sends for the rider's location and places, and its offline paging, without the app's
# services, and page through a made-up timetable that walks from the point as our server and the offline planner do.
sed -n '/^\/\/ Swift regression checks/,/^SWIFT$/ { /^SWIFT$/!p; }' "$0" > "$transi_test_cache/main.swift"
controller="$transi_root/Shared/Controllers/TripPlannerController.swift"
{
    printf '%s\n' 'import CoreLocation' 'import Foundation' \
        'enum OfflineRoutingEngine { static let searchWindowSeconds = 3600, maxSearchWindowSeconds = 8 * 3600 }' \
        'class TripPlannerController {' 'var arrivalDeparture = ArrivalDeparture.departure' \
        'var nextOfflineSearchDate: Date?'
    awk '/private func advanceOfflineSearchDate/,/^    }$/ { sub("private ", ""); print }' "$controller"
    printf '%s\n' '}'
    awk '/^struct TripEnds/,0' "$controller"
} > "$transi_test_cache/planner.swift"
shared="$transi_root/Shared"
xcrun swiftc -module-cache-path "$transi_test_cache" -target "$(uname -m)-apple-macosx14.0" \
    -o "$transi_test_cache/check" \
    "$shared/Models/Trip.swift" "$shared/Models/StopGps.swift" "$shared/Models/ApiModels.swift" \
    "$shared/Models/AnyCodable.swift" "$shared/Models/Stops.swift" "$shared/Models/Table.swift" \
    "$shared/Util/DateTime.swift" "$shared/Util/SQLite.swift" "$shared/Extensions/Date.swift" \
    "$shared/Extensions/String.swift" "$shared/Extensions/CLLocationCoordinate2D.swift" \
    "$shared/Controllers/OfflineRoutingTypes.swift" "$shared/Controllers/OfflineRoutingContext.swift" \
    "$shared/Controllers/TripPlannerController+Mapping.swift" \
    "$transi_test_cache/planner.swift" "$transi_test_cache/main.swift"
"$transi_test_cache/check"
exit

: <<'SWIFT'
// Swift regression checks
import Foundation

// Places: ids are stable, apart from the stops' and the location's, and fit the watch's 32-bit Int.
let home = Stop.place("Home", lat: 48.1500, lng: 17.1000)
assert(home.id == Stop.place("Other name", lat: 48.1500, lng: 17.1000).id && home.id < -1 && home.stationId == nil)
assert(home.id != Stop.place("Next door", lat: 48.1501, lng: 17.1000).id)
assert([(0, 0), (48.99999, 17.99999), (-48.5, -17.5)].allSatisfy {
    let id = Stop.place("", lat: $0.0, lng: $0.1).id
    return id < -1 && Int32(exactly: id) != nil
})
let restoredHome = try JSONDecoder().decode(Stop.self, from: JSONEncoder().encode(home))
assert(restoredHome == home, "Recent searches keep places")
assert(home.isPoint && Stop.actualLocation.isPoint && !Stop.empty.isPoint)
assert(Stop.actualLocation.plannerName == "Current location" && home.plannerName == "Home")

// Home is about 440 m from Near and 1 km from Second, but next to a railway station the online planners don't know.
let near = Stop(id: 1, stationId: 11, name: "Near", lat: 48.1540, lng: 17.1000)
let second = Stop(id: 2, stationId: 12, name: "Second", lat: 48.1590, lng: 17.1000)
let far = Stop(id: 3, stationId: 13, name: "Far", lat: 48.2500, lng: 17.2000)
let station = Stop(id: 4, name: "Station", type: "train", lat: 48.1501, lng: 17.1000)
let stops = [.actualLocation, station, second, near, far]
func ends(_ from: Stop, _ to: Stop, _ location: StopGps? = nil) -> TripEnds {
    TripEnds(from: from, to: to, location: location, stops: stops)
}
func point(_ end: OfflineTripEnd?) -> (name: String, gps: StopGps)? {
    if case let .point(name, gps)? = end { return (name, gps) }
    return nil
}
func stopName(_ end: OfflineTripEnd?) -> String? {
    if case let .stop(name)? = end { return name }
    return nil
}

// Our server and the offline planner get the place itself; the online planners its nearest stop, with no walk.
let fromHome = ends(home, far), toHome = ends(far, home)
assert(point(fromHome.plannerFrom)?.name == "Home" && point(fromHome.plannerFrom)?.gps == home.gps
       && stopName(fromHome.plannerTo) == "Far", "A place is a point, a stop its name")
assert(fromHome.fromStop == near && fromHome.toStop == far && toHome.toStop == near,
       "The online planners search from the nearest stop they know")
assert(fromHome.stopsInPlace.from == near && fromHome.stopsInPlace.to == nil && toHome.stopsInPlace.to == near)

let here = ends(.actualLocation, far, home.gps)
assert(point(here.plannerFrom)?.name == "Current location" && point(here.plannerFrom)?.gps == home.gps)
assert(here.fromStop == near && here.stopsInPlace.from == near)
let unlocated = ends(.actualLocation, far)
assert(unlocated.plannerFrom == nil && unlocated.fromStop == nil && unlocated.plannerTo != nil,
       "Without a location the current location can't be planned")
let remote = ends(.place("Remote", lat: 48.4, lng: 17.5), far)
assert(remote.fromStop == far && point(remote.plannerFrom)?.name == "Remote",
       "However far, the online planners get the nearest stop; the walk limit is the planners'")
assert(TripEnds(from: .actualLocation, to: far, location: home.gps, stops: []).fromStop == nil)
let between = ends(near, far)
assert(stopName(between.plannerFrom) == "Near" && between.fromStop == near && between.stopsInPlace.from == nil)

// A made-up timetable from a point, as our server and the offline planner answer: every journey walks from the point
// to the stop it boards at, and leaves when the rider leaves the point. Pages ask by that time.
func walk(_ start: Date, _ seconds: TimeInterval, toHome: Bool) -> Part {
    Part(startStopName: toHome ? "Near" : "Home", endStopName: toHome ? "Home" : "Near", startDeparture: start,
         endArrival: start + seconds, routeType: 64, startStopGps: toHome ? near.gps : home.gps,
         endStopGps: toHome ? home.gps : near.gps)
}
let noon = Date(timeIntervalSinceReferenceDate: 800_000_000 - 800_000_000.truncatingRemainder(dividingBy: 3600))
func journey(_ index: Int, toHome: Bool) -> Journey {
    let time = noon + TimeInterval(index * 4 * 60)
    // Walks of 5 to 9 minutes, as different stops are boarded.
    let walkSeconds = TimeInterval((5 + index % 5) * 60)
    if toHome {
        let ride = Part(startStopName: far.name, endStopName: near.name, startDeparture: time - 900, endArrival: time,
                        routeType: 3, routeShortName: "\(index)")
        return Journey(id: "s-\(index)", parts: [ride, walk(time, walkSeconds, toHome: true)])
    }
    let ride = Part(startStopName: near.name, endStopName: far.name, startDeparture: time, endArrival: time + 900,
                    routeType: 3, routeShortName: "\(index)")
    return Journey(id: "s-\(index)", parts: [walk(time - walkSeconds, walkSeconds, toHome: false), ride])
}
func line(_ journey: Journey) -> Int { Int(journey.parts!.first { $0.routeType != 64 }!.routeShortName!)! }
func leaves(_ journey: Journey) -> Date { journey.parts!.first!.startDeparture }
func arrives(_ journey: Journey) -> Date { journey.parts!.last!.endArrival }

/// Searches at `date` and loads four more pages as the controller does. Returns the lines listed and where the
/// planner's last page ended.
func page(_ mode: ArrivalDeparture, at date: Date) -> (lines: [Int], end: Date) {
    let controller = TripPlannerController()
    controller.arrivalDeparture = mode
    let timetable = (-60 ..< 200).map { journey($0, toHome: mode == .arrival) }
    func planner(_ range: Range<Date>) -> [Journey] {
        // Leaving in [lower, upper), or arriving in (lower, upper].
        timetable.filter { mode == .departure ? range.contains(leaves($0)) : range.contains(arrives($0) - 0.5) }
    }
    var found = planner(mode == .departure ? date ..< date + 3600 : date - 3600 ..< date)
    var listed = found
    controller.advanceOfflineSearchDate(after: date, journeys: found, continuing: false)
    for _ in 0 ..< 4 {
        let next = controller.nextOfflineSearchDate!
        found = planner(next ..< next + 3600)
        let shown = Set(listed)
        let new = found.filter { !shown.contains($0) }
        assert(!new.isEmpty, "A page of repeats would end the paging")
        listed += new
        controller.advanceOfflineSearchDate(after: next, journeys: found, continuing: true)
    }
    if mode == .departure {
        assert(listed.allSatisfy { leaves($0) >= date }, "Every journey can be caught")
    } else {
        assert(listed.allSatisfy { arrives($0) > date - 3600 }, "The first page arrives by the time asked")
    }
    return (listed.map(line).sorted(), found.map { mode == .departure ? leaves($0) : arrives($0) }.max()!)
}

for offset in stride(from: 0.0, to: 720, by: 40) {
    let date = noon + offset
    for mode in [ArrivalDeparture.departure, .arrival] {
        let (lines, end) = page(mode, at: date)
        assert(Set(lines).count == lines.count, "No journey twice")
        let expected = (-60 ..< 200).filter { index in
            let planned = journey(index, toHome: mode == .arrival)
            switch mode {
            case .departure: return leaves(planned) >= date && leaves(planned) <= end
            case .arrival: return arrives(planned) > date - 3600 && arrives(planned) <= end
            }
        }
        let missing = Set(expected).subtracting(lines)
        assert(missing.isEmpty, "No journey skipped: \(missing) \(mode) \(offset)")
    }
}
print("PASS: place ids, planner ends for points and stops, nearest stops and paging from a point")
SWIFT
