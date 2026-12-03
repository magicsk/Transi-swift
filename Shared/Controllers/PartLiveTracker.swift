//
//  PartLiveTracker.swift
//  Transi
//
//  Created by magic_sk on 04/10/2026.
//

import Foundation

extension Part {
    /// This leg's departure on a stop's live board: the same line and platform, scheduled within 3 minutes
    /// (the board's timetable can differ from the planner's), the closest in time, then by headsign. Once
    /// `busID`, the vehicle already followed, is known, only it matches, so the line's next departure never
    /// takes its place. Regional rows have an unknown platform (-1).
    func liveConnection(
        in connections: [Connection], platform: Int?, scheduled: Date, busID: String? = nil
    ) -> Connection? {
        let time = scheduled.timeIntervalSince1970
        func rank(_ connection: Connection) -> (TimeInterval, Int) {
            (abs(connection.departureTimeCP - time), connection.headsign == tripHeadsign ? 0 : 1)
        }
        return connections
            .filter {
                $0.line == routeShortName && abs($0.departureTimeCP - time) <= 180
                    && (platform == nil || $0.platform == platform || $0.platform == -1)
                    && (busID == nil || $0.busID == busID)
            }
            .min { rank($0) < rank($1) }
    }
}

/// A transit leg's departure, looked for on its stop's live board.
struct BoardDeparture {
    let part: Part
    let stopId: Int
    let platform: Int?
    let scheduled: Date
    /// The vehicle followed since the first live match; nil until then.
    private(set) var busID: String?

    /// `part` at `stop` (the boarding stop by default). Follows the first vehicle matched live, or `busID`, and never
    /// switches to another one. Nil for walks and stops missing from the stops list. Call on the main thread.
    init?(part: Part, at stop: PartStop? = nil, busID: String? = nil) {
        let target = stop ?? part.stops?.first
        let platformLabel = target?.platform ?? part.startStopCode
        guard part.routeType != 64,
              let boardStop = target?.stopId.flatMap(GlobalController.getStopById)
                  ?? GlobalController.stopsListProvider.stops.stop(
                      stationId: stop == nil ? part.startStationId : nil,
                      name: target?.name ?? part.startStopName,
                      platform: platformLabel
                  )
        else { return nil }

        self.part = part
        stopId = boardStop.id
        platform = boardStop.platformLabels?.first { $0.label == platformLabel }.flatMap { Int($0.id) }
        scheduled = target?.time ?? part.startDeparture
        self.busID = busID
    }

    /// Nil while it is not on the board. Only ask a whole board: until it loads, a vehicle missing from it may only be
    /// missing from the regional departures, and a regional row could take the place of the city vehicle followed.
    mutating func connection(on controller: SimpleVirtualTableController) -> Connection? {
        // The board's own row, when the train departures list its train by another name or minute.
        let connection = part.liveConnection(
            in: controller.connections, platform: platform, scheduled: scheduled, busID: busID
        ) ?? part.liveConnection(in: controller.board, platform: platform, scheduled: scheduled, busID: busID)
        if busID == nil, let connection, connection.type == "online" {
            busID = connection.busID
        }
        return connection
    }
}

/// Follows one transit leg's vehicle on a stop's live departure board. It opens its own socket, so run it
/// only while the trip detail or the trip Live Activity needs it, and call `stop()` when done.
final class PartLiveTracker {
    private var controller: SimpleVirtualTableController?
    private var departure: BoardDeparture

    /// Watches `part` at `stop` (the boarding stop by default) and calls `onUpdate` on the main thread with
    /// its departure there, or nil while it is not on the board, once the whole board loaded after each connect.
    /// Follows `busID` from an earlier tracker, and fails, as `BoardDeparture` does. Call on the main thread.
    init?(
        part: Part, at stop: PartStop? = nil, busID: String? = nil,
        onUpdate: @escaping (Connection?, VehicleInfo?) -> Void
    ) {
        guard let departure = BoardDeparture(part: part, at: stop, busID: busID) else { return nil }
        self.departure = departure
        // Only reads the board: the table's Live Activities for this stop stay with their own controllers.
        let controller = SimpleVirtualTableController(stop: departure.stopId, updatesLiveActivities: false)
        controller.onUpdate = { [weak self, weak controller] in
            guard let self, let controller, controller.hasWholeBoard else { return }
            let connection = self.departure.connection(on: controller)
            onUpdate(connection, connection.flatMap { connection in
                controller.vehicleInfo.first { $0.issi == connection.busID }
            })
        }
        self.controller = controller
    }

    func stop() {
        controller?.onUpdate = nil
        controller?.disconnect()
        controller = nil
    }

    deinit {
        stop()
    }
}
