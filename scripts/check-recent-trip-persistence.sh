#!/bin/bash
set -euo pipefail

transi_root="$(cd "$(dirname "$0")/.." && pwd)"
transi_test_cache="$(mktemp -d "${TMPDIR:-/tmp}/transi-recents-check.XXXXXX")"
trap 'rm -r -- "$transi_test_cache"' EXIT

# Exercise the production Codable implementation without loading iOS services.
{
    printf '%s\n' 'import Foundation'
    awk '/^struct RecentTripSearch:/,/^class TripPlannerController:/ {
        if ($0 !~ /^class TripPlannerController:/) print
    }' "$transi_root/Shared/Controllers/TripPlannerController.swift"
    sed -n '/^\/\/ Swift regression checks/,/^SWIFT$/ { /^SWIFT$/!p; }' "$0"
} | xcrun swift -module-cache-path "$transi_test_cache" -
exit

: <<'SWIFT'
// Swift regression checks
struct Stop: Codable, Equatable { let id: Int }
struct Trip: Codable, Equatable { let journey: [String] }
struct StopGps: Codable, Equatable { let lon, lat: Double }
enum ArrivalDeparture: String, Codable { case arrival, departure }

let firstDate = Date(timeIntervalSinceReferenceDate: 800_000_000.25)
let secondDate = firstDate.addingTimeInterval(3_600)
var searches = [
    RecentTripSearch(
        from: Stop(id: 1), to: Stop(id: 2),
        arrivalDeparture: .departure,
        arrivalDepartureDate: firstDate,
        arrivalDepartureCustomDate: false,
        trip: Trip(journey: ["first result", "paginated result"])
    ),
    RecentTripSearch(
        from: Stop(id: 2), to: Stop(id: 3),
        arrivalDeparture: .arrival,
        arrivalDepartureDate: secondDate,
        arrivalDepartureCustomDate: true,
        trip: Trip(journey: ["other search result"]),
        location: StopGps(lon: 17.1, lat: 48.15)
    )
]
searches[0].tripSavedAt = firstDate.addingTimeInterval(5)
searches[1].tripSavedAt = secondDate.addingTimeInterval(5)

let encoder = JSONEncoder()
let decoder = JSONDecoder()
let restored = try decoder.decode([RecentTripSearch].self, from: encoder.encode(searches))
assert(restored == searches, "Restart round-trip must preserve every result, search date, save date and location")

let legacyJSON = Data("""
[{"from":{"id":1},"to":{"id":2},"arrivalDeparture":"arrival",
  "arrivalDepartureDate":800000000.25,"arrivalDepartureCustomDate":true},
 {"from":{"id":2},"to":{"id":3}}]
""".utf8)
let legacy = try decoder.decode([RecentTripSearch].self, from: legacyJSON)
assert(legacy.count == 2 && legacy.allSatisfy { $0.trip == nil && $0.tripSavedAt == nil && $0.location == nil },
       "Legacy metadata without saved results must remain readable")
assert(legacy[0].arrivalDepartureDate == firstDate && legacy[0].arrivalDeparture == .arrival
       && legacy[0].arrivalDepartureCustomDate, "Legacy custom search criteria must survive")
assert(legacy[1].arrivalDeparture == .departure && !legacy[1].arrivalDepartureCustomDate,
       "Original stop-only recents must keep their defaults")
print("PASS: multiple saved trips, pagination results, exact dates and legacy recents")

// A search saved when it started that never found journeys is dropped; expired results keep their save date.
var failed = RecentTripSearch(from: Stop(id: 4), to: Stop(id: 5), searchedAt: firstDate)
var expired = failed
expired.tripSavedAt = firstDate.addingTimeInterval(5)
assert(failed.foundNothing && !expired.foundNothing, "Only searches that never saved results count as failed")
assert(!legacy[0].foundNothing && !legacy[1].foundNothing, "Legacy recents without a search date must stay")
assert(!searches[0].foundNothing, "Saved results without a search date must stay")
print("PASS: failed searches are told apart from expired and legacy ones")

// A removed search stays removed on the watch unless it was searched again after the removal.
let removedAt = [failed.id: secondDate]
assert(expired.isRemoved(by: removedAt), "A copy searched before the removal goes")
failed.searchedAt = secondDate.addingTimeInterval(1)
assert(!failed.isRemoved(by: removedAt), "A search made again after the removal stays")
assert(legacy[0].id != failed.id && !legacy[0].isRemoved(by: removedAt), "Other searches stay")
var undated = RecentTripSearch(from: Stop(id: 4), to: Stop(id: 5))
assert(undated.isRemoved(by: removedAt), "An undated copy of a removed search goes")
undated.tripSavedAt = secondDate.addingTimeInterval(1)
assert(!undated.isRemoved(by: removedAt), "Results saved after the removal keep it")
let syncedRemovals = try decoder.decode([String: Date].self, from: JSONEncoder().encode(removedAt))
assert(syncedRemovals == removedAt, "Removals must survive the sync")
print("PASS: removed searches stay removed through the watch merge")

// A newer search of the same stops from the iPhone wins over an older one finishing on the watch.
assert(failed.lastSearched == secondDate.addingTimeInterval(1) && undated.lastSearched == secondDate.addingTimeInterval(1)
       && legacy[0].lastSearched == .distantPast, "The search date leads, then the save date")
print("PASS: searches compare by when they were made")
SWIFT
