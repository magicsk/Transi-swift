import Foundation

enum OfflineWalk {
    /// Effective speed in m/s over straight-line distance. Real paths detour
    /// around blocks and climb hills, so this is deliberately slower than an
    /// actual walking pace applied to a routed path.
    static let metersPerSecond = 1.0
    static let minimumSeconds = 60

    static func seconds(forMeters meters: Double) -> Int {
        max(minimumSeconds, Int(meters / metersPerSecond))
    }

    static func seconds(from: StopGps, to: StopGps) -> Int {
        seconds(forMeters: OfflineRoutingContext.haversineMeters(lat1: from.lat, lon1: from.lon, lat2: to.lat, lon2: to.lon))
    }
}

/// Where an offline search starts or ends.
enum OfflineTripEnd {
    /// The stops with this name.
    case stop(name: String)
    /// A point, like the rider's location or a picked place, walked from or to: every stop within the walk limit of it
    /// counts, with the walk there.
    case point(name: String, gps: StopGps)
}

struct OfflineStop: Hashable {
    let id: String
    let feed: String
    let name: String
    let lat: Double
    let lon: Double
    let platform: String?
    let zone: String?

    var gps: StopGps { StopGps(lon: lon, lat: lat) }
}

struct OfflineTrip {
    /// "feed:trip_id"
    let key: String
    let routeShortName: String
    let routeType: Int
    let headsign: String
}

/// Trips that serve the same stop sequence, earliest first, none overtaking another,
/// so a route scan can board the first catchable trip and ride it to every later stop.
struct OfflineRoute {
    /// Stop indices in visiting order.
    let stops: [Int32]
    /// Trip indices, earliest first.
    let trips: [Int32]
    /// Service-day seconds, one row of `stops.count` per trip.
    let departures: [Int32]
    let arrivals: [Int32]
}

struct OfflineRouteStop {
    let route: Int32
    let position: Int32
}

struct OfflineFootpath {
    let stop: Int32
    let seconds: Int32
}

/// One ride of a journey; times are service-day seconds.
struct OfflineRide: Hashable {
    let tripKey: String
    let boardStopId: String
    let alightStopId: String
    let boardTime: Int
    let alightTime: Int
}

struct OfflineJourneyCandidate {
    let rides: [OfflineRide]
    let parts: [Part]
    let zones: Set<String>
    let arrivalSeconds: Int
    let departureSeconds: Int
    let transferCount: Int
    let walkSeconds: Int
    /// Walks from or to a point, whose label is no stop.
    var startsAtPoint = false
    var endsAtPoint = false
}

struct OfflineGroupedJourney {
    let representative: OfflineJourneyCandidate
    let alternatives: [OfflineJourneyCandidate]
}
