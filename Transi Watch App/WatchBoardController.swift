//
//  WatchBoardController.swift
//  Transi Watch App
//
//  Created by magic_sk on 01/12/2026.
//

import Foundation

/// The watch's departure board. The iPhone's Socket.IO board kept stalling on a real watch: watchOS gives WebSockets
/// only to audio and call apps, and long-polling takes five requests in a row before the first departure. So the watch
/// asks IDS BK's station timetable, which has the city lines with their live delays, in one plain HTTPS request, every
/// 30 s while the app is in front. Railway stations add our API's trains, as on the iPhone.
final class WatchBoardController: ObservableObject {
    @Published private(set) var connections = [Connection]()
    @Published var changeLocation = true
    @Published var currentStop: Stop = .empty
    /// An empty board is confirmed empty: a load of the current stop settled cleanly since the board last emptied.
    @Published private(set) var hasLoaded = false
    /// A source of the last load failed; the rows, if any, are partly from earlier loads.
    @Published private(set) var loadFailed = false

    /// A load succeeded and nothing leaves the stop soon.
    var connectionsEmpty: Bool { hasLoaded && connections.isEmpty }

    private var isActive = false
    /// Counts the minutes down, drops departed rows and starts due loads, while the app is in front.
    private var ticker: Timer?
    private var nextLoad = Date.distantPast
    /// Bumped by every load, and by anything that makes a running one moot; replies to older loads are dropped.
    private var loadID = 0
    /// Replies the current load still waits for.
    private var pendingReplies = 0
    /// A source of the current load failed.
    private var replyFailed = false
    /// The current stop's latest departures from each source, merged into the board.
    private var departures = [Connection]()
    private var trains = [TrainDeparture]()

    private static let refreshInterval: TimeInterval = 30
    /// A row stays this long after it was due, showing "now": a minute, as on the iPhone and as long as the train
    /// merge keeps a train in place of IDS BK's row for it.
    private static let keepAfterDeparture: TimeInterval = 60

    // MARK: The iPhone board's interface, for the shared callers

    /// The app came to the front: loads when due, and keeps doing so.
    func connect() {
        isActive = true
        ticker?.invalidate()
        // A failed load is retried on the next tick.
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        tick()
    }

    /// The app left the front, or the wrist went down: the board keeps its rows and loads nothing until `connect()`.
    func disconnect() {
        isActive = false
        ticker?.invalidate()
        ticker = nil
        // A reply that would come after the watch suspends the app is dropped; the load reruns on return.
        if pendingReplies > 0 {
            loadID += 1
            pendingReplies = 0
            nextLoad = .distantPast
        }
    }

    func changeStop(_ stopId: Int, switchOnly: Bool = false) {
        guard stopId != -1 else { return switchLocationChanging(true) }
        // Also when the board already shows it: picking the stop it follows pins it there.
        if !switchOnly { changeLocation = false }
        guard currentStop.id != stopId else { return }
        // Only the id until the stop list loads; resolveCurrentStop() fills in the rest.
        currentStop = GlobalController.getStopById(stopId) ?? Stop(id: stopId)
        loadID += 1
        pendingReplies = 0
        // Due now, not when the previous stop's refresh was.
        nextLoad = .distantPast
        departures = []
        trains = []
        connections = []
        hasLoaded = false
        loadFailed = false
        if isActive { load() }
    }

    func switchLocationChanging(_ value: Bool) {
        changeLocation = value
        if value { changeStop(GlobalController.getNearestStopId(), switchOnly: true) }
    }

    /// Main thread, once the stop list loads: a stop opened before that has only its id.
    func resolveCurrentStop() {
        guard currentStop.name == nil, let stop = GlobalController.getStopById(currentStop.id) else { return }
        currentStop = stop
        if isActive { load() }
    }

    // MARK: Loading

    private func tick() {
        let shown = Self.board(connections, at: Date())
        // Emptied by the clock: a load is due at once, to confirm that nothing leaves.
        if shown.isEmpty && !connections.isEmpty { nextLoad = .distantPast }
        publish(shown)
        // Also when due before the next tick: ticks aren't in step with loads, so waiting would stretch 30 s to 40.
        if isActive && pendingReplies == 0 && Date() + 5 >= nextLoad { load() }
    }

    private func load() {
        let stop = currentStop
        // Unresolved, the stop has no station to ask for yet.
        guard stop.name != nil else { return }
        loadID += 1
        let id = loadID
        nextLoad = Date() + Self.refreshInterval
        // A railway station without IDS BK service has only its trains; elsewhere the timetable is the board.
        pendingReplies = stop.stationId == nil ? 1 : 2
        replyFailed = false

        if let stationId = stop.stationId {
            let now = Date()
            let minutes = Calendar.current.component(.hour, from: now) * 60 + Calendar.current.component(.minute, from: now)
            let endpoint = "/mobile/v1/station/\(stationId)/timetable/\(actualDateString())/\(minutes)/1"
            // Off the main thread: the request waits up to 10 s for a session token.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let session = GlobalController.getSessionToken()
                guard !session.isEmpty else {
                    // The server refuses a request without a session; the next tick tries to start one again.
                    return DispatchQueue.main.async {
                        guard let self, id == self.loadID else { return }
                        self.replyFailed = true
                        self.received(from: stop)
                    }
                }
                fetchBApi(endpoint: endpoint, type: RegionalConnectionsResponse.self, timeout: 15) { result in
                    guard let self, id == self.loadID else { return }
                    switch result {
                    case let .success(response):
                        // Trips ending here, which nobody can board, are listed too.
                        self.departures = response.current.map { Connection(from: $0, for: stop) }
                            .filter { !terminates($0, at: stop.name) }
                        self.received(from: stop)
                    case let .failure(error):
                        // ponytail: the server rejects an expired session like a bad request, so a reply it refused
                        // drops the session that request used and the next load starts a new one; check the status
                        // code if that ever drops good sessions.
                        if !(error is URLError), GlobalController.sessionToken == session {
                            GlobalController.sessionToken = ""
                        }
                        self.replyFailed = true
                        self.received(from: stop)
                    }
                }
            }
        }
        fetchTrains(at: stop, timeout: 15) { [weak self] result in
            guard let self, id == self.loadID else { return }
            switch result {
            case let .success(trains):
                self.trains = trains
            // Our API refuses while ŽSR has no live trains, at night too: where IDS BK has the station, its own train
            // rows stand in, as on the iPhone. Unreachable, the last trains stay.
            case let .failure(error) where !(error is URLError) && stop.stationId != nil:
                self.trains = []
            case .failure:
                self.replyFailed = true
            }
            self.received(from: stop)
        }
    }

    /// One source of the current load answered: shows the latest of both, a failed source's from its last load.
    private func received(from stop: Stop) {
        pendingReplies -= 1
        show(stop)
        // Settled once every source answered, so a railway station doesn't look empty while its trains load.
        guard pendingReplies == 0 else { return }
        if loadFailed != replyFailed { loadFailed = replyFailed }
        if replyFailed {
            nextLoad = .distantPast
        } else if !hasLoaded {
            hasLoaded = true
        }
    }

    private func show(_ stop: Stop) {
        let now = Date()
        let merged = mergeTrainDepartures(trains, at: stop.id, into: departures, now: now.timeIntervalSince1970)
        publish(Self.board(merged, at: now).sorted { ($0.departureTimeRaw, $0.id) < ($1.departureTimeRaw, $1.id) })
    }

    /// Emptied by the clock, or before every source answered, the board says nothing leaves only once a load settles.
    private func publish(_ rows: [Connection]) {
        guard rows != connections else { return }
        if rows.isEmpty && hasLoaded { hasLoaded = false }
        connections = rows
    }

    /// `rows` with their time left at `now`, without those due more than `keepAfterDeparture` ago.
    private static func board(_ rows: [Connection], at now: Date) -> [Connection] {
        rows.compactMap { row in
            guard row.departureTimeRaw > now.timeIntervalSince1970 - keepAfterDeparture else { return nil }
            var row = row
            row.departureTimeRemaining = getDepartureTimeRemainingText(
                row.departureTime, row.departureTimeRaw, row.type, now: now
            )
            return row
        }
    }
}
