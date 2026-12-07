//
//  Stops.swift
//  Transi
//
//  Created by magic_sk on 15/01/2023.
//

import CoreLocation
import Foundation

struct Stop: Codable, Identifiable, Hashable {
    var id: Int
    var stationId: Int?
    var name, city: String?
    var type: String?
    var tripsCount: Int?
    var lat, lng: Double?
    var platformLabels: [PlatformLabel]?
    var score: Double?
    var location: CLLocationCoordinate2D {
        return CLLocationCoordinate2D(latitude: self.lat ?? 0, longitude: self.lng ?? 0)
    }
    var normalizedName: String {
        return self.name?.normalize() ?? ""
    }
    /// Railway stations outside IDS BK come only with their train departures: no city board, no IDS BK departures.
    var hasBoard: Bool {
        type != "train" || stationId != nil
    }

    /// An address or place picked from the map, which trips are planned to on foot from its nearest stop.
    var isPlace: Bool {
        type == "place"
    }

    /// The rider's location or a place, which our server and the offline planner walk from or to.
    var isPoint: Bool {
        id < 0
    }

    /// How the trip planner names it.
    var plannerName: String? {
        id == Stop.actualLocation.id ? String(localized: "Current location") : name
    }

    static let example = Stop(id: 94, stationId: 1386, name: "Hronská", platformLabels: [PlatformLabel(id: "240", label: "A"), PlatformLabel(id: "241", label: "B")])
    static let empty = Stop(id: 0)
    static let actualLocation = Stop(id: -1, stationId: -1, name: "Actual location", type: "location")

    /// The same position always gets the same id. It is below those of the actual location (-1) and the stops, and fits
    /// the watch's 32-bit `Int`. Positions a few meters apart differ; whole degrees apart don't, but the search for
    /// places covers less than one.
    static func place(_ name: String, lat: Double, lng: Double) -> Stop {
        let cells = [lat, lng].map { Int((abs($0) * 40_000).rounded()) % 40_000 }
        return Stop(id: -2 - cells[0] * 40_000 - cells[1], name: name, type: "place", lat: lat, lng: lng)
    }

    func distance(to location: CLLocationCoordinate2D) -> CLLocationDistance {
        return location.distance(to: self.location)
    }
}

struct PlatformLabel: Codable, Identifiable, Hashable {
    let id: String
    let label: String
    
    static let example = PlatformLabel(id: "099", label: "A")
}

struct StopsVersion: Codable, Hashable {
    let version: String
}
