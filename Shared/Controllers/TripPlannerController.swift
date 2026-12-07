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
    }

    init(
        from: Stop,
        to: Stop,
        arrivalDeparture: ArrivalDeparture = .departure,
        arrivalDepartureDate: Date = Date(),
        arrivalDepartureCustomDate: Bool = false,
        trip: Trip? = nil,
        tripSavedAt: Date? = nil,
        searchedAt: Date? = nil
    ) {
        self.from = from
        self.to = to
        self.arrivalDeparture = arrivalDeparture
        self.arrivalDepartureDate = arrivalDepartureDate
        self.arrivalDepartureCustomDate = arrivalDepartureCustomDate
        self.trip = trip
        self.tripSavedAt = tripSavedAt
        self.searchedAt = searchedAt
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

        if source == .initial && recordSearch {
            if restoredNowSearch {
                restoredNowSearch = false
                arrivalDepartureCustomDate = false
            }
            if !arrivalDepartureCustomDate { arrivalDepartureDate = Date() }
            rememberCurrentSearch()
        }
        if source == .initial {
            searchRanAt = arrivalDepartureDate
            searchLocation = Self.currentLocation
        }

        let generation = generation(for: source)

        if source == .initial,
            let walk = ends(from: selectedFrom, to: selectedTo).directWalk(arrivalDepartureDate, arrivalDeparture)
        {
            loading = false
            loadingMore = false
            error = nil
            trip = Trip(journey: [walk])
            cacheTripForCurrentSearch(trip)
            return
        }

        if source == .initial {
            // The local engine when it's on and has the newest timetables, with trains for the day, else our server
            // (which falls back to the local engine or the online APIs when it fails).
            let database = GlobalController.timetableDatabase
            let useLocal = UserDefaults.standard.bool(forKey: Stored.offlineTripPlanner) && database.isReady
                && database.isLatest && database.coversTrains(on: arrivalDepartureDate)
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

    /// A planner search by stop names, on our server (`s-` journeys) or the local engine (`o-` journeys). Both page
    /// the same way; a continuing page asks the source its first page came from. `headStart`: see `TripEnds`.
    private func fetchOfflineTrip(
        from: Stop, to: Stop, generation: Int, append: Bool = false, onServer: Bool = false, headStart: Bool = true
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
            searchDate = offlineSearchDate(ends, headStart: headStart)
            DispatchQueue.main.async {
                guard self.isCurrentSearch(generation) else { return }
                self.loading = true
                self.error = nil // Clear error on new search
            }
        }

        let resolvedFromName = ends.from.name ?? ""
        let resolvedToName = ends.to.name ?? ""

        if resolvedFromName.isEmpty || resolvedToName.isEmpty {
            DispatchQueue.main.async {
                self.loading = false
                self.loadingMore = false
                if !append { self.error = .noJourneys }
            }
            return
        }

        let maxTransfers = UserDefaults.standard.integer(forKey: Stored.tripMaxTransfers)
        let maxWalkDuration = UserDefaults.standard.integer(forKey: Stored.tripMaxWalkDuration)
        let arrivingAfter = append && arrivalDeparture == .arrival ? searchDate : nil

        let handleJourneys = { [weak self] (journeys: [Journey]) in
            guard let self = self else { return }

            DispatchQueue.main.async {
                guard self.isCurrentSearch(generation) else { return }
                self.loading = false
                self.loadingMore = false
                let found = journeys.map(ends.addingWalks)
                if append {
                    let existing = self.trip.journey ?? []
                    let existingSet = Set(existing)
                    let newJourneys = found.filter { !existingSet.contains($0) }
                    self.advanceOfflineSearchDate(after: searchDate, journeys: journeys, continuing: true, ends: ends)
                    guard !newJourneys.isEmpty else { return }
                    self.trip.journey = self.sortedOfflineJourneys(existing + newJourneys)
                    self.cacheTripForCurrentSearch(self.trip)
                } else if journeys.isEmpty {
                    self.trip = Trip()
                    self.error = .noJourneys
                } else {
                    let inTime = ends.inTime(found, self.searchRanAt, self.arrivalDeparture)
                    if inTime.isEmpty, searchDate < self.offlineSearchDate(ends, headStart: false) {
                        // Only journeys that have left the rider behind: search from when they reach the nearest stop.
                        self.fetchOfflineTrip(
                            from: from, to: to, generation: generation, onServer: onServer, headStart: false
                        )
                        return
                    }
                    self.error = nil // Clear any previous errors
                    self.advanceOfflineSearchDate(after: searchDate, journeys: journeys, continuing: false, ends: ends)
                    let newTrip = Trip(journey: self.sortedOfflineJourneys(inTime.isEmpty ? found : inTime))
                    self.trip = newTrip
                    self.cacheTripForCurrentSearch(newTrip)
                }
            }
        }

        guard onServer else {
            GlobalController.timetableDatabase.queryOfflineTrip(
                fromName: resolvedFromName, toName: resolvedToName, date: searchDate, arrivalDeparture: arrivalDeparture,
                maxTransfers: maxTransfers, maxWalkDuration: maxWalkDuration, arrivingAfter: arrivingAfter,
                completion: handleJourneys
            )
            return
        }

        var query = URLComponents()
        query.queryItems = [
            URLQueryItem(name: "from", value: resolvedFromName),
            URLQueryItem(name: "to", value: resolvedToName),
            URLQueryItem(name: "date", value: searchDate.formatted(.iso8601)),
            URLQueryItem(name: "mode", value: arrivalDeparture.rawValue),
            URLQueryItem(name: "max_transfers", value: String(maxTransfers)),
            URLQueryItem(name: "max_walk", value: String(maxWalkDuration)),
            URLQueryItem(
                name: "min_change", value: String(UserDefaults.standard.integer(forKey: Stored.tripMinChangeDuration))
            ),
        ] + (arrivingAfter.map { [URLQueryItem(name: "arriving_after", value: $0.formatted(.iso8601))] } ?? [])
            + (append ? [URLQueryItem(name: "continuing", value: "true")] : [])
        // URLComponents leaves "+" alone, which servers read as a space.
        let encodedQuery = query.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") ?? ""
        fetchMagicApi(endpoint: "/timetable/trip?\(encodedQuery)", type: ServerTrip.self, timeout: MAGIC_API_FALLBACK_TIMEOUT) { [weak self] result in
            guard let self, self.isCurrentSearch(generation) else { return }
            switch result {
            case let .success(serverTrip) where append || !serverTrip.journeys.isEmpty:
                handleJourneys(serverTrip.journeys)
            case .failure where append:
                self.loadingMore = false
            default:
                // A server that answered but can't plan the trip (a stop it can't resolve, a date past its timetables,
                // an error reply, which doesn't decode) has the same timetables as the local engine, so the online APIs
                // go first. One that wasn't reached: the local engine when it has timetables, else the online APIs.
                var serverAnswered = true
                if case let .failure(error) = result { serverAnswered = error is DecodingError }
                let localReady = GlobalController.timetableDatabase.isReady
                if localReady && !serverAnswered {
                    self.fetchOfflineTrip(from: from, to: to, generation: generation)
                } else if self.fetchOnlineTrip(source: .initial, from: from, to: to, generation: generation) {
                    break // Falls back to the local engine itself when it finds nothing.
                } else if localReady {
                    self.fetchOfflineTrip(from: from, to: to, generation: generation)
                } else {
                    self.loading = false
                    self.error = .noJourneys
                }
            }
        }
    }

    /// When the current search, by stop names, starts.
    private func offlineSearchDate(_ ends: TripEnds, headStart: Bool = true) -> Date {
        let maxWalk = TimeInterval(UserDefaults.standard.integer(forKey: Stored.tripMaxWalkDuration) * 60)
        return ends.searchDate(searchRanAt, arrivalDeparture)
            - (headStart && arrivalDeparture == .departure ? ends.headStart(maxWalk: maxWalk) : 0)
    }

    /// Start the next offline page where this page's search window ended, so no journey is
    /// skipped. A window widened for sparse service ends after its last journey. Like online
    /// paging, arrive-by pages move forward too: the next date is the lower bound of the next
    /// page's arrivals (the first page's covered up to the requested time), so its journeys
    /// list below. `journeys` have the planner's times, between the stops, as the dates do.
    private func advanceOfflineSearchDate(
        after searchDate: Date, journeys: [Journey], continuing: Bool, ends: TripEnds
    ) {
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
                nextOfflineSearchDate = searchDate - ends.lateArrivals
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
        let initialSearchDate = ends.searchDate(searchRanAt, arrivalDeparture)
        let isInitial = source == .initial

        guard let params = Self.fetchParameters(
            from: ends.from,
            to: ends.to,
            rApiDate: isInitial ? initialSearchDate : nextRApiSearchDate ?? initialSearchDate,
            iApiDate: isInitial ? initialSearchDate : nextIApiSearchDate ?? initialSearchDate,
            arrivalDeparture: arrivalDeparture,
            includeRApi: isInitial || source == .moreRApi,
            includeIApi: isInitial || source == .moreIApi
        ) else { return nil }

        if isInitial {
            self.nextRApiSearchDate = initialSearchDate - (arrivalDeparture == .arrival ? ends.lateArrivals : 0)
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
        let newUnifiedJourneys = [mapRApiToJourneys(rJourneys), mappedIJourneys]
            .flatMap(Self.withTimeToChange).map(ends.addingWalks)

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

            if source == .initial && newUnifiedJourneys.isEmpty && GlobalController.timetableDatabase.isReady {
                // The local engine never goes back online, so this ends there.
                self.fetchOfflineTrip(from: from, to: to, generation: generation)
                return
            }

            self.loading = false
            self.loadingMore = false

            if source == .initial && newUnifiedJourneys.isEmpty {
                self.trip = Trip()
                // Every request failed: "no connections" would wrongly suggest another time.
                self.error = rResult == nil && iResult == nil ? .basic : .noJourneys
                return
            }

            if source == .initial {

                let inTime = ends.inTime(newUnifiedJourneys, self.searchRanAt, self.arrivalDeparture)
                let uniqueJourneys = self.sortedJourneys(Array(Set(inTime.isEmpty ? newUnifiedJourneys : inTime)))

                self.lastSearchDate = Date()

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

    /// Journeys from `from` to `to` leaving around `date`, soonest first, for the followed trip's other connections.
    /// Leaves the planner's own search alone. Online (R-API and I-API) unless the offline planner is on, ready and has
    /// trains for the day; falls back to the offline timetables when the online search finds nothing and they are ready.
    /// Call on the main thread; completes on it, with no journeys when nothing was found.
    func searchJourneys(from: Stop, to: Stop, at date: Date, completion: @escaping ([Journey]) -> Void) {
        let database = GlobalController.timetableDatabase
        let stops = GlobalController.stopsListProvider.stops
        let ends = TripEnds(from: from, to: to, location: Self.currentLocation, stops: stops)
        let searchDate = ends.searchDate(date, .departure)
        func soonestFirst(_ journeys: [Journey]) -> [Journey] {
            Array(Set(journeys.map(ends.addingWalks)))
                .sorted { ($0.parts?.first?.startDeparture ?? date) < ($1.parts?.first?.startDeparture ?? date) }
        }
        func searchOffline() {
            database.queryOfflineTrip(
                fromName: ends.from.name ?? "",
                toName: ends.to.name ?? "",
                date: searchDate,
                arrivalDeparture: .departure,
                maxTransfers: UserDefaults.standard.integer(forKey: Stored.tripMaxTransfers),
                maxWalkDuration: UserDefaults.standard.integer(forKey: Stored.tripMaxWalkDuration)
            ) { completion(soonestFirst($0)) }
        }
        func finish(_ journeys: [Journey]) {
            if journeys.isEmpty && database.isReady { searchOffline() } else { completion(journeys) }
        }

        if UserDefaults.standard.bool(forKey: Stored.offlineTripPlanner) && database.isReady
            && database.coversTrains(on: date) {
            searchOffline()
            return
        }
        let params = Self.fetchParameters(
            from: ends.from, to: ends.to, rApiDate: searchDate, iApiDate: searchDate, arrivalDeparture: .departure,
            includeRApi: true, includeIApi: true
        )

        // fetchRApiPost may wait for the session token, so start it off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            self.performFetches(requestBody: params?.requestBody, iApiUrl: params?.iApiUrl) { rResult, iResult in
                let journeys = soonestFirst(Self.withTimeToChange(
                    self.mapRApiToJourneys(rResult?.journey ?? [])
                        + self.mapIApiToJourneys(iResult?.journeys ?? [], stops: stops)
                ))
                DispatchQueue.main.async { finish(journeys) }
            }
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
        guard let search = recentSearches.first(where: { $0.id == search.id }) else { return }
        from = search.from
        to = search.to
        arrivalDeparture = search.arrivalDeparture
        arrivalDepartureDate = search.arrivalDepartureDate
        arrivalDepartureCustomDate = true
        restoredNowSearch = !search.arrivalDepartureCustomDate
        if let cachedTrip = search.trip {
            _ = generation(for: .initial)
            // Loading more of these results saves the search again, with this time.
            searchRanAt = search.arrivalDepartureDate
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
        guard let search = recentSearches.first(where: { $0.id == currentID }) else {
            return false
        }
        return search.arrivalDeparture == arrivalDeparture
            && (!arrivalDepartureCustomDate
                || search.arrivalDepartureDate == arrivalDepartureDate)
    }

    private func rememberCurrentSearch() {
        guard from.name?.isEmpty == false, to.name?.isEmpty == false else { return }

        var savedFrom = from
        var savedTo = to
        savedFrom.score = nil
        savedTo.score = nil
        let search = RecentTripSearch(
            from: savedFrom,
            to: savedTo,
            arrivalDeparture: arrivalDeparture,
            arrivalDepartureDate: arrivalDepartureDate,
            arrivalDepartureCustomDate: arrivalDepartureCustomDate,
            searchedAt: Date()
        )

        recentSearches.removeAll { $0.id == search.id }
        recentSearches.insert(search, at: 0)
        recentSearches = Array(recentSearches.prefix(Self.recentSearchLimit))
        let searches = recentSearches
        recentSearchQueue.async {
            UserDefaults.standard.removeObject(forKey: Stored.trip)
            UserDefaults.standard.save(customObject: searches, forKey: Stored.tripRecentSearches)
        }

        assert(
            recentSearches.first == search
                && recentSearches.count <= Self.recentSearchLimit
                && Set(recentSearches.map(\.id)).count == recentSearches.count
        )
    }

    #if os(watchOS)
    /// Adds the iPhone's recent searches to the watch's, newest first; a pair searched on both keeps the newer one.
    func mergeRecentSearches(_ others: [RecentTripSearch]) {
        recentSearchQueue.async {
            let defaults = UserDefaults.standard
            let own = defaults.retrieve(object: [RecentTripSearch].self, forKey: Stored.tripRecentSearches) ?? []
            var seen = Set<String>()
            // Searches saved before `searchedAt` was kept fall back to when their results were saved; without either
            // they go last, keeping their order.
            let merged = Array(
                (own + others).enumerated()
                    .sorted {
                        let (a, b) = ($0.element.searchedAt ?? $0.element.tripSavedAt ?? .distantPast,
                                      $1.element.searchedAt ?? $1.element.tripSavedAt ?? .distantPast)
                        return a != b ? a > b : $0.offset < $1.offset
                    }
                    .map(\.element)
                    .filter { seen.insert($0.id).inserted }
                    .prefix(Self.recentSearchLimit)
            )
            defaults.save(customObject: merged, forKey: Stored.tripRecentSearches)
            DispatchQueue.main.async { self.recentSearches = merged }
        }
    }
    #endif

    private func cacheTripForCurrentSearch(_ trip: Trip) {
        let currentID = RecentTripSearch(from: from, to: to, trip: nil).id
        guard let index = recentSearches.firstIndex(where: { $0.id == currentID }) else { return }
        recentSearches[index].trip = trip
        // A "Now" search redone later is saved with the time it ran at, which it shows when restored.
        if !recentSearches[index].arrivalDepartureCustomDate {
            recentSearches[index].arrivalDepartureDate = searchRanAt
        }
        let savedAt = Date()
        recentSearches[index].tripSavedAt = savedAt
        let searches = recentSearches
        let cacheID = searches[index].cacheID
        recentSearchQueue.async {
            UserDefaults.standard.save(customObject: searches, forKey: Stored.tripRecentSearches)
            UserDefaults.standard.set(cacheID, forKey: Stored.tripSearchID)
        }
        assert(recentSearches[index].trip == trip)
    }

    private func preparePagination(for trip: Trip) {
        searchLocation = TripEnds.location(of: trip, from: from, to: to)
        let ends = ends(from: from, to: to)
        let journeys = trip.journey?.map(ends.planned)
        nextRApiSearchDate = journeys?
            .last(where: { $0.id.hasPrefix("r-") })?
            .parts?.first?.startDeparture.addingTimeInterval(60)
        nextIApiSearchDate = journeys?
            .last(where: { $0.id.hasPrefix("i-") })?
            .parts?.first?.startDeparture.addingTimeInterval(60)
        nextOfflineSearchDate = nil
        let offlineJourneys = journeys?.filter { $0.id.hasPrefix("o-") || $0.id.hasPrefix("s-") } ?? []
        if !offlineJourneys.isEmpty {
            advanceOfflineSearchDate(
                after: offlineSearchDate(ends), journeys: offlineJourneys, continuing: false, ends: ends
            )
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

    func loadSavedTrip() {
        let generation = searchGenerationLock.withLock { searchGeneration }
        recentSearchQueue.async {
            let defaults = UserDefaults.standard
            let saveDuration = defaults.integer(forKey: Stored.tripSaveDuration)
            let now = Date()
            func canRestore(_ savedAt: Date?) -> Bool {
                saveDuration == -1 || (saveDuration > 0 && savedAt.map {
                    now.timeIntervalSince($0) < Double(saveDuration) * 3600
                } == true)
            }
            var searches = Array((defaults.retrieve(
                object: [RecentTripSearch].self, forKey: Stored.tripRecentSearches
            ) ?? []).prefix(Self.recentSearchLimit))
            for index in searches.indices where !canRestore(searches[index].tripSavedAt) {
                searches[index].trip = nil
            }
            let savedCacheID = defaults.string(forKey: Stored.tripSearchID)
            let legacySavedAt = Date(timeIntervalSince1970: defaults.double(forKey: Stored.tripSearchTimestamp))
            let legacyTrip = canRestore(legacySavedAt)
                ? defaults.retrieve(object: Trip.self, forKey: Stored.trip) : nil
            if let index = searches.firstIndex(where: { $0.cacheID == savedCacheID }),
                searches[index].tripSavedAt == nil, let legacyTrip
            {
                searches[index].trip = legacyTrip
                searches[index].tripSavedAt = legacySavedAt
            }
            let restoredSearch = searches.first(where: { $0.cacheID == savedCacheID }) ?? searches.first
            let savedSearches = searches
            DispatchQueue.main.async {
                guard self.isCurrentSearch(generation) else { return }
                self.recentSearches = savedSearches
                guard self.to == .empty,
                    self.from == .empty || self.from == .actualLocation
                else { return }
                if let restoredSearch {
                    self.from = restoredSearch.from
                    self.to = restoredSearch.to
                    self.arrivalDeparture = restoredSearch.arrivalDeparture
                    if restoredSearch.trip == nil && !restoredSearch.arrivalDepartureCustomDate {
                        // Its results expired: nothing to show a past time for, so it reads "Now" again.
                        self.arrivalDepartureDate = Date()
                        self.arrivalDepartureCustomDate = false
                        self.restoredNowSearch = false
                    } else {
                        self.arrivalDepartureDate = restoredSearch.arrivalDepartureDate
                        self.arrivalDepartureCustomDate = true
                        self.restoredNowSearch = !restoredSearch.arrivalDepartureCustomDate
                        self.searchRanAt = restoredSearch.arrivalDepartureDate
                    }
                    self.trip = restoredSearch.trip ?? Trip()
                } else if let legacyTrip {
                    self.trip = legacyTrip
                }
                self.preparePagination(for: self.trip)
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

/// What a search runs between. The planners only get stops, so the rider's position never leaves the phone; the walks
/// between the stops and the rider's location or a picked place are added here.
struct TripEnds {
    /// The stops the planners search between: the ones nearest a location or place.
    let from, to: Stop
    /// The location or place the rider starts from or goes to, with its position; nil where that is the stop.
    let start, end: Stop?

    /// Walks from the stop's position, so a platform further away can still make a journey arrive late. A next page
    /// starts this much earlier to list those the first one left out.
    var lateArrivals: TimeInterval { end == nil ? 0 : 5 * 60 }

    /// When the planners search for `date`: once the rider has walked to the first stop, or before the walk from the
    /// last one.
    func searchDate(_ date: Date, _ mode: ArrivalDeparture) -> Date {
        switch mode {
        case .departure: return start.map { date + Self.walk($0, from.gps) } ?? date
        case .arrival: return end.map { date - Self.walk($0, to.gps) } ?? date
        }
    }

    /// How much sooner than `searchDate` a departure search by stop names starts. The planner walks from `from` to other
    /// stops, up to `maxWalk` seconds, but one on the rider's other side is closer to them: its next departure, which
    /// they can still catch, would be missing. `inTime` leaves out those they can't.
    func headStart(maxWalk: TimeInterval) -> TimeInterval {
        start.map { min(2 * Self.walk($0, from.gps), maxWalk) } ?? 0
    }

    /// `journey` with the walks to the stop it boards at and from the one it alights at, instead of the planner's.
    func addingWalks(to journey: Journey) -> Journey {
        guard var parts = journey.parts, !parts.isEmpty else { return journey }
        if let start {
            let index = parts.firstIndex { $0.routeType != 64 } ?? 0
            let ride = parts[index]
            let gps = ride.startStopGps ?? from.gps
            parts.replaceSubrange(..<index, with: [Part(
                startStopName: start.name, endStopName: ride.startStopName, endStopCode: ride.startStopCode,
                startDeparture: ride.startDeparture - Self.walk(start, gps), endArrival: ride.startDeparture,
                routeType: 64, tripHeadsign: "Walk", startStopGps: start.gps, endStopGps: gps
            )])
        }
        if let end {
            let index = parts.lastIndex { $0.routeType != 64 } ?? parts.count - 1
            let ride = parts[index]
            let gps = ride.endStopGps ?? to.gps
            parts.replaceSubrange((index + 1)..., with: [Part(
                startStopName: ride.endStopName, endStopName: end.name, startStopCode: ride.endStopCode,
                startDeparture: ride.endArrival, endArrival: ride.endArrival + Self.walk(end, gps),
                routeType: 64, tripHeadsign: "Walk", startStopGps: gps, endStopGps: end.gps
            )])
        }
        var journey = journey
        journey.parts = parts
        return journey
    }

    /// `journey`, which has the walks, with times the planners page by: no later than they had it leave `from` and
    /// reach `to`. Too early only makes the next page repeat journeys, which are then left out.
    func planned(_ journey: Journey) -> Journey {
        var journey = journey
        if end != nil { _ = journey.parts?.popLast() }
        guard start != nil else { return journey }
        return TripEnds(from: from, to: to, start: from, end: nil).addingWalks(to: journey)
    }

    /// The first page's journeys without those the rider must leave for before `date`, or arrives with after it, as a
    /// platform can be further away than its stop's position.
    func inTime(_ journeys: [Journey], _ date: Date, _ mode: ArrivalDeparture) -> [Journey] {
        // In whole minutes, as they are shown.
        func minute(_ date: Date?) -> Double { ((date ?? .distantPast).timeIntervalSinceReferenceDate / 60).rounded(.down) }
        return journeys.filter {
            switch mode {
            case .departure: return start == nil || minute($0.parts?.first?.startDeparture) >= minute(date)
            case .arrival: return end == nil || minute($0.parts?.last?.endArrival) <= minute(date)
            }
        }
    }

    /// The whole way on foot, when both ends have the same nearest stop.
    func directWalk(_ date: Date, _ mode: ArrivalDeparture) -> Journey? {
        guard from.id == to.id, start != nil || end != nil else { return nil }
        let (start, end) = (start ?? from, end ?? to)
        let seconds = Self.walk(start, end.gps)
        let leaves = mode == .departure ? date : date - seconds
        return Journey(id: "w-\(UUID().uuidString)", parts: [Part(
            startStopName: start.name, endStopName: end.name, startDeparture: leaves, endArrival: leaves + seconds,
            routeType: 64, tripHeadsign: "Walk", startStopGps: start.gps, endStopGps: end.gps
        )])
    }

    /// Where the rider was when a saved trip was searched; nil when no end was their location, or it has no walk there.
    static func location(of trip: Trip, from: Stop, to: Stop) -> StopGps? {
        let parts = trip.journey?.first?.parts
        if from.id == Stop.actualLocation.id, parts?.first?.startStopName == from.name { return parts?.first?.startStopGps }
        if to.id == Stop.actualLocation.id, parts?.last?.endStopName == to.name { return parts?.last?.endStopGps }
        return nil
    }

    private static func walk(_ point: Stop, _ gps: StopGps?) -> TimeInterval {
        guard let gps else { return 0 }
        let meters = point.distance(to: CLLocationCoordinate2D(latitude: gps.lat, longitude: gps.lon))
        return TimeInterval(OfflineWalk.seconds(forMeters: meters))
    }
}

extension TripEnds {
    /// `location` is the rider's. Without one, or over an hour's walk from any stop, a search runs from the nearest
    /// stop known, without a walk.
    init(from: Stop, to: Stop, location: StopGps?, stops: [Stop]) {
        // Railway stations outside IDS BK have no station id: the planners don't know them.
        func resolve(_ stop: Stop) -> (stop: Stop, point: Stop?) {
            guard stop.id < 0 else { return (stop, nil) }
            let plannable = stops.filter { $0.id > 0 && $0.stationId != nil }
            var point = stop
            if stop.id == Stop.actualLocation.id {
                (point.lat, point.lng) = (location?.lat, location?.lon)
            }
            guard point.gps != nil, let nearest = plannable.min(by: {
                $0.distance(to: point.location) < $1.distance(to: point.location)
            }) else { return (plannable.first ?? .empty, nil) }
            return (nearest, Self.walk(point, nearest.gps) <= 60 * 60 ? point : nil)
        }
        let (start, end) = (resolve(from), resolve(to))
        self.init(from: start.stop, to: end.stop, start: start.point, end: end.point)
    }
}
