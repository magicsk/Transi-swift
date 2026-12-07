//
//  VirtualTableController.swift
//  Transi
//
//  Created by magic_sk on 10/02/2024.
//

import Combine
import CoreLocation
import OSLog
import SocketIO
import SwiftUI

/// Socket.IO's own connection steps in the unified log, without its per-packet lines.
final class SocketIOLog: SocketLogger {
    static let shared = SocketIOLog()
    var log = true

    func log(_ message: @autoclosure () -> String, type: String) {
        // The manager and the engine report how the connection opens, drops and comes back; the rest is per packet,
        // or repeats "Trying to reconnect" and "Starting engine" every second while offline.
        guard type == "SocketManager" || type == "SocketEngine" else { return }
        let message = message()
        let skipped = ["Got message", "Got binary", "Writing", "Scheduling reconnect", "Handshaking"]
        guard !skipped.contains(where: message.hasPrefix) else { return }
        Logger.board.notice("\(type, privacy: .public): \(message, privacy: .public)")
    }

    func error(_ message: @autoclosure () -> String, type: String) {
        let message = message()
        Logger.board.error("\(type, privacy: .public): \(message, privacy: .public)")
    }
}

class VirtualTableController: ObservableObject {
    private let manager: SocketManager
    private var socket: SocketIOClient
    private var connected = false
    private var updater: Timer.TimerPublisher?
    private var updaterSubscription: AnyCancellable?
    private var updaterRegionalConnections: Timer.TimerPublisher?
    private var updaterRegionalConnectionsSubscription: AnyCancellable?
    private var cancellables = Set<AnyCancellable>()
    private var reconnect: Bool = false
    /// Whether the board waits for its first departures since it subscribed, which the log notes. Main thread.
    private var awaitsFirstTabs = false
    private var loadedStatus: Int = 0
    private var expandedConnectionId: String? = nil
    private let connectionsProcessingQueue = DispatchQueue(
        label: "eu.magicsk.transi.connectionsProcessingQueue")

    @Published var connections = [Connection]()
    private var internalConnections = [Connection]()
    private var internalRegionalConnections = [Connection]()
    /// The trains leaving the stop with this id.
    private var internalTrains = (stopId: 0, departures: [TrainDeparture]())
    /// Whether this board's train departures loaded, or failed to, since it last started; until then an
    /// empty board isn't final at a railway station.
    private var trainsLoaded = false
    @Published var vehicleInfo = [VehicleInfo]()
    @Published var changeLocation = true
    @Published var currentStop: Stop = .empty
    @Published var socketStatus: SocketIOStatus = .notConnected
    @Published var connectionsEmpty = false
    @Published var lastExpandedConnection: Connection? = nil
    @Published var infoTexts = [String]()
    @Published var unreadInfoCount = 0
    private var readInfoTexts: Set<String> {
        didSet {
            if let data = try? JSONEncoder().encode(Array(readInfoTexts)) {
                UserDefaults.standard.set(data, forKey: "readInfoTexts")
            }
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: "readInfoTexts"),
            let stored = try? JSONDecoder().decode([String].self, from: data)
        {
            readInfoTexts = Set(stored)
        } else {
            readInfoTexts = []
        }
        manager = SocketManager(
            socketURL: URL(string: GlobalController.iApiBaseUrl)!,
            config: [
                .path("/rt/sio2"),
                .version(.three),
                .logger(SocketIOLog.shared),
                .reconnects(true),
                .reconnectAttempts(-1),
                .reconnectWaitMax(1),
                .reconnectWait(1),
            ]
        )
        socket = manager.defaultSocket
        startListeners()
    }

    private func startUpdater() {
        stopUpdater()
        loadedStatus = 0
        connectionsProcessingQueue.async { [weak self] in self?.trainsLoaded = false }
        updateConnections()
        Task {
            await self.fetchRegionalLiveDepartures()
        }
        fetchTrainDepartures()
        updater = Timer.publish(every: 10, on: .main, in: .common)
        updaterSubscription = updater?.autoconnect().sink(receiveValue: { [weak self] _ in
            self?.updateConnections()
        })

        updaterRegionalConnections = Timer.publish(every: 50, on: .main, in: .common)
        updaterRegionalConnectionsSubscription = updaterRegionalConnections?.autoconnect().sink(
            receiveValue: { [weak self] _ in
                Task {
                    await self?.fetchRegionalLiveDepartures()
                }
                self?.fetchTrainDepartures()
            })
    }

    private func stopUpdater() {
        updaterSubscription?.cancel()
        updaterSubscription = nil
        updater = nil
        updaterRegionalConnectionsSubscription?.cancel()
        updaterRegionalConnectionsSubscription = nil
        updaterRegionalConnections = nil
    }

    private func updateConnections() {
        //  print("update")
        // Without a connection nothing removes the rows that left; drop those over a minute past. Connected, the socket
        // decides: a stuck vehicle can keep a past estimate and still be coming.
        if socket.status != .connected {
            let gone = Date().timeIntervalSince1970 - 60
            if connections.contains(where: { $0.departureTimeRaw < gone }) {
                connections.removeAll { $0.departureTimeRaw < gone }
                connectionsProcessingQueue.async { [weak self] in
                    self?.internalConnections.removeAll { $0.departureTimeRaw < gone }
                    self?.internalRegionalConnections.removeAll { $0.departureTimeRaw < gone }
                }
            }
        }
        for index in connections.indices {
            let connection = connections[index]
            let oldTimeRemaining = connection.departureTimeRemaining
            let updatedTimeRemaining = getDepartureTimeRemainingText(
                connection.departureTime,
                connection.departureTimeRaw,
                connection.type
            )
            if oldTimeRemaining != updatedTimeRemaining {
                DispatchQueue.main.async {
                    if self.connections.indices.contains(index) {
                        self.connections[index].departureTimeRemaining = updatedTimeRemaining
                    }
                }
            }
        }
    }

    private func fetchRegionalLiveDepartures() async {
        let stop = currentStop
        guard let stationId = stop.stationId else {
            #if DEBUG
            print("Current stop has no stationId. Cannot fetch regional departures.")
            #endif
            connectionsProcessingQueue.async { [weak self] in
                self?.loadedStatus += 1
                // Publishing settles whether the board is empty, or it would load forever.
                self?.sortAndPublishConnections()
            }
            return
        }

        let dateString = actualDateString()

        let calendar = Calendar.current
        let now = Date()
        let minutes =
            calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)

        fetchBApi(
            endpoint: "/mobile/v1/station/\(stationId)/timetable/\(dateString)/\(minutes)/1",
            type: RegionalConnectionsResponse.self
        ) { [weak self] result in
            // A reply for the stop shown before a switch would land on the new stop's board.
            guard let self = self, self.currentStop.id == stop.id else { return }

            // The board moved to another stop while this was loading; these departures aren't its.
            guard stop.id == self.currentStop.id else { return }

            switch result {
            case .success(let response):
                let newRegionalConnections = liveRegionalDepartures(
                    response, at: stop, now: Date().timeIntervalSince1970
                )

                self.connectionsProcessingQueue.async { [weak self] in
                    guard let self = self else { return }
                    self.internalRegionalConnections = newRegionalConnections
                    self.loadedStatus += 1
                    self.sortAndPublishConnections()
                }
            case .failure(let err):
                #if DEBUG
                print("Error fetching or decoding regional departures. \(err)")
                #endif
                self.connectionsProcessingQueue.async { [weak self] in
                    self?.loadedStatus += 1
                    self?.sortAndPublishConnections()
                }
            }
        }
    }

    private func fetchTrainDepartures() {
        let stop = currentStop
        fetchTrains(at: stop) { [weak self] result in
            let trains = try? result.get()
            guard let self = self, self.currentStop.id == stop.id else { return }
            self.connectionsProcessingQueue.async { [weak self] in
                guard let self = self else { return }
                // A failed refresh, as while ŽSR is down, leaves the board's own trains with IDS BK's delays. A station
                // with no board keeps its last trains, and isn't empty before they load.
                if let trains {
                    self.internalTrains = (stop.id, trains)
                    self.trainsLoaded = true
                } else if stop.hasBoard {
                    self.internalTrains = (stop.id, [])
                    self.trainsLoaded = true
                }
                self.sortAndPublishConnections()
            }
        }
    }

    private func sortAndPublishConnections() {
        connectionsProcessingQueue.async { [weak self] in
            guard let self = self else { return }
            var connectionsForPublish = mergeRegionalDepartures(
                self.internalRegionalConnections, into: self.internalConnections, now: Date().timeIntervalSince1970
            )
            connectionsForPublish = mergeTrainDepartures(
                self.internalTrains.departures, at: self.internalTrains.stopId, into: connectionsForPublish,
                now: Date().timeIntervalSince1970
            )
            // The texts date from when each departure was parsed; republishing them would roll back what
            // `updateConnections()` has counted down since.
            for index in connectionsForPublish.indices {
                let connection = connectionsForPublish[index]
                connectionsForPublish[index].departureTimeRemaining = getDepartureTimeRemainingText(
                    connection.departureTime, connection.departureTimeRaw, connection.type
                )
            }

            connectionsForPublish.sort { a, b in
                if a.departureTimeRaw == b.departureTimeRaw {
                    return a.id < b.id
                } else {
                    return a.departureTimeRaw < b.departureTimeRaw
                }
            }

            let isEmpty = connectionsForPublish.isEmpty && self.internalConnections.isEmpty
                && self.internalRegionalConnections.isEmpty
            let currentLoadedStatus = self.loadedStatus
            let trainsLoaded = self.trainsLoaded

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.connections = connectionsForPublish
                if self.socket.status == .connected {
                    self.socketStatus = .connected
                    if (currentLoadedStatus > 1 || !self.currentStop.hasBoard) && trainsLoaded {
                        self.connectionsEmpty = isEmpty
                    }
                } else {
                    Logger.board.notice("Board updated while \(self.socket.status.description, privacy: .public)")
                    self.disconnect(reconnect: true)
                }
            }
        }
    }

    func connect() {
        Logger.board.notice(
            "Connect at stop \(self.currentStop.id, privacy: .public) while \(self.socket.status.description, privacy: .public)"
        )
        // Back from the background the last board is stale until fresh data arrives, or for good while offline.
        updateConnections()
        if socket.status == .connected {
            #if DEBUG
            print("Socket already connected, requesting fresh data...")
            #endif
            self.socket.emit("tabStart", [self.currentStop.id, "*"] as [Any])
            self.socket.emit("infoStart")
            self.startUpdater()
        } else if socket.status == .connecting {
            #if DEBUG
            print("Socket is connecting, will request data on connect event...")
            #endif
        } else {
            #if DEBUG
            print("Socket not connected, attempting to connect...")
            #endif
            socket.connect()
        }
    }

    func disconnect(reconnect: Bool = false) {
        Logger.board.notice(
            "Disconnect (reconnect: \(reconnect, privacy: .public)) while \(self.socket.status.description, privacy: .public)"
        )
        if socket.status == .disconnected || socket.status == .notConnected {
            if reconnect {
                self.connect()
            }
            return
        }
        // A socket still connecting subscribes to the current stop on cack anyway. Dropping it mid-handshake
        // stalls the watch's long-polling engine until the ping times out, about 50 s.
        if reconnect && socket.status == .connecting { return }
        self.reconnect = reconnect
        socket.disconnect()
    }

    func startListeners() {
        socket.on(clientEvent: .statusChange) { [weak self] _, _ in
            guard let self = self else { return }
            let connectionStatus = self.socket.status
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                Logger.board.notice("Socket \(connectionStatus.description, privacy: .public)")
                if connectionStatus != .connected {
                    self.socketStatus = connectionStatus
                }
            }
        }

        socket.on(clientEvent: .connect) { [weak self] _, _ in
            guard let self = self else { return }
            DispatchQueue.main.async { [weak self] in
                self?.startUpdater()
            }
        }

        socket.on(clientEvent: .disconnect) { [weak self] data, _ in
            guard let self = self else { return }
            Logger.board.notice("Left the board: \(String(describing: data.first ?? ""), privacy: .public)")
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.connected = false
                // The countdown keeps ticking while reconnecting, so the board doesn't freeze on old minutes; only the
                // regional refresh waits for the connection.
                self.updaterRegionalConnectionsSubscription?.cancel()
                self.updaterRegionalConnectionsSubscription = nil
                self.updaterRegionalConnections = nil
                if self.reconnect {
                    self.reconnect = false
                    self.connect()
                }
            }
        }

        socket.on(clientEvent: .reconnect) { data, _ in
            Logger.board.notice("Reconnecting: \(String(describing: data.first ?? ""), privacy: .public)")
        }

        socket.on("cack") { [weak self] _, _ in
            guard let self = self else { return }
            Logger.board.notice("cack, subscribing to stop \(self.currentStop.id, privacy: .public)")
            self.awaitsFirstTabs = true
            self.connected = true
            self.socket.emit("tabStart", [self.currentStop.id, "*"] as [Any])
            self.socket.emit("infoStart")
        }

        socket.on("tabs") { [weak self] data, _ in
            guard let self = self else { return }
            if self.awaitsFirstTabs {
                self.awaitsFirstTabs = false
                Logger.board.notice("First departures, for \((data.first as? [Any])?.count ?? -1, privacy: .public) platforms")
            }
            self.connectionsProcessingQueue.async { [weak self] in
                guard let self = self else { return }
                guard let platformArray = data.first as? [[String: Any]] else {
                    #if DEBUG
                    print("Error: Could not cast incoming data to the expected [[String: Any]] structure.")
                    #endif
                    self.loadedStatus += 1
                    self.internalConnections = [Connection]()
                    DispatchQueue.main.async { [weak self] in
                        self?.connections = [Connection]()
                    }
                    return
                }

                var newConnections = [Connection]()
                var platformsToUpdate = Set<Int>()

                for platformObject in platformArray {
                    if let _platform = platformObject["nastupiste"] as? Int,
                        let _stopId = platformObject["zastavka"] as? Int,
                        let connectionsJson = platformObject["tab"] as? [Any]
                    {
                        platformsToUpdate.insert(_platform)
                        for object in connectionsJson {
                            if let connectionJson = object as? [String: Any] {
                                if var connection = Connection(
                                    json: connectionJson, platform: _platform, stopId: _stopId
                                ) {
                                    if connection.id == self.expandedConnectionId {
                                        connection.expanded = true
                                        self.expandedConnectionId = nil
                                    }
                                    newConnections.append(connection)
                                }
                            }
                        }
                    }
                }

                self.internalConnections.removeAll { connection in
                    platformsToUpdate.contains(connection.platform)
                }

                self.internalConnections.append(contentsOf: newConnections)
                self.loadedStatus += 1
                self.sortAndPublishConnections()
            }
        }

        socket.on("vInfo") { [weak self] data, _ in
            guard let self = self else { return }
            if let vehicleInfoJson = data[0] as? [String: Any] {
                if let newVehicleInfo = VehicleInfo(json: vehicleInfoJson) {
                    DispatchQueue.main.async {
                        if let index = self.vehicleInfo.firstIndex(where: { $0.issi == newVehicleInfo.issi }) {
                            if self.vehicleInfo[index] != newVehicleInfo {
                                self.vehicleInfo[index] = newVehicleInfo
                            }
                        } else {
                            self.vehicleInfo.append(newVehicleInfo)
                        }
                    }
                }
            }
        }

        socket.on("iText") { [weak self] data, _ in
            guard let self = self else { return }
            if let texts = data.first as? [String] {
                let filtered = texts.filter { !$0.isEmpty }
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.infoTexts = filtered
                    self.unreadInfoCount = filtered.filter { !self.readInfoTexts.contains($0) }.count
                }
            }
        }
    }

    func stopListeners() {
        socket.removeAllHandlers()
    }

    func markInfoTextsRead() {
        readInfoTexts.formUnion(infoTexts)
        unreadInfoCount = 0
    }

    func switchLocationChanging(_ value: Bool) {
        if value {
            changeLocation = true
            changeStop(GlobalController.getNearestStopId(), switchOnly: true)
        } else {
            changeLocation = false
        }
    }

    func changeStop(_ stopId: Int, switchOnly: Bool = false, expandConnection: String? = nil) {
        if stopId == -1 {
            switchLocationChanging(true)
        } else {
            // Also when the board already shows it: picking the stop it follows pins it there.
            if !switchOnly { switchLocationChanging(false) }
            if currentStop.id != stopId {
                currentStop.id = stopId
                if let currentStop = GlobalController.getStopById(stopId) {
                    self.currentStop = currentStop
                    self.connections = [Connection]()
                    self.vehicleInfo = [VehicleInfo]()
                    self.connectionsEmpty = false
                    connectionsProcessingQueue.async { [weak self] in
                        self?.internalConnections = [Connection]()
                        self?.internalRegionalConnections = [Connection]()
                        self?.internalTrains = (0, [])
                    }
                    disconnect(reconnect: true)
                }
            }
            if !connected {
                connect()
            }
            if let connectionId = expandConnection {
                expandedConnectionId = connectionId
            }
        }
    }

    // Main thread, once the stop list loads. A stop opened before that has only its id, so fill in the rest and resubscribe.
    func resolveCurrentStop() {
        guard currentStop.name == nil, let stop = GlobalController.getStopById(currentStop.id) else { return }
        currentStop = stop
        disconnect(reconnect: true)
    }
}
