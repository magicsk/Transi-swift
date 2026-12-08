//
//  TripPlannerController.swift
//  Transi
//
//  Created by magic_sk on 10/02/2024.
//

import CoreLocation
import Foundation

struct RecentTripSearch: Codable, Equatable, Identifiable {
    let from: Stop
    let to: Stop
    let arrivalDeparture: ArrivalDeparture
    var arrivalDepartureDate: Date
    let arrivalDepartureCustomDate: Bool
    var trip: Trip?
    var tripSavedAt: Date?
    /// When it was searched; nil for searches saved before this was kept.
    var searchedAt: Date?
    /// Where the rider was then, for a search from or to their location; nil before this was kept.
    var location: StopGps?

    var id: String { "\(from.id):\(to.id)" }
    var cacheID: String {
        let dateID = arrivalDepartureCustomDate
            ? String(arrivalDepartureDate.timeIntervalSinceReferenceDate.bitPattern)
            : "now"
        return "\(id):\(arrivalDeparture.rawValue):\(dateID)"
    }

    private enum CodingKeys: String, CodingKey {
        case from
        case to
        case arrivalDeparture
        case arrivalDepartureDate
        case arrivalDepartureCustomDate
        case trip
        case tripSavedAt
        case searchedAt
        case location
    }

    init(
        from: Stop,
        to: Stop,
        arrivalDeparture: ArrivalDeparture = .departure,
        arrivalDepartureDate: Date = Date(),
        arrivalDepartureCustomDate: Bool = false,
        trip: Trip? = nil,
        tripSavedAt: Date? = nil,
        searchedAt: Date? = nil,
        location: StopGps? = nil
    ) {
        self.from = from
        self.to = to
        self.arrivalDeparture = arrivalDeparture
        self.arrivalDepartureDate = arrivalDepartureDate
        self.arrivalDepartureCustomDate = arrivalDepartureCustomDate
        self.trip = trip
        self.tripSavedAt = tripSavedAt
        self.searchedAt = searchedAt
        self.location = location
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        from = try container.decode(Stop.self, forKey: .from)
        to = try container.decode(Stop.self, forKey: .to)
        arrivalDeparture = try container.decodeIfPresent(
            ArrivalDeparture.self,
            forKey: .arrivalDeparture
        ) ?? .departure
        arrivalDepartureDate = try container.decodeIfPresent(
            Date.self,
            forKey: .arrivalDepartureDate
        ) ?? Date()
        arrivalDepartureCustomDate = try container.decodeIfPresent(
            Bool.self,
            forKey: .arrivalDepartureCustomDate
        ) ?? false
        trip = try container.decodeIfPresent(Trip.self, forKey: .trip)
        tripSavedAt = try container.decodeIfPresent(Date.self, forKey: .tripSavedAt)
        searchedAt = try container.decodeIfPresent(Date.self, forKey: .searchedAt)
        location = try container.decodeIfPresent(StopGps.self, forKey: .location)
    }

    /// A search earlier versions saved when it started that never found a journey. Results that only expired keep
    /// their save date; searches saved before `searchedAt` was kept can't be told apart and stay.
    var foundNothing: Bool { searchedAt != nil && tripSavedAt == nil }

    /// When it was searched, or for searches saved before that was kept, when its results were saved.
    var lastSearched: Date { searchedAt ?? tripSavedAt ?? .distantPast }

    /// Removed from the history at `removedAt` (by id) and not searched again since.
    func isRemoved(by removedAt: [String: Date]) -> Bool {
        guard let removed = removedAt[id] else { return false }
        return lastSearched <= removed
    }
}

class TripPlannerController: NSObject, ObservableObject, CLLocationManagerDelegate {
    private static let recentSearchLimit = 10
    private let recentSearchQueue = DispatchQueue(label: "eu.magicsk.Transi.recentSearches", qos: .utility)
    @Published var trip = Trip()
    @Published var from: Stop = .empty
    @Published var to: Stop = .empty
    @Published var arrivalDeparture: ArrivalDeparture = .departure
    @Published var arrivalDepartureDate = Date()
    @Published var arrivalDepartureCustomDate = false
    /// A restored search made for "Now" shows its saved time with its saved results, but the next search runs from now,
    /// not from that time.
    var restoredNowSearch = false
    /// When the current search ran; the date sheet can change `arrivalDepartureDate` before its results arrive.
    private var searchRanAt = Date()
    /// Where the rider was then: every page of a search walks from, or to, the same point.
    private var searchLocation: StopGps?
    /// The stops the online planners searched between in place of the rider's location or a place, while their results
    /// show; nil for an end that is a stop.
    @Published private(set) var stopsInPlace: (from: Stop?, to: Stop?) = (nil, nil)
    /// The local engine can't plan the current search: an end is a name it has no stop for, or a point with no stop
    /// within the walk limit. Its fallbacks then skip it, as they skip our server when that answered so.
    private var localCantPlan = false
    /// Our server, or the online planners, were asked for the current search's first page.
    private var serverAsked = false
    private var onlineAsked = false
    /// Every online planner request of the current search failed, as without a connection.
    private var onlineFailed = false
    /// The start the New trip page filled in; while From still has it and no destination is picked, the page is
    /// untouched and follows the setting.
    private var newTripFrom: Stop?
    /// The search running now, saved to the history once its first page finds journeys; one that finds none is never
    /// saved.
    private var pendingSearch: RecentTripSearch?

    private static func iApiFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Bratislava")
        formatter.dateFormat = format
        return formatter
    }

    private static let iApiDateFormatter = iApiFormatter("yyyy-MM-dd")
    private static let iApiTimeFormatter = iApiFormatter("HH:mm")
    @Published var loading: Bool = false
    @Published var loadingMore: Bool = false
    @Published var error: TripError?
    @Published private(set) var recentSearches = [RecentTripSearch]()

    enum FetchSource {
        case initial
        case moreRApi
        case moreIApi
    }

    private var nextRApiSearchDate: Date?
    private var nextIApiSearchDate: Date?
    private var nextOfflineSearchDate: Date?
    private var lastSearchDate = Date()
    private let searchGenerationLock = NSLock()
    private var searchGeneration = 0

    override init() {
        super.init()
        startNewTrip()
        loadSavedTrip()
    }

    func fetchTrip(source: FetchSource = .initial, recordSearch: Bool = true) {
        let selectedFrom = from
        let selectedTo = to

        if source == .initial {
            guard selectedFrom.name?.isEmpty == false, selectedTo.name?.isEmpty == false else {
                return
            }
        }

        if source == .initial {
            searchLocation = Self.currentLocation
            stopsInPlace = (nil, nil)
            localCantPlan = false
            serverAsked = false
            onlineAsked = false
            onlineFailed = false
            pendingSearch = nil
            // Not the previous search's results while this one loads, or after it found nothing.
            trip = Trip()
        }
        if source == .initial && recordSearch {
            if restoredNowSearch {
                restoredNowSearch = false
                arrivalDepartureCustomDate = false
            }
            if !arrivalDepartureCustomDate { arrivalDepartureDate = Date() }
            pendingSearch = currentSearch()
        }
        if source == .initial {
            searchRanAt = arrivalDepartureDate
        }

        let generation = generation(for: source)

        if source == .initial {
            // The local engine when it's on and has the newest timetables, with trains for the day, else our server
            // (which falls back to the local engine or the online APIs when it fails).
            let database = GlobalController.timetableDatabase
            let useLocal = database.plansOffline(on: arrivalDepartureDate)
            fetchOfflineTrip(from: selectedFrom, to: selectedTo, generation: generation, onServer: !useLocal)
            return
        }

        fetchOnlineTrip(source: source, from: selectedFrom, to: selectedTo, generation: generation)
    }

    private static var currentLocation: StopGps? {
        LocationProvider.lastLocation.map { StopGps(lon: $0.coordinate.longitude, lat: $0.coordinate.latitude) }
    }

    private func ends(from: Stop, to: Stop) -> TripEnds {
        TripEnds(from: from, to: to, location: searchLocation, stops: GlobalController.stopsListProvider.stops)
    }

    /// The R-API and I-API search. Returns false when a stop has no station, so nothing was fetched.
    @discardableResult
    private func fetchOnlineTrip(source: FetchSource, from selectedFrom: Stop, to selectedTo: Stop, generation: Int) -> Bool {
        let ends = ends(from: selectedFrom, to: selectedTo)
        guard let params = prepareFetchParameters(source: source, ends: ends) else { return false }
        if source == .initial { onlineAsked = true }
        let stops = GlobalController.stopsListProvider.stops

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }

            DispatchQueue.main.async {
                guard self.isCurrentSearch(generation) else { return }
                if source != .initial { self.loadingMore = true } else { self.loading = true }
            }

            #if DEBUG
            print("fetching trip from \(params.fromId) to \(params.toId)")
            #endif

            self.performFetches(
                requestBody: params.requestBody,
                iApiUrl: params.iApiUrl
            ) { rResult, iResult in

                self.handleFetchResults(
                    rResult: rResult,
                    iResult: iResult,
                    source: source,
                    from: selectedFrom,
                    to: selectedTo,
                    generation: generation,
                    stops: stops,
                    ends: ends
                )
            }
        }
        return true
    }

    /// A planner search by stop names and points, on our server (`s-` journeys) or the local engine (`o-` journeys).
    /// Both page the same way; a continuing page asks the source its first page came from.
    private func fetchOfflineTrip(
        from: Stop, to: Stop, generation: Int, append: Bool = false, onServer: Bool = false
    ) {
        let ends = ends(from: from, to: to)
        let searchDate: Date
        if append {
            guard !loadingMore, let nextDate = nextOfflineSearchDate else { return }
            searchDate = nextDate
            DispatchQueue.main.async {
                guard self.isCurrentSearch(generation) else { return }
                self.loadingMore = true
            }
        } else {
            searchDate = searchRanAt
            DispatchQueue.main.async {
                guard self.isCurrentSearch(generation) else { return }
                self.loading = true
                self.error = nil // Clear error on new search
            }
        }

        guard let fromEnd = ends.plannerFrom, let toEnd = ends.plannerTo else {
            DispatchQueue.main.async {
                guard self.isCurrentSearch(generation) else { return }
                if append { self.loadingMore = false } else { self.endSearchFindingNothing(.noJourneys) }
            }
            return
        }

        let maxTransfers = UserDefaults.standard.integer(forKey: Stored.tripMaxTransfers)
        let maxWalkDuration = UserDefaults.standard.integer(forKey: Stored.tripMaxWalkDuration)
        let arrivingAfter = append && arrivalDeparture == .arrival ? searchDate : nil

        let handleJourneys = { [weak self] (planned: [Journey]?) in
            guard let self = self else { return }

            DispatchQueue.main.async {
                guard self.isCurrentSearch(generation) else { return }
                guard let journeys = planned ?? (append ? [] : nil) else {
                    // The local engine can't plan these ends; our server can't either then, unless its timetables
                    // differ, but the online planners search from the nearest stop.
                    self.localCantPlan = true
                    if !self.serverAsked {
                        self.fetchOfflineTrip(from: from, to: to, generation: generation, onServer: true)
                    } else if self.onlineAsked
                        || !self.fetchOnlineTrip(source: .initial, from: from, to: to, generation: generation)
                    {
                        // They found nothing already, or can't search these ends. A failed connection isn't "no
                        // connections", which would wrongly suggest another time.
                        self.endSearchFindingNothing(self.onlineFailed ? .basic : .noJourneys)
                    }
                    return
                }
                self.loading = false
                self.loadingMore = false
                if append {
                    let existing = self.trip.journey ?? []
                    let existingSet = Set(existing)
                    let newJourneys = journeys.filter { !existingSet.contains($0) }
                    self.advanceOfflineSearchDate(after: searchDate, journeys: journeys, continuing: true)
                    guard !newJourneys.isEmpty else { return }
                    self.trip.journey = self.sortedOfflineJourneys(existing + newJourneys)
                    self.cacheTripForCurrentSearch(self.trip)
                } else if journeys.isEmpty {
                    self.endSearchFindingNothing(.noJourneys)
                } else {
                    self.error = nil // Clear any previous errors
                    self.stopsInPlace = (nil, nil)
                    self.advanceOfflineSearchDate(after: searchDate, journeys: journeys, continuing: false)
                    let newTrip = Trip(journey: self.sortedOfflineJourneys(journeys))
                    self.trip = newTrip
                    self.cacheTripForCurrentSearch(newTrip)
                }
            }
        }

        guard onServer else {
            GlobalController.timetableDatabase.queryOfflineTrip(
                from: fromEnd, to: toEnd, date: searchDate, arrivalDeparture: arrivalDeparture,
                maxTransfers: maxTransfers, maxWalkDuration: maxWalkDuration, arrivingAfter: arrivingAfter,
                continuing: append, completion: handleJourneys
            )
            return
        }

        let endpoint = Self.serverTripEndpoint(
            from: fromEnd, to: toEnd, date: searchDate, mode: arrivalDeparture, arrivingAfter: arrivingAfter,
            continuing: append
        )
        if !append { serverAsked = true }
        fetchMagicApi(endpoint: endpoint, type: ServerTrip.self, timeout: MAGIC_API_FALLBACK_TIMEOUT) { [weak self] result in
            guard let self, self.isCurrentSearch(generation) else { return }
            switch result {
            case let .success(serverTrip) where append || !serverTrip.journeys.isEmpty:
                handleJourneys(serverTrip.journeys)
            case .failure where append:
                self.loadingMore = false
            default:
                // A server that answered but can't plan the trip (a stop it can't resolve, no stop within the walk of
                // a point, a date past its timetables, an error reply, which doesn't decode) has the same timetables
                // as the local engine, so the online APIs go first. One that wasn't reached: the local engine when it
                // has timetables, else the online APIs.
                var serverAnswered = true
                if case let .failure(error) = result { serverAnswered = error is DecodingError }
                let localReady = GlobalController.timetableDatabase.isReady && !self.localCantPlan
                if localReady && !serverAnswered {
                    self.fetchOfflineTrip(from: from, to: to, generation: generation)
                } else if self.fetchOnlineTrip(source: .initial, from: from, to: to, generation: generation) {
                    break // Falls back to the local engine itself when it finds nothing.
                } else if localReady {
                    self.fetchOfflineTrip(from: from, to: to, generation: generation)
                } else {
                    self.endSearchFindingNothing(.noJourneys)
                }
            }
        }
    }

    /// Our server's trip search between the ends, with the user's transfer, walk and change settings.
    private static func serverTripEndpoint(
        from: OfflineTripEnd, to: OfflineTripEnd, date: Date, mode: ArrivalDeparture, arrivingAfter: Date? = nil,
        continuing: Bool = false
    ) -> String {
        func endItems(_ end: OfflineTripEnd, _ key: String) -> [URLQueryItem] {
            switch end {
            case let .stop(name):
                return [URLQueryItem(name: key, value: name)]
            case let .point(name, gps):
                return [
                    URLQueryItem(name: key, value: name),
                    // Plain decimals; a tenth of a meter is plenty.
                    URLQueryItem(name: "\(key)_lat", value: String(format: "%.6f", gps.lat)),
                    URLQueryItem(name: "\(key)_lon", value: String(format: "%.6f", gps.lon)),
                ]
            }
        }
        let defaults = UserDefaults.standard
        var query = URLComponents()
        query.queryItems = endItems(from, "from") + endItems(to, "to") + [
            URLQueryItem(name: "date", value: date.formatted(.iso8601)),
            URLQueryItem(name: "mode", value: mode.rawValue),
            URLQueryItem(name: "max_transfers", value: String(defaults.integer(forKey: Stored.tripMaxTransfers))),
            URLQueryItem(name: "max_walk", value: String(defaults.integer(forKey: Stored.tripMaxWalkDuration))),
            URLQueryItem(name: "min_change", value: String(defaults.integer(forKey: Stored.tripMinChangeDuration))),
        ] + (arrivingAfter.map { [URLQueryItem(name: "arriving_after", value: $0.formatted(.iso8601))] } ?? [])
            + (continuing ? [URLQueryItem(name: "continuing", value: "true")] : [])
        // URLComponents leaves "+" alone, which servers read as a space.
        return "/timetable/trip?\(query.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") ?? "")"
    }

    /// Start the next offline page where this page's search window ended, so no journey is
    /// skipped. A window widened for sparse service ends after its last journey. Like online
    /// paging, arrive-by pages move forward too: the next date is the lower bound of the next
    /// page's arrivals (the first page's covered up to the requested time), so its journeys
    /// list below. `journeys` have the planner's times, between the stops, as the dates do.
    private func advanceOfflineSearchDate(after searchDate: Date, journeys: [Journey], continuing: Bool) {
        let window = TimeInterval(OfflineRoutingEngine.searchWindowSeconds)
        let widestWindow = TimeInterval(OfflineRoutingEngine.maxSearchWindowSeconds)
        switch arrivalDeparture {
        case .departure:
            let latestDeparture = journeys.compactMap { $0.parts?.first?.startDeparture }.max()
            nextOfflineSearchDate = latestDeparture.map { max(searchDate + window, $0 + 1) }
                ?? searchDate + widestWindow
        case .arrival:
            let latestArrival = journeys.compactMap { $0.parts?.last?.endArrival }.max()
            if continuing {
                nextOfflineSearchDate = latestArrival.map { max(searchDate + window, $0) } ?? searchDate + widestWindow
            } else if let latestArrival, latestArrival > searchDate {
                nextOfflineSearchDate = latestArrival
            } else {
                nextOfflineSearchDate = searchDate
            }
        }
    }

    /// Arrive-by offline pages are cut by arrival time, so the list follows arrival too: a later page never lands
    /// above rows already shown.
    private func sortedOfflineJourneys(_ journeys: [Journey]) -> [Journey] {
        guard arrivalDeparture == .arrival else { return sortedJourneys(journeys) }
        return journeys.sorted {
            let lhs = $0.parts?.last?.endArrival ?? .distantFuture, rhs = $1.parts?.last?.endArrival ?? .distantFuture
            return lhs != rhs ? lhs < rhs : journeyStartDate($0) > journeyStartDate($1)
        }
    }

    private func sortedJourneys(_ journeys: [Journey]) -> [Journey] {
        journeys.sorted {
            journeyStartDate($0) < journeyStartDate($1)
        }
    }

    private func journeyStartDate(_ journey: Journey) -> Date {
        journey.parts?.first?.startDeparture ?? .distantFuture
    }

    private func prepareFetchParameters(source: FetchSource, ends: TripEnds) -> FetchParams? {
        let initialSearchDate = searchRanAt
        let isInitial = source == .initial

        guard let from = ends.fromStop, let to = ends.toStop, let params = Self.fetchParameters(
            from: from,
            to: to,
            rApiDate: isInitial ? initialSearchDate : nextRApiSearchDate ?? initialSearchDate,
            iApiDate: isInitial ? initialSearchDate : nextIApiSearchDate ?? initialSearchDate,
            arrivalDeparture: arrivalDeparture,
            includeRApi: isInitial || source == .moreRApi,
            includeIApi: isInitial || source == .moreIApi
        ) else { return nil }

        if isInitial {
            self.nextRApiSearchDate = initialSearchDate
            self.nextIApiSearchDate = initialSearchDate
        }
        return params
    }

    /// Builds the R-API body and I-API URL for a search with the user's transfer and walk settings. Nil when a stop
    /// has no station.
    private static func fetchParameters(
        from: Stop, to: Stop, rApiDate: Date, iApiDate: Date, arrivalDeparture: ArrivalDeparture,
        includeRApi: Bool, includeIApi: Bool
    ) -> FetchParams? {
        guard let fromId = from.stationId, let toId = to.stationId else { return nil }

        let maxTransfers = UserDefaults.standard.integer(forKey: Stored.tripMaxTransfers)
        let maxWalkDuration = UserDefaults.standard.integer(forKey: Stored.tripMaxWalkDuration)

        var requestBody: TripReq? = nil
        var iApiUrl: String? = nil

        if includeRApi {
            let searchDateFormatted = rApiDate.formatted(.iso8601)

            let searchFrom = (arrivalDeparture == .departure) ? searchDateFormatted : nil
            let searchTo = (arrivalDeparture == .arrival) ? searchDateFormatted : nil

            requestBody = TripReq(
                max_walk_duration: maxWalkDuration,
                max_transfers: maxTransfers,
                search_from_hours: arrivalDeparture == .arrival ? 2 : nil,
                search_to_hours: arrivalDeparture == .departure ? 2 : nil,
                search_from: searchFrom,
                search_to: searchTo,
                from_station_id: [fromId],
                to_station_id: [toId]
            )
        }

        if includeIApi {
            // Both in Bratislava time: the ISO date was UTC, a day behind just after midnight, and the time followed
            // the device's 12-hour setting.
            let searchDateFormatted = Self.iApiDateFormatter.string(from: iApiDate)
            let searchTime = Self.iApiTimeFormatter.string(from: iApiDate)

            var iApiEndpoint = URLComponents(string: "/ba/api/cepo")!
            iApiEndpoint.queryItems = [
                URLQueryItem(name: "v", value: "7"),
                URLQueryItem(name: "a", value: "g\(from.id)"),
                URLQueryItem(name: "b", value: "g\(to.id)"),
                URLQueryItem(name: "pd", value: searchDateFormatted),
                URLQueryItem(name: "pt", value: searchTime),
                URLQueryItem(name: "pa", value: arrivalDeparture == .arrival ? "1" : "0"),
                URLQueryItem(name: "pl", value: "1.0-4.0"),
                URLQueryItem(name: "pp", value: "0"),
                URLQueryItem(name: "pc", value: "0"),
                URLQueryItem(name: "format", value: "0"),
                URLQueryItem(name: "op", value: "Planner"),
            ]
            iApiUrl = iApiEndpoint.url?.absoluteString
        }

        return FetchParams(
            fromId: fromId,
            toId: toId,
            requestBody: requestBody,
            iApiUrl: iApiUrl
        )
    }

    private func performFetches(
        requestBody: TripReq?, iApiUrl: String?,
        completion: @escaping (RApiTrip?, IApiTripResponse?) -> Void
    ) {
        let group = DispatchGroup()
        var rApiResult: RApiTrip?
        var iApiResult: IApiTripResponse?

        if let requestBody = requestBody {
            group.enter()

            func fetchRApi(body: TripReq, isRetry: Bool) {
                do {
                    let jsonBody = try JSONEncoder().encode(body)
                    fetchRApiPost(
                        endpoint: "/mobile/v1/raptor/", jsonBody: jsonBody, type: RApiTrip.self
                    ) { result in
                        switch result {
                        case .success(let data):
                            let isEmpty = data.journey?.isEmpty ?? true

                            if isEmpty && !isRetry {
                                var newBody = body
                                var didChange = false

                                if newBody.search_from_hours == 2 {
                                    newBody.search_from_hours = 8
                                    didChange = true
                                }
                                if newBody.search_to_hours == 2 {
                                    newBody.search_to_hours = 8
                                    didChange = true
                                }

                                if didChange {
                                    #if DEBUG
                                print("rApi empty, retrying with 8 hours...")
                                #endif
                                    // This completion runs on main, and fetchRApiPost may wait for the session token.
                                    DispatchQueue.global(qos: .userInitiated).async {
                                        fetchRApi(body: newBody, isRetry: true)
                                    }
                                    return
                                }
                            }

                            rApiResult = data

                        case .failure(let err):
                            #if DEBUG
                            print("R-Api Error: \(err)")
                            #endif
                        }
                        group.leave()
                    }
                } catch {
                    #if DEBUG
                    print("Req Body Encode Error: \(error)")
                    #endif
                    group.leave()
                }
            }

            fetchRApi(body: requestBody, isRetry: false)
        }

        if let iApiUrl = iApiUrl {
            group.enter()
            fetchIApi(endpoint: iApiUrl, type: IApiTripResponse.self) { result in
                if case .success(let data) = result {
                    iApiResult = data
                } else if case .failure(let err) = result {
                    #if DEBUG
                    print("I-Api Error: \(err)")
                    #endif
                }
                group.leave()
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) {
            completion(rApiResult, iApiResult)
        }
    }

    /// Without the journeys with less time to change than the setting, which the online planners don't know; all of them
    /// when none has enough.
    private static func withTimeToChange(_ journeys: [Journey]) -> [Journey] {
        let minimum = UserDefaults.standard.integer(forKey: Stored.tripMinChangeDuration)
        let enough = journeys.filter { $0.transferBuffers().values.allSatisfy { $0.minutes >= minimum } }
        return enough.isEmpty ? journeys : enough
    }

    private func handleFetchResults(
        rResult: RApiTrip?, iResult: IApiTripResponse?, source: FetchSource,
        from: Stop, to: Stop, generation: Int, stops: [Stop], ends: TripEnds
    ) {
        let rJourneys = rResult?.journey ?? []
        let iJourneys = iResult?.journeys ?? []
        let mappedIJourneys = mapIApiToJourneys(iJourneys, stops: stops)
        // Each planner's on its own: the next page of one loads when its last journey shows.
        let newUnifiedJourneys = [mapRApiToJourneys(rJourneys), mappedIJourneys].flatMap(Self.withTimeToChange)

        DispatchQueue.main.async {
            guard self.isCurrentSearch(generation) else { return }

            if rResult != nil || source == .moreRApi {
                if let current = self.nextRApiSearchDate {
                    self.nextRApiSearchDate = current.addingTimeInterval(7200)
                }
            }

            if (iResult != nil || source == .moreIApi) && iJourneys.isEmpty {
                if let current = self.nextIApiSearchDate {
                    self.nextIApiSearchDate = current.addingTimeInterval(3600)
                }
            } else if let last = mappedIJourneys.last?.parts?.first?.startDeparture {
                self.nextIApiSearchDate = last.addingTimeInterval(60)
            }

            if source == .initial && rResult == nil && iResult == nil { self.onlineFailed = true }
            if source == .initial && newUnifiedJourneys.isEmpty && GlobalController.timetableDatabase.isReady
                && !self.localCantPlan
            {
                // The local engine never goes back online, so this ends there.
                self.fetchOfflineTrip(from: from, to: to, generation: generation)
                return
            }

            self.loading = false
            self.loadingMore = false

            if source == .initial && newUnifiedJourneys.isEmpty {
                // Every request failed: "no connections" would wrongly suggest another time.
                self.endSearchFindingNothing(rResult == nil && iResult == nil ? .basic : .noJourneys)
                return
            }

            if source == .initial {
                let uniqueJourneys = self.sortedJourneys(Array(Set(newUnifiedJourneys)))

                self.lastSearchDate = Date()
                self.stopsInPlace = ends.stopsInPlace

                let newTrip = Trip(journey: uniqueJourneys)
                self.trip = newTrip
                self.cacheTripForCurrentSearch(newTrip)


            } else {
                let combinedJourneys = (self.trip.journey ?? []) + newUnifiedJourneys
                let uniqueJourneys = self.sortedJourneys(Array(Set(combinedJourneys)))
                self.trip.journey = uniqueJourneys
                self.cacheTripForCurrentSearch(self.trip)
            }
        }
    }

    /// Ends a search whose first page found no journeys. On the iPhone a saved search's page goes back to its saved
    /// results and criteria, which page as before; without saved results it shows the Search button. The watch shows
    /// the error, not results from another time.
    private func endSearchFindingNothing(_ error: TripError) {
        loading = false
        loadingMore = false
        trip = Trip()
        #if os(iOS)
        let id = RecentTripSearch(from: from, to: to).id
        if let saved = recentSearches.first(where: { $0.id == id }), saved.trip != nil {
            showRecentSearch(saved)
        }
        #endif
        self.error = error
    }

    /// Journeys from `from` to `to` leaving around `date`, soonest first, for the followed trip's other connections.
    /// Leaves the planner's own search alone. The same sources as a new search: the offline planner when it is on,
    /// ready and has trains for the day, else our server, which walks to a place itself, else the online planners from
    /// and to the nearest stops. Call on the main thread; completes on it, with no journeys when nothing was found.
    func searchJourneys(from: Stop, to: Stop, at date: Date, completion: @escaping ([Journey]) -> Void) {
        let database = GlobalController.timetableDatabase
        let stops = GlobalController.stopsListProvider.stops
        let ends = TripEnds(from: from, to: to, location: Self.currentLocation, stops: stops)
        func soonestFirst(_ journeys: [Journey]) -> [Journey] {
            Array(Set(journeys)).sorted { ($0.parts?.first?.startDeparture ?? date) < ($1.parts?.first?.startDeparture ?? date) }
        }
        /// The local engine can't plan these ends.
        var offlineCantPlan = false
        /// `otherwise` runs when it can't plan these ends.
        func searchOffline(otherwise: (() -> Void)? = nil) {
            guard database.isReady, let from = ends.plannerFrom, let to = ends.plannerTo else {
                return otherwise.map { $0() } ?? completion([])
            }
            database.queryOfflineTrip(
                from: from,
                to: to,
                date: date,
                arrivalDeparture: .departure,
                maxTransfers: UserDefaults.standard.integer(forKey: Stored.tripMaxTransfers),
                maxWalkDuration: UserDefaults.standard.integer(forKey: Stored.tripMaxWalkDuration)
            ) { journeys in
                guard let journeys else {
                    offlineCantPlan = true
                    return otherwise.map { $0() } ?? completion([])
                }
                completion(soonestFirst(journeys))
            }
        }
        func searchOnline() {
            let params = ends.fromStop.flatMap { from in
                ends.toStop.flatMap { to in
                    Self.fetchParameters(
                        from: from, to: to, rApiDate: date, iApiDate: date, arrivalDeparture: .departure,
                        includeRApi: true, includeIApi: true
                    )
                }
            }
            // fetchRApiPost may wait for the session token, so start it off the main thread.
            DispatchQueue.global(qos: .userInitiated).async {
                self.performFetches(requestBody: params?.requestBody, iApiUrl: params?.iApiUrl) { rResult, iResult in
                    let journeys = soonestFirst(Self.withTimeToChange(
                        self.mapRApiToJourneys(rResult?.journey ?? [])
                            + self.mapIApiToJourneys(iResult?.journeys ?? [], stops: stops)
                    ))
                    DispatchQueue.main.async {
                        if journeys.isEmpty && !offlineCantPlan { searchOffline() } else { completion(journeys) }
                    }
                }
            }
        }
        func searchOnServer() {
            guard let from = ends.plannerFrom, let to = ends.plannerTo else { return searchOnline() }
            let endpoint = Self.serverTripEndpoint(from: from, to: to, date: date, mode: .departure)
            fetchMagicApi(endpoint: endpoint, type: ServerTrip.self, timeout: MAGIC_API_FALLBACK_TIMEOUT) { result in
                switch result {
                case let .success(serverTrip) where !serverTrip.journeys.isEmpty:
                    completion(soonestFirst(serverTrip.journeys))
                case let .failure(error) where !(error is DecodingError) && database.isReady && !offlineCantPlan:
                    // Not reached: the local engine has the same timetables.
                    searchOffline(otherwise: searchOnline)
                default:
                    searchOnline()
                }
            }
        }

        if database.plansOffline(on: date) {
            searchOffline(otherwise: searchOnServer)
        } else {
            searchOnServer()
        }
    }

    /// Loads every stop of an R-API leg and the delay in seconds of its trip's run on the road now, whatever
    /// the leg's date (nil when none is running).
    /// Call on the main thread; completes on it with nil stops when the leg has no trip id or the fetch fails.
    func fetchStops(for part: Part, completion: @escaping (_ stops: [PartStop]?, _ delaySeconds: Int?) -> Void) {
        guard let tripId = part.tripId else {
            completion(nil, nil)
            return
        }
        let stops = GlobalController.stopsListProvider.stops
        // fetchBApi may wait for the session token, so start it off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            fetchBApi(endpoint: "/mobile/v1/trip/\(tripId)/", type: BApiTrip.self) { result in
                guard case .success(let trip) = result else {
                    completion(nil, nil)
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let partStops = trip.partStops(for: part, stops: stops)
                    DispatchQueue.main.async {
                        completion(partStops, trip.tripDelay)
                    }
                }
            }
        }
    }

    func loadMoreTripsIfNeeded(_ journey: Journey) {
        let lastOfflineJourney = trip.journey?.last(where: { $0.id.hasPrefix("o-") || $0.id.hasPrefix("s-") })
        if journey.id == lastOfflineJourney?.id {
            #if DEBUG
            print("fetching more offline")
            #endif
            let generation = searchGenerationLock.withLock { searchGeneration }
            fetchOfflineTrip(from: from, to: to, generation: generation, append: true, onServer: journey.id.hasPrefix("s-"))
            return
        }

        let lastRJourney = trip.journey?.last(where: { $0.id.hasPrefix("r-") })
        let lastIJourney = trip.journey?.last(where: { $0.id.hasPrefix("i-") })

        if journey.id == lastRJourney?.id {
            #if DEBUG
            print("fetching more rApi")
            #endif
            fetchTrip(source: .moreRApi)
        }

        if journey.id == lastIJourney?.id {
            #if DEBUG
            print("fetching more iApi")
            #endif
            fetchTrip(source: .moreIApi)
        }
    }

    func fetchTripToActualStop() {
        if LocationProvider.lastLocation != nil {
            from = .actualLocation
        }
        to = GlobalController.virtualTable.currentStop
        fetchTrip()
    }

    func showRecentSearch(_ search: RecentTripSearch) {
        guard let index = recentSearches.firstIndex(where: { $0.id == search.id }) else { return }
        // Results kept past the setting while the app stayed open are searched again.
        if !Self.keepsResults(savedAt: recentSearches[index].tripSavedAt, sinceLaunch: true) {
            recentSearches[index].trip = nil
        }
        let search = recentSearches[index]
        from = search.from
        to = search.to
        arrivalDeparture = search.arrivalDeparture
        arrivalDepartureDate = search.arrivalDepartureDate
        arrivalDepartureCustomDate = true
        restoredNowSearch = !search.arrivalDepartureCustomDate
        if let cachedTrip = search.trip {
            _ = generation(for: .initial)
            pendingSearch = nil
            // Loading more of these results saves the search again, with this time.
            searchRanAt = search.arrivalDepartureDate
            searchLocation = search.location ?? Self.currentLocation
            trip = cachedTrip
            loading = false
            loadingMore = false
            error = nil
            preparePagination(for: cachedTrip)
        } else {
            // Its saved results expired, so a "Now" search looks again from now.
            if restoredNowSearch {
                restoredNowSearch = false
                arrivalDepartureCustomDate = false
                arrivalDepartureDate = Date()
            }
            fetchTrip(recordSearch: false)
        }
    }

    func currentSearchMatchesCriteria() -> Bool {
        let currentID = RecentTripSearch(from: from, to: to).id
        // The search running, or the last one that found nothing, until another replaces it.
        guard let search = pendingSearch?.id == currentID
            ? pendingSearch : recentSearches.first(where: { $0.id == currentID })
        else { return false }
        return search.arrivalDeparture == arrivalDeparture
            && (!arrivalDepartureCustomDate
                || search.arrivalDepartureDate == arrivalDepartureDate)
    }

    /// The search in the fields, as the history keeps it.
    private func currentSearch() -> RecentTripSearch {
        var savedFrom = from
        var savedTo = to
        savedFrom.score = nil
        savedTo.score = nil
        return RecentTripSearch(
            from: savedFrom,
            to: savedTo,
            arrivalDeparture: arrivalDeparture,
            arrivalDepartureDate: arrivalDepartureDate,
            arrivalDepartureCustomDate: arrivalDepartureCustomDate,
            searchedAt: Date(),
            location: [from, to].contains { $0.id == Stop.actualLocation.id } ? searchLocation : nil
        )
    }

    /// The newest of the recent searches, in place of the same pair's earlier one. The caller saves them.
    private func remember(_ search: RecentTripSearch) {
        recentSearches.removeAll { $0.id == search.id }
        recentSearches.insert(search, at: 0)
        recentSearches = Array(recentSearches.prefix(Self.recentSearchLimit))

        assert(
            recentSearches.first == search
                && recentSearches.count <= Self.recentSearchLimit
                && Set(recentSearches.map(\.id)).count == recentSearches.count
        )
    }

    /// Drops the search from the history and its storage. The watch drops its copy too, unless searched there since.
    func removeRecentSearch(id: RecentTripSearch.ID) {
        recentSearches.removeAll { $0.id == id }
        saveRecentSearches()
        let removedAt = Date()
        recentSearchQueue.async {
            let defaults = UserDefaults.standard
            var removed = Self.removedSearches
            removed[id] = removedAt
            // ponytail: the newest 20 removals; one older still on a watch that missed every sync since comes back.
            let newest = removed.sorted { $0.value > $1.value }.prefix(20)
            removed = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
            defaults.save(customObject: removed, forKey: Stored.tripRemovedSearches)
        }
    }

    #if os(watchOS)
    /// Adds the iPhone's recent searches to the watch's, newest first; a pair searched on both keeps the newer one. A
    /// search removed on the iPhone (`removedAt`, by id) goes unless the watch searched it again since.
    func mergeRecentSearches(_ others: [RecentTripSearch], removedAt: [String: Date]) {
        // Kept now, so a search the watch started before a removal isn't saved when its routes come.
        UserDefaults.standard.save(customObject: removedAt, forKey: Stored.tripRemovedSearches)
        // On the main thread like every change to the history, after the queue, so after the history loaded at launch.
        recentSearchQueue.async { DispatchQueue.main.async { self.merge(others, removedAt: removedAt) } }
    }

    private func merge(_ others: [RecentTripSearch], removedAt: [String: Date]) {
        var seen = Set<String>()
        // Searches saved before `searchedAt` was kept fall back to when their results were saved; without either
        // they go last, keeping their order.
        recentSearches = Array(
            (recentSearches + others).enumerated()
                .sorted {
                    let (a, b) = ($0.element.lastSearched, $1.element.lastSearched)
                    return a != b ? a > b : $0.offset < $1.offset
                }
                .map(\.element)
                .filter { !$0.foundNothing && !$0.isRemoved(by: removedAt) && seen.insert($0.id).inserted }
                .prefix(Self.recentSearchLimit)
        )
        saveRecentSearches()
    }
    #endif

    /// When each removed search was removed, by its id.
    private static var removedSearches: [String: Date] {
        UserDefaults.standard.retrieve(object: [String: Date].self, forKey: Stored.tripRemovedSearches) ?? [:]
    }

    /// Saves the history as it is now. It changes on the main thread only and is saved in that order.
    private func saveRecentSearches() {
        let searches = recentSearches
        recentSearchQueue.async {
            UserDefaults.standard.save(customObject: searches, forKey: Stored.tripRecentSearches)
        }
    }

    private func cacheTripForCurrentSearch(_ trip: Trip) {
        let currentID = RecentTripSearch(from: from, to: to, trip: nil).id
        if let search = pendingSearch, search.id == currentID {
            // Not a search started before its pair was removed, or before a newer search of it came from the iPhone;
            // its results show but aren't saved, nor are their next pages.
            let savedLater = recentSearches.first { $0.id == currentID }.map { $0.lastSearched > search.lastSearched }
            guard !search.isRemoved(by: Self.removedSearches), savedLater != true else { return }
            pendingSearch = nil
            remember(search)
        }
        guard let index = recentSearches.firstIndex(where: { $0.id == currentID }) else { return }
        recentSearches[index].trip = trip
        // A "Now" search redone later is saved with the time it ran at, which it shows when restored.
        if !recentSearches[index].arrivalDepartureCustomDate {
            recentSearches[index].arrivalDepartureDate = searchRanAt
        }
        // A search from or to the current location, run again from where the rider is now.
        if [from, to].contains(where: { $0.id == Stop.actualLocation.id }) {
            recentSearches[index].location = searchLocation
        }
        let savedAt = Date()
        recentSearches[index].tripSavedAt = savedAt
        let searches = recentSearches
        let cacheID = searches[index].cacheID
        recentSearchQueue.async {
            UserDefaults.standard.removeObject(forKey: Stored.trip)
            UserDefaults.standard.save(customObject: searches, forKey: Stored.tripRecentSearches)
            UserDefaults.standard.set(cacheID, forKey: Stored.tripSearchID)
        }
        assert(recentSearches[index].trip == trip)
    }

    private func preparePagination(for trip: Trip) {
        let journeys = trip.journey
        let online = journeys?.contains { $0.id.hasPrefix("r-") || $0.id.hasPrefix("i-") } == true
        stopsInPlace = online ? ends(from: from, to: to).stopsInPlace : (nil, nil)
        nextRApiSearchDate = journeys?
            .last(where: { $0.id.hasPrefix("r-") })?
            .parts?.first?.startDeparture.addingTimeInterval(60)
        nextIApiSearchDate = journeys?
            .last(where: { $0.id.hasPrefix("i-") })?
            .parts?.first?.startDeparture.addingTimeInterval(60)
        nextOfflineSearchDate = nil
        let offlineJourneys = journeys?.filter { $0.id.hasPrefix("o-") || $0.id.hasPrefix("s-") } ?? []
        if !offlineJourneys.isEmpty {
            advanceOfflineSearchDate(after: searchRanAt, journeys: offlineJourneys, continuing: false)
        }
    }

    private func generation(for source: FetchSource) -> Int {
        searchGenerationLock.withLock {
            if source == .initial { searchGeneration += 1 }
            return searchGeneration
        }
    }

    private func isCurrentSearch(_ generation: Int) -> Bool {
        searchGenerationLock.withLock { generation == searchGeneration }
    }

    /// The New trip page: from the start chosen in Settings, to a destination still to pick, leaving now.
    func startNewTrip() {
        _ = generation(for: .initial)
        pendingSearch = nil
        from = Self.newTripStart
        newTripFrom = from
        to = .empty
        arrivalDeparture = .departure
        arrivalDepartureDate = Date()
        arrivalDepartureCustomDate = false
        restoredNowSearch = false
        trip = Trip()
        loading = false
        loadingMore = false
        error = nil
        stopsInPlace = (nil, nil)
    }

    /// The untouched New trip page's start, after the setting or the favorites changed. A page with a destination or
    /// another start picked keeps them; the first location fix fills in a start still waiting for one.
    func newTripStartChanged() {
        guard to == .empty, from == newTripFrom || newTripFrom == .empty && from == .actualLocation else { return }
        from = Self.newTripStart
        newTripFrom = from
    }

    /// Back on the New trip page when the open search's results are older than the save setting, as after the app
    /// waited in the background for a day.
    func startNewTripIfResultsExpired() {
        let id = RecentTripSearch(from: from, to: to).id
        guard let index = recentSearches.firstIndex(where: { $0.id == id }), recentSearches[index].trip != nil,
            !Self.keepsResults(savedAt: recentSearches[index].tripSavedAt, sinceLaunch: true)
        else { return }
        recentSearches[index].trip = nil
        startNewTrip()
    }

    /// The favorite stop chosen in Settings while it is one, else the current location once there is one. Settings
    /// lists the same stops.
    private static var newTripStart: Stop {
        let id = UserDefaults.standard.integer(forKey: Stored.tripStartStopId)
        if id > 0, GlobalController.stopsListProvider.favoriteStopIds.contains(id),
            let stop = GlobalController.stopsListProvider.unmodifiedStops.first(where: { $0.id == id && $0.stationId != nil })
        {
            return stop
        }
        // Without a location yet, the first fix fills it in.
        return LocationProvider.lastLocation == nil ? .empty : .actualLocation
    }

    /// Whether results saved then are still kept, by the setting. "Until app restart" keeps those saved `sinceLaunch`.
    private static func keepsResults(savedAt: Date?, sinceLaunch: Bool) -> Bool {
        let saveDuration = UserDefaults.standard.integer(forKey: Stored.tripSaveDuration)
        switch saveDuration {
        case -1: return true
        case 0: return sinceLaunch
        default: return savedAt.map { Date().timeIntervalSince($0) < Double(saveDuration) * 3600 } == true
        }
    }

    /// Loads the recent searches, without the results kept for less long than the setting.
    func loadSavedTrip() {
        recentSearchQueue.async {
            let defaults = UserDefaults.standard
            func canRestore(_ savedAt: Date?) -> Bool { Self.keepsResults(savedAt: savedAt, sinceLaunch: false) }
            let removed = Self.removedSearches
            var searches = Array((defaults.retrieve(
                object: [RecentTripSearch].self, forKey: Stored.tripRecentSearches
            ) ?? []).filter { !$0.foundNothing && !$0.isRemoved(by: removed) }.prefix(Self.recentSearchLimit))
            for index in searches.indices where !canRestore(searches[index].tripSavedAt) {
                searches[index].trip = nil
            }
            let savedCacheID = defaults.string(forKey: Stored.tripSearchID)
            let legacySavedAt = Date(timeIntervalSince1970: defaults.double(forKey: Stored.tripSearchTimestamp))
            if let index = searches.firstIndex(where: { $0.cacheID == savedCacheID }),
                searches[index].tripSavedAt == nil, canRestore(legacySavedAt),
                let legacyTrip = defaults.retrieve(object: Trip.self, forKey: Stored.trip)
            {
                searches[index].trip = legacyTrip
                searches[index].tripSavedAt = legacySavedAt
            }
            let savedSearches = searches
            DispatchQueue.main.async {
                // Searches saved before the history loaded are newer; they were saved without it.
                let newer = self.recentSearches
                let older = savedSearches.filter { saved in !newer.contains { $0.id == saved.id } }
                self.recentSearches = Array((newer + older).prefix(Self.recentSearchLimit))
                if !newer.isEmpty { self.saveRecentSearches() }
            }
        }
    }

    public func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard locations.last != nil else { return }
        DispatchQueue.main.async {
            if self.from == .empty { self.from = .actualLocation }
        }
    }
}

/// What a search runs between. Our server and the offline planner take the rider's location or a place as a point and
/// walk from or to it themselves; the online planners only take stops, so they search between the stops nearest the
/// points, without a walk.
struct TripEnds {
    /// As picked: the current location or a place, or a stop.
    let from, to: Stop
    /// Where the current location or place is; nil for a stop, or the current location before a fix.
    let fromPoint, toPoint: StopGps?
    /// What the online planners search between: the stop nearest a point, the stop itself otherwise. Nil for the
    /// current location before a fix.
    let fromStop, toStop: Stop?

    /// What our server and the offline planner search between; nil for the current location before a fix.
    var plannerFrom: OfflineTripEnd? { Self.plannerEnd(from, fromPoint) }
    var plannerTo: OfflineTripEnd? { Self.plannerEnd(to, toPoint) }

    /// The stops the online planners search between in place of points.
    var stopsInPlace: (from: Stop?, to: Stop?) {
        (from.isPoint ? fromStop : nil, to.isPoint ? toStop : nil)
    }

    private static func plannerEnd(_ stop: Stop, _ point: StopGps?) -> OfflineTripEnd? {
        guard stop.isPoint else { return stop.name.map { .stop(name: $0) } }
        return point.map { .point(name: stop.plannerName ?? "", gps: $0) }
    }
}

extension TripEnds {
    /// `location` is the rider's. Railway stations outside IDS BK have no station id: the online planners don't know
    /// them, so they are never the nearest stop.
    init(from: Stop, to: Stop, location: StopGps?, stops: [Stop]) {
        let plannable = stops.filter { $0.id > 0 && $0.stationId != nil }
        func resolve(_ stop: Stop) -> (point: StopGps?, stop: Stop?) {
            guard stop.isPoint else { return (nil, stop) }
            let point = stop.id == Stop.actualLocation.id ? location : stop.gps
            guard let point else { return (nil, nil) }
            let location = CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon)
            return (point, plannable.min { $0.distance(to: location) < $1.distance(to: location) })
        }
        let (start, end) = (resolve(from), resolve(to))
        self.init(from: from, to: to, fromPoint: start.point, toPoint: end.point, fromStop: start.stop, toStop: end.stop)
    }
}
