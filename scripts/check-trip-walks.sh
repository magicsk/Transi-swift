#!/bin/bash
set -euo pipefail

transi_root="$(cd "$(dirname "$0")/.." && pwd)"
transi_test_cache="$(mktemp -d "${TMPDIR:-/tmp}/transi-trip-walks-check.XXXXXX")"
trap 'rm -r -- "$transi_test_cache"' EXIT

# Compile the planner's walks to places and its offline paging without the app's services, and page through a made-up
# timetable with them.
sed -n '/^\/\/ Swift regression checks/,/^SWIFT$/ { /^SWIFT$/!p; }' "$0" > "$transi_test_cache/main.swift"
controller="$transi_root/Shared/Controllers/TripPlannerController.swift"
{
    printf '%s\n' 'import CoreLocation' 'import Foundation' \
        'enum OfflineRoutingEngine { static let searchWindowSeconds = 3600, maxSearchWindowSeconds = 8 * 3600 }' \
        'enum Stored { static let tripMaxWalkDuration = "check.tripMaxWalkDuration" }' \
        'class TripPlannerController {' 'var arrivalDeparture = ArrivalDeparture.departure' \
        'var nextOfflineSearchDate: Date?' 'var searchRanAt = Date()'
    awk '/private func (advanceOfflineSearchDate|offlineSearchDate)/,/^    }$/ { sub("private ", ""); print }' "$controller"
    printf '%s\n' '}'
    awk '/^struct TripEnds/,0' "$controller"
} > "$transi_test_cache/planner.swift"
shared="$transi_root/Shared"
xcrun swiftc -module-cache-path "$transi_test_cache" -target "$(uname -m)-apple-macosx14.0" \
    -o "$transi_test_cache/check" \
    "$shared/Models/Trip.swift" "$shared/Models/StopGps.swift" "$shared/Models/ApiModels.swift" \
    "$shared/Models/AnyCodable.swift" "$shared/Models/Stops.swift" "$shared/Models/Table.swift" \
    "$shared/Util/DateTime.swift" "$shared/Extensions/Date.swift" "$shared/Extensions/String.swift" \
    "$shared/Extensions/CLLocationCoordinate2D.swift" "$shared/Controllers/OfflineRoutingTypes.swift" \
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

// Home is about 440 m from Near and 1 km from Second, but next to a railway station the planners don't know.
let near = Stop(id: 1, stationId: 11, name: "Near", lat: 48.1540, lng: 17.1000)
let second = Stop(id: 2, stationId: 12, name: "Second", lat: 48.1590, lng: 17.1000)
let far = Stop(id: 3, stationId: 13, name: "Far", lat: 48.2500, lng: 17.2000)
let station = Stop(id: 4, name: "Station", type: "train", lat: 48.1501, lng: 17.1000)
let stops = [.actualLocation, station, second, near, far]
func seconds(_ a: Stop, _ b: Stop) -> TimeInterval {
    TimeInterval(OfflineWalk.seconds(forMeters: a.distance(to: b.location)))
}

let noon = Date(timeIntervalSinceReferenceDate: 800_000_000 - 800_000_000.truncatingRemainder(dividingBy: 3600))
func ends(_ from: Stop, _ to: Stop, _ location: StopGps? = nil) -> TripEnds {
    TripEnds(from: from, to: to, location: location, stops: stops)
}
let fromHome = ends(home, far), toHome = ends(far, home)
assert(fromHome.from == near && fromHome.to == far && toHome.to == near, "Planned from the nearest plannable stop")
assert(fromHome.searchDate(noon, .departure) == noon + seconds(home, near) && fromHome.searchDate(noon, .arrival) == noon)
assert(toHome.searchDate(noon, .arrival) == noon - seconds(home, near) && toHome.searchDate(noon, .departure) == noon)
let here = ends(.actualLocation, far, home.gps)
assert(here.from == near && here.start?.gps == home.gps && here.start?.name == Stop.actualLocation.name)
let unlocated = ends(.actualLocation, far)
assert(unlocated.from == second && unlocated.start == nil && unlocated.searchDate(noon, .departure) == noon,
       "Without a location: the first stop, no walk")
let remote = ends(.place("Remote", lat: 48.4, lng: 17.5), far)
assert(remote.from == far && remote.start == nil, "Over an hour's walk from any stop: no walk")
assert(TripEnds(from: .actualLocation, to: far, location: home.gps, stops: []).from == .empty)

// A made-up timetable. The planner only knows the stops: it lists boarding at Second as a walk from Near, and alighting
// there as a walk to Near. One ride in three goes by a platform 150 m further on than its stop's position.
func walk(_ from: Stop, _ to: Stop, _ start: Date, _ end: Date) -> Part {
    Part(startStopName: from.name, endStopName: to.name, startDeparture: start, endArrival: end, routeType: 64,
         startStopGps: from.gps, endStopGps: to.gps)
}
let platform = StopGps(lon: near.lng!, lat: near.lat! + 0.00135)
func journey(_ index: Int, toHome: Bool) -> Journey {
    let time = noon + TimeInterval(index * 4 * 60)
    let stop = index % 3 == 0 ? second : near
    let gps = index % 3 == 1 ? platform : stop.gps
    let between = seconds(near, second)
    var ride = Part(startStopName: stop.name, endStopName: far.name, startDeparture: time, endArrival: time + 900,
                    routeType: 3, routeShortName: "\(index)", startStopGps: gps, endStopGps: far.gps)
    if toHome {
        ride = Part(startStopName: far.name, endStopName: stop.name, startDeparture: time - 900, endArrival: time,
                    routeType: 3, routeShortName: "\(index)", startStopGps: far.gps, endStopGps: gps)
    }
    let parts = stop == near ? [ride]
        : toHome ? [ride, walk(second, near, time, time + between)] : [walk(near, second, time - between, time), ride]
    return Journey(id: "o-\(index)", parts: parts)
}
func line(_ journey: Journey) -> Int { Int(journey.parts!.first { $0.routeType != 64 }!.routeShortName!)! }
func leaves(_ journey: Journey) -> Date { journey.parts!.first!.startDeparture }
func arrives(_ journey: Journey) -> Date { journey.parts!.last!.endArrival }

let added = fromHome.addingWalks(to: journey(3, toHome: false)).parts!
assert(added.count == 2 && added[0].startStopName == "Home" && added[0].endStopName == "Second"
       && added[0].endArrival == added[1].startDeparture
       && added[0].endArrival.timeIntervalSince(added[0].startDeparture) == seconds(home, second),
       "The rider's own walk replaces the planner's")
let addedLast = toHome.addingWalks(to: journey(3, toHome: true)).parts!
assert(addedLast.count == 2 && addedLast[1].endStopName == "Home" && addedLast[1].endStopGps == home.gps
       && addedLast[1].startDeparture == addedLast[0].endArrival)

UserDefaults.standard.register(defaults: [Stored.tripMaxWalkDuration: 15])

/// Searches at `date` and loads `pages` more as the controller does, `restoring` the saved results before each.
/// Returns the lines listed and where the planner's last page ended.
func page(_ ends: TripEnds, _ mode: ArrivalDeparture, at date: Date, restoring: Bool) -> (lines: [Int], end: Date) {
    let controller = TripPlannerController()
    controller.arrivalDeparture = mode
    controller.searchRanAt = date
    let timetable = (-60 ..< 200).map { journey($0, toHome: mode == .arrival) }
    func planner(_ range: Range<Date>) -> [Journey] {
        // Leaving in [lower, upper), or arriving in (lower, upper].
        timetable.filter { mode == .departure ? range.contains(leaves($0)) : range.contains(arrives($0) - 0.5) }
    }
    let first = controller.offlineSearchDate(ends)
    var found = planner(mode == .departure ? first ..< first + 3600 : first - 3600 ..< first)
    var listed = ends.inTime(found.map(ends.addingWalks), date, mode)
    controller.advanceOfflineSearchDate(after: first, journeys: found, continuing: false, ends: ends)
    for _ in 0 ..< 4 {
        if restoring {
            controller.advanceOfflineSearchDate(
                after: first, journeys: listed.map(ends.planned), continuing: false, ends: ends
            )
        }
        let next = controller.nextOfflineSearchDate!
        found = planner(next ..< next + 3600)
        let shown = Set(listed)
        let new = found.map(ends.addingWalks).filter { !shown.contains($0) }
        assert(!new.isEmpty, "A page of repeats would end the paging")
        listed += new
        controller.advanceOfflineSearchDate(after: next, journeys: found, continuing: true, ends: ends)
    }
    if mode == .departure {
        assert(listed.allSatisfy { leaves($0) > date - 60 }, "Every journey can be caught")
    }
    return (listed.map(line).sorted(), found.map { mode == .departure ? leaves($0) : arrives($0) }.max()!)
}

// Nearer to Second than Near is, so its rides are left for later than the planner has them leave Near.
let fromBetween = ends(.place("Between", lat: 48.1560, lng: 17.1000), far)
assert(fromBetween.from == near)
for offset in stride(from: 0.0, to: 720, by: 40) {
    let date = noon + offset
    for restoring in [false, true] {
        for (ends, mode) in [
            (fromHome, ArrivalDeparture.departure), (fromBetween, .departure), (ends(near, far), .departure),
            (toHome, .arrival),
        ] {
            let (lines, end) = page(ends, mode, at: date, restoring: restoring)
            assert(Set(lines).count == lines.count, "No journey twice")
            // Everything the rider can catch, also from a stop on their other side that the planner thinks is further.
            let expected = (-60 ..< 200).filter { index in
                let planned = journey(index, toHome: mode == .arrival)
                switch mode {
                case .departure: return leaves(ends.addingWalks(to: planned)) >= date && leaves(planned) <= end
                case .arrival: return arrives(planned) > ends.searchDate(date, mode) - 3600 && arrives(planned) <= end
                }
            }
            let missing = Set(expected).subtracting(lines)
            assert(missing.isEmpty, "No journey skipped: \(missing) \(mode) \(offset) \(restoring)")
        }
    }
}

// An arrival by 12:00 arrives by then, though its platform is further from the place than the stop's position.
for minute in 0 ..< 30 {
    let date = noon + TimeInterval(minute * 60)
    let search = toHome.searchDate(date, .arrival)
    let found = (-30 ..< 30).map { journey($0, toHome: true) }.filter { arrives($0) <= search }
    assert(toHome.inTime(found.map(toHome.addingWalks), date, .arrival).allSatisfy { arrives($0) < date + 60 })
}

// Both ends by one stop: on foot. Between stops, or without a walk, the planners answer.
let shop = Stop.place("Shop", lat: 48.1510, lng: 17.1000)
let direct = ends(home, shop).directWalk(noon, .arrival)!
assert(arrives(direct) == noon && leaves(direct) == noon - seconds(home, shop))
assert(leaves(ends(near, shop).directWalk(noon, .departure)!) == noon)
assert(fromHome.directWalk(noon, .departure) == nil && ends(near, near).directWalk(noon, .departure) == nil)

// A saved search goes on from where the rider was.
let saved = Trip(journey: [here.addingWalks(to: journey(1, toHome: false))])
assert(TripEnds.location(of: saved, from: .actualLocation, to: far) == home.gps)
assert(TripEnds.location(of: saved, from: near, to: far) == nil)
assert(TripEnds.location(of: Trip(journey: [journey(1, toHome: false)]), from: .actualLocation, to: far) == nil,
       "Results saved without walks go on without them")
print("PASS: place ids, search times, walks, paging, direct walks and restored searches")
SWIFT
