//
//  WatchBoardController.swift
//  Transi Watch App
//
//  Created by magic_sk on 01/12/2026.
//

import Foundation

/// The watch's departure board, from the iPhone's sources, merged the same way: DPB's live board, IDS BK's live
/// regional departures and, at railway stations, our API's trains.
///
/// DPB's board comes over Socket.IO. watchOS gives WebSockets only to audio and call apps, and the Socket.IO library's
/// long-polling kept stalling on a real watch: it retries every second with overlapping handshakes, and keeps a
/// session the server dropped while the app was away. So the watch speaks the polling protocol itself, one request
/// at a time, in a new session each time the app comes to the front, and ends it when the app leaves.
final class WatchBoardController: ObservableObject {
    @Published private(set) var connections = [Connection]()
    @Published var changeLocation = true
    @Published var currentStop: Stop = .empty
    /// The board is whole: DPB's current session sent every platform and a load of the other sources settled, without
    /// failures. Empty, nothing leaves the stop soon.
    @Published private(set) var hasLoaded = false
    /// DPB's board is out of reach, or a loaded source failed; the rows, if any, are partly from earlier.
    @Published private(set) var loadFailed = false

    /// The sources answered and nothing leaves the stop soon.
    var connectionsEmpty: Bool { hasLoaded && connections.isEmpty }

    private var isActive = false
    /// Counts the minutes down, reopens DPB's board and starts due loads, while the app is in front.
    private var ticker: Timer?

    // DPB's board, live while the app is in front.
    private enum FeedState { case closed, opening, live, failed }
    private var feedState = FeedState.closed
    /// A session failed, and none has been live since: the board stays offline while new ones open.
    private var feedFailed = false
    /// Bumped by every session and every close; replies to older sessions are dropped.
    private var feedID = 0
    /// The session's request in flight.
    private var feedTask: URLSessionDataTask?
    /// The current stop's board by DPB, updated a platform at a time.
    private var board = [Connection]()
    /// The platforms the session has updated; the others' rows are from an earlier session.
    private var livePlatforms = Set<Int>()
    /// When the session's first update came.
    private var liveSince = Date.distantFuture

    // IDS BK's departures and the trains, loaded every 30 s.
    private var nextLoad = Date.distantPast
    /// Bumped by every load, and by anything that makes a running one moot; replies to older loads are dropped.
    private var loadID = 0
    /// Replies the current load still waits for.
    private var pendingReplies = 0
    /// A source of the current load failed.
    private var replyFailed = false
    /// A load of the current stop settled, every source answered, and whether one of them failed.
    private var loadSettled = false
    private var lastLoadFailed = false
    private var regional = [Connection]()
    private var trains = [TrainDeparture]()

    private static let refreshInterval: TimeInterval = 30
    /// Unless DPB's live board updated its platform, a row stays this long after it was due, showing "now": a minute,
    /// as on the iPhone and as long as the train merge keeps a train in place of the board's row for it.
    private static let keepAfterDeparture: TimeInterval = 60

    // MARK: The iPhone board's interface, for the shared callers

    /// The app came to the front: opens DPB's board and loads the rest when due, and keeps doing so.
    func connect() {
        isActive = true
        ticker?.invalidate()
        // A failed session or load is retried on the next tick.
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
        closeFeed()
        // Back in front, the board is whole again once the sources answer anew, loaded at once with the new session.
        loadSettled = false
        nextLoad = .distantPast
        // A reply that would come after the watch suspends the app is dropped.
        if pendingReplies > 0 {
            loadID += 1
            pendingReplies = 0
        }
    }

    func changeStop(_ stopId: Int, switchOnly: Bool = false) {
        guard stopId != -1 else { return switchLocationChanging(true) }
        // Also when the board already shows it: picking the stop it follows pins it there.
        if !switchOnly { changeLocation = false }
        guard currentStop.id != stopId else { return }
        // Only the id until the stop list loads; resolveCurrentStop() fills in the rest.
        currentStop = GlobalController.getStopById(stopId) ?? Stop(id: stopId)
        closeFeed()
        loadID += 1
        pendingReplies = 0
        // Due now, not when the previous stop's refresh was.
        nextLoad = .distantPast
        loadSettled = false
        lastLoadFailed = false
        feedFailed = false
        board = []
        regional = []
        trains = []
        connections = []
        hasLoaded = false
        loadFailed = false
        if isActive { tick() }
    }

    func switchLocationChanging(_ value: Bool) {
        changeLocation = value
        if value { changeStop(GlobalController.getNearestStopId(), switchOnly: true) }
    }

    /// Main thread, once the stop list loads: a stop opened before that has only its id.
    func resolveCurrentStop() {
        guard currentStop.name == nil, let stop = GlobalController.getStopById(currentStop.id) else { return }
        currentStop = stop
        if isActive { tick() }
    }

    // MARK: The board

    private func tick() {
        show(fresh: false)
        // Unresolved, the stop has no station to ask for yet, and may have no board.
        guard isActive, currentStop.name != nil else { return }
        if feedState == .closed || feedState == .failed { openFeed() }
        // Also when due before the next tick: ticks aren't in step with loads, so waiting would stretch 30 s to 40.
        if pendingReplies == 0 && Date() + 5 >= nextLoad { load() }
    }

    /// Shows the sources' latest rows. `fresh`: a source just answered, not only the clock moved; with no load in
    /// flight, an empty board then means nothing leaves.
    private func show(fresh: Bool) {
        let now = Date()
        let gone = now.timeIntervalSince1970 - Self.keepAfterDeparture
        // The rows that left. Where the session's live board updated the platform, the board decides, as on the iPhone.
        board.removeAll { $0.departureTimeRaw <= gone && !livePlatforms.contains($0.platform) }
        regional.removeAll { $0.departureTimeRaw <= gone }
        let merged = mergeTrainDepartures(
            trains, at: currentStop.id,
            into: mergeRegionalDepartures(regional, into: board, now: now.timeIntervalSince1970),
            now: now.timeIntervalSince1970
        )
        let rows = merged.map { row in
            var row = row
            row.departureTimeRemaining = getDepartureTimeRemainingText(
                row.departureTime, row.departureTimeRaw, row.type, now: now
            )
            return row
        }
        .sorted { ($0.departureTimeRaw, $0.id) < ($1.departureTimeRaw, $1.id) }
        if rows.isEmpty && !connections.isEmpty && !(fresh && pendingReplies == 0) {
            // Emptied by the clock, or while a load is in flight: the board says nothing leaves once a load confirms
            // it, due at once.
            loadSettled = false
            if pendingReplies == 0 { nextLoad = .distantPast }
        }
        if rows != connections { connections = rows }
        settle()
    }

    private func settle() {
        let failed = feedFailed || lastLoadFailed
        if loadFailed != failed { loadFailed = failed }
        // A board can come in several updates, a few platforms each: it's whole once every platform the stop lists
        // has come, or a few seconds after the first update, as DPB may not serve them all. A railway station without
        // IDS BK service has no board, only its trains.
        let listed = Set(currentStop.platformLabels?.compactMap { Int($0.id) } ?? [])
        let boardAnswered = !currentStop.hasBoard
            || feedState == .live && (!listed.isEmpty && listed.isSubset(of: livePlatforms) || Date() >= liveSince + 5)
        let loaded = !failed && boardAnswered && loadSettled
        if hasLoaded != loaded { hasLoaded = loaded }
    }

    // MARK: DPB's board

    private enum FeedPacket {
        case open(sid: String)
        case ping
        /// The server took the namespace subscription and listens for events.
        case joined
        case tabs(rows: [Connection], platforms: Set<Int>)
        /// The server ended the session or the namespace subscription.
        case closed
        case other
    }

    /// Opens a session for the current stop: the handshake, joining the namespace, then the server's packets.
    private func openFeed() {
        guard currentStop.hasBoard else { return }
        closeFeed()
        let stopId = currentStop.id
        feedState = .opening
        let id = feedID
        feedRequest(id) { [weak self] packets in
            guard let self else { return }
            guard case let .open(sid) = packets.first else { return self.feedDropped() }
            self.feedRequest(id, sid: sid, send: ["40"]) { _ in self.poll(id, sid: sid, stopId: stopId) }
        }
    }

    /// Waits for the server's packets and answers them, until the session ends.
    private func poll(_ id: Int, sid: String, stopId: Int) {
        feedRequest(id, sid: sid) { [weak self] packets in
            guard let self else { return }
            var replies = [String]()
            var updated = false
            for packet in packets {
                switch packet {
                case .ping:
                    replies.append("3")
                case .joined:
                    replies.append(#"42["tabStart",[\#(stopId),"*"]]"#)
                case let .tabs(rows, platforms):
                    // Each update has whole platforms; the others keep their rows.
                    self.board.removeAll { platforms.contains($0.platform) }
                    self.board += rows
                    self.livePlatforms.formUnion(platforms)
                    if self.feedState != .live {
                        self.feedState = .live
                        self.feedFailed = false
                        self.liveSince = Date()
                        // Then the board counts as whole even if a platform the stop lists never comes; a little
                        // later, as this clock and `Date()` can disagree by a hair.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5.5) { [weak self] in
                            // Wrist down, the dimmed board stays as it was.
                            if self?.isActive == true { self?.settle() }
                        }
                    }
                    updated = true
                case .closed:
                    return self.feedDropped()
                case .open, .other:
                    break
                }
            }
            if updated { self.show(fresh: true) }
            guard !replies.isEmpty else { return self.poll(id, sid: sid, stopId: stopId) }
            self.feedRequest(id, sid: sid, send: replies) { _ in self.poll(id, sid: sid, stopId: stopId) }
        }
    }

    /// One request of session `id`: a GET waits for the server's packets, a POST sends `packets`. Calls back on the
    /// main thread while the session is still `id`, with the reply's packets; a failure ends the session.
    private func feedRequest(
        _ id: Int, sid: String? = nil, send packets: [String]? = nil, then: @escaping ([FeedPacket]) -> Void
    ) {
        var url = "\(GlobalController.iApiBaseUrl)/rt/sio2/?EIO=4&transport=polling"
        if let sid { url += "&sid=\(sid)" }
        var request = URLRequest(url: URL(string: url)!)
        // The server pings every 30 s, so a GET waiting in a session answers sooner; silent longer, the connection is
        // gone. The other requests answer at once.
        request.timeoutInterval = sid != nil && packets == nil ? 45 : 15
        request.setValue(G_USER_AGENT, forHTTPHeaderField: "User-Agent")
        if let packets {
            request.httpMethod = "POST"
            request.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(packets.joined(separator: "\u{1e}").utf8)
        }
        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            // Parsed here, off the main thread.
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let packets = ok ? data.map { Self.packets(in: $0) } : nil
            DispatchQueue.main.async {
                guard let self, id == self.feedID else { return }
                guard let packets else { return self.feedDropped() }
                then(packets)
            }
        }
        feedTask = task
        task.resume()
    }

    /// The session failed or the server ended it: the board says so, and the next tick opens a new one.
    private func feedDropped() {
        feedID += 1
        feedTask = nil
        feedState = .failed
        feedFailed = true
        livePlatforms = []
        show(fresh: false)
    }

    /// Ends the session; cancelling its waiting request ends it on the server too.
    private func closeFeed() {
        feedID += 1
        feedTask?.cancel()
        feedTask = nil
        feedState = .closed
        livePlatforms = []
    }

    /// Engine.IO separates a reply's packets with a record separator. Socket.IO's are Engine.IO's message, "4", and
    /// their own type: "2" an event, "1" leaving the namespace, "4" refusing it.
    private static func packets(in data: Data) -> [FeedPacket] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\u{1e}").map { packet in
            if packet.hasPrefix("0") {
                let open = try? JSONSerialization.jsonObject(with: Data(packet.dropFirst().utf8)) as? [String: Any]
                return (open?["sid"] as? String).map { .open(sid: $0) } ?? .other
            }
            if packet == "2" { return .ping }
            if packet == "1" || packet.hasPrefix("41") || packet.hasPrefix("44") { return .closed }
            if packet.hasPrefix(#"42["cack""#) { return .joined }
            // The vehicles' details and the service notices come too; the watch doesn't show them.
            guard packet.hasPrefix(#"42["tabs""#),
                  let event = try? JSONSerialization.jsonObject(with: Data(packet.dropFirst(2).utf8)) as? [Any],
                  event.count > 1, let platformsJson = event[1] as? [[String: Any]]
            else { return .other }
            var rows = [Connection]()
            var platforms = Set<Int>()
            for platformJson in platformsJson {
                guard let platform = platformJson["nastupiste"] as? Int, let stopId = platformJson["zastavka"] as? Int,
                      let tab = platformJson["tab"] as? [Any]
                else { continue }
                platforms.insert(platform)
                rows += tab.compactMap { row in
                    (row as? [String: Any]).flatMap { Connection(json: $0, platform: platform, stopId: stopId) }
                }
            }
            return .tabs(rows: rows, platforms: platforms)
        }
    }

    // MARK: IDS BK's departures and the trains

    private func load() {
        let stop = currentStop
        loadID += 1
        let id = loadID
        nextLoad = Date() + Self.refreshInterval
        pendingReplies = stop.stationId == nil ? 1 : 2
        replyFailed = false

        if let stationId = stop.stationId {
            let now = Date()
            let minutes = Calendar.current.component(.hour, from: now) * 60 + Calendar.current.component(.minute, from: now)
            let endpoint = "/mobile/v1/station/\(stationId)/timetable/\(actualDateString())/\(minutes)/1"
            // Off the main thread: the request waits up to 10 s for a session token.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let session = GlobalController.getSessionToken()
                // Without a session the server refuses; the next load, on the next tick, tries to start one again.
                guard !session.isEmpty else {
                    return DispatchQueue.main.async {
                        guard let self, id == self.loadID else { return }
                        self.nextLoad = .distantPast
                        self.received(id)
                    }
                }
                fetchBApi(endpoint: endpoint, type: RegionalConnectionsResponse.self, timeout: 15) { result in
                    guard let self else { return }
                    switch result {
                    case let .success(response):
                        if id == self.loadID {
                            let now = Date().timeIntervalSince1970
                            self.regional = liveRegionalDepartures(response, at: stop, now: now)
                        }
                    case let .failure(error):
                        // ponytail: the server rejects an expired session like a bad request, so a reply it refused
                        // drops the session that request used and the next load starts a new one; check the status
                        // code if that ever drops good sessions.
                        if !(error is URLError), GlobalController.sessionToken == session {
                            GlobalController.sessionToken = ""
                        }
                        if id == self.loadID { self.nextLoad = .distantPast }
                    }
                    // Failed, its last rows stay until the next tick retries: as on the iPhone, it only adds IDS BK's
                    // live data to DPB's board, which has the departures already.
                    self.received(id)
                }
            }
        }
        fetchTrains(at: stop, timeout: 15) { [weak self] result in
            guard let self, id == self.loadID else { return }
            switch result {
            case let .success(trains):
                self.trains = trains
            // Our API refuses while ŽSR has no live trains, at night too: where the station has a board, its own
            // train rows stand in, as on the iPhone.
            case let .failure(error) where !(error is URLError) && stop.hasBoard:
                self.trains = []
            // Unreachable, the last trains stay; where the station has a board, DPB's says whether the watch is online.
            case .failure where stop.hasBoard:
                break
            case .failure:
                self.replyFailed = true
            }
            self.received(id)
        }
    }

    /// A source of load `id` answered: shows the latest of each, a failed source's from its last load.
    private func received(_ id: Int) {
        guard id == loadID else { return }
        pendingReplies -= 1
        // Settled once every source answered, so a railway station doesn't look empty while its trains load.
        if pendingReplies == 0 {
            loadSettled = true
            lastLoadFailed = replyFailed
            if replyFailed { nextLoad = .distantPast }
        }
        show(fresh: true)
    }
}
