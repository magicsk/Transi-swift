//
//  TripPlannerList.swift
//  Transi
//
//  Created by magic_sk on 14/05/2023.
//

import Combine
import SwiftUI

struct TripPlannerList: View {
    let trip: Trip
    let loading: Bool
    let loadingMore: Bool
    /// On screen and the current search, which shows live delays.
    let isCurrent: Bool
    let loadMoreTripsIfNeeded: (_ journey: Journey) -> Void

    @StateObject private var live = DepartureDelays()
    /// Rows that came up while another search was current, as while swiping to this page, which loaded nothing.
    @State private var missed = MissedJourneys()

    init(
        _ trip: Trip, _ loading: Bool, _ loadingMore: Bool, isCurrent: Bool,
        loadMoreTripsIfNeeded: @escaping (_ journey: Journey) -> Void
    ) {
        self.trip = trip
        self.loading = loading
        self.loadingMore = loadingMore
        self.isCurrent = isCurrent
        self.loadMoreTripsIfNeeded = loadMoreTripsIfNeeded
    }

    var body: some View {
        let journeys = trip.journey!
        let liveJourneys = isCurrent ? journeys : []
        ScrollViewReader { proxy in
            List(journeys, id: \.id) { journey in
                if let parts = journey.parts {
                    let delay = live.seconds[journey]
                    let firstRide = parts.firstIndex { $0.routeType != 64 }
                    if journey.id == journeys.first?.id {
                        EmptyView().id("top")
                    }
                    Section {
                        NavigationLink(value: journey) {
                            VStack(alignment: .leading, spacing: 12.0) {
                                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                                    if part.routeType == 64 {
                                        TripPlannerWalkListItem(part, last: index == parts.count - 1)
                                    } else if part.routeType != nil {
                                        TripPlannerTransitListItem(
                                            part, showsDelay: index == firstRide && delay != nil,
                                            delaySeconds: delay ?? nil
                                        )
                                    } else {
                                        Text("Something went wrong")
                                    }
                                }
                            }
                            // One sentence per journey instead of loose numbers, asset names and a doubled marquee.
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(journeyAccessibilityLabel(
                                parts, journey.zones, delaySeconds: delay ?? nil
                            ))
                        }
                        .accessibilityHint("Shows the route on a map with every stop")
                    } header: {
                        getHeaderText(parts, journey.zones)
                            // The row's label starts with the same summary.
                            .accessibilityHidden(true)
                    }
                    .onAppear {
                        if isCurrent {
                            loadMoreTripsIfNeeded(journey)
                        } else {
                            missed.journeys.insert(journey)
                        }
                    }
                    .onDisappear { missed.journeys.remove(journey) }
                    if journey.id == journeys.last?.id {
                        if loadingMore {
                            Section {
                            } header: {
                                HStack(alignment: .center) {
                                    ProgressView()
                                        .progressViewStyle(.circular)
                                        .padding(.vertical, 2.5)
                                }.width(1000.0)
                            }
                        }
                    }
                } else {
                    Text("Error")
                }
            }
            .listStyle(.insetGrouped)
            .onChange(of: loading) { _ in
                proxy.scrollTo("top", anchor: .init(x: 0.0, y: -10.0))
            }
            .onChange(of: isCurrent) { current in
                guard current else { return }
                missed.journeys.forEach(loadMoreTripsIfNeeded)
                missed.journeys.removeAll()
            }
            .onAppear { live.follow(liveJourneys) }
            .onChange(of: liveJourneys) { live.follow($0) }
            .onDisappear { live.follow([]) }
        }
    }
}

/// Changes without redrawing the list.
private final class MissedJourneys {
    var journeys = Set<Journey>()
}

/// The live delays of the journeys' first vehicles leaving within the hour, from one departure board per boarding stop
/// of the soonest ones. Use on the main thread.
final class DepartureDelays: ObservableObject {
    /// In seconds; nil while unknown. A journey stays once followed, so its row keeps the delay's place.
    @Published private(set) var seconds = [Journey: Int?]()

    private static let maxBoards = 3
    private var journeys = [Journey]()
    private var departures = [Journey: BoardDeparture]()
    private var boards = [Int: SimpleVirtualTableController]()
    private var isInBackground = false
    private var background: AnyCancellable?
    private var timer: Timer?

    init() {
        background = GlobalController.appState.$phase.sink { [weak self] phase in
            guard let self, self.isInBackground != (phase == .background) else { return }
            self.isInBackground.toggle()
            self.update()
        }
    }

    /// Follows these journeys only, until the next call; none closes the boards.
    func follow(_ journeys: [Journey]) {
        self.journeys = journeys
        update()
    }

    private func update() {
        let now = Date()
        let isFollowing = !isInBackground && !journeys.isEmpty
        let due = (isFollowing ? journeys : []).compactMap { journey -> (journey: Journey, ride: Part)? in
            guard let ride = journey.parts?.first(where: { $0.routeType != 64 }),
                  ride.startDeparture <= now.addingTimeInterval(3600),
                  ride.startDeparture.expected(delaySeconds: seconds[journey] ?? nil) >= now
            else { return nil }
            return (journey, ride)
        }
        var stops = [Int]()
        for (journey, ride) in due.sorted(by: { $0.ride.startDeparture < $1.ride.startDeparture }) {
            // Nil while the stops list is still loading; the next update tries again.
            guard let departure = departures[journey] ?? BoardDeparture(part: ride) else { continue }
            if !stops.contains(departure.stopId) {
                guard stops.count < Self.maxBoards else { continue }
                stops.append(departure.stopId)
            }
            departures[journey] = departure
        }
        for (stop, board) in boards where !stops.contains(stop) {
            board.onUpdate = nil
            board.disconnect()
            boards[stop] = nil
        }
        for stop in stops where boards[stop] == nil {
            let board = SimpleVirtualTableController(stop: stop, updatesLiveActivities: false)
            board.onUpdate = { [weak self] in self?.readBoards() }
            boards[stop] = board
        }
        readBoards()

        if !isFollowing {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.update() }
        }
    }

    private func readBoards() {
        var seconds = seconds
        for journey in departures.keys {
            guard let board = departures[journey].flatMap({ boards[$0.stopId] }) else {
                seconds.updateValue(nil, forKey: journey)
                continue
            }
            // Keeps the last delay while the board loads again after a dropped connection.
            if board.hasWholeBoard {
                seconds.updateValue(departures[journey]?.connection(on: board)?.liveDelaySeconds, forKey: journey)
            } else if seconds[journey] == nil {
                seconds.updateValue(nil, forKey: journey)
            }
        }
        // Not on every board update, which would redraw the list.
        if self.seconds != seconds {
            self.seconds = seconds
        }
    }

    deinit {
        timer?.invalidate()
        boards.values.forEach { $0.disconnect() }
    }
}

/// "Departs 18:09, 21 min, 2 zones. Line 84 to Pri kríži, from Hodžovo nám. platform C at 18:09, to Pri kríži platform F
/// at 18:30." With the first vehicle's live delay after its departure time, worded as in the row.
func journeyAccessibilityLabel(_ parts: [Part], _ zones: [String]?, delaySeconds: Int? = nil) -> String {
    guard let first = parts.first, let last = parts.last else { return "" }
    let start = timeStringFromDate(first.startDeparture)
    let day = dayStringUnlessToday(first.startDeparture).map { "\($0) " } ?? ""
    var summary = "Departs \(day)\(start), \(timeDiffFromDates(first.startDeparture, last.endArrival)) min"
    if let count = zones?.count, count > 0 {
        summary += count == 1 ? ", 1 zone" : ", \(count) zones"
    }
    func platform(_ code: String?) -> String {
        guard let code, !code.isEmpty else { return "" }
        return " platform \(code)"
    }
    let firstRide = parts.firstIndex { $0.routeType != 64 }
    let steps = parts.enumerated().map { index, part -> String in
        if part.routeType == 64 {
            // The row adds the platform unless the walk stays at one stop or ends the journey.
            let showsPlatform = part.startStopName != part.endStopName && index < parts.count - 1
            return "Walk \(TripPlannerWalkListItem.text(for: part))\(showsPlatform ? platform(part.endStopCode) : "")"
        }
        let delay = index == firstRide ? delaySeconds.map { ", \(getDelayText(delayMinutes($0), "online"))" } ?? "" : ""
        return "Line \(part.routeShortName ?? "") to \(part.tripHeadsign ?? ""), from \(part.startStopName ?? "")"
            + "\(platform(part.startStopCode)) at \(timeStringFromDate(part.startDeparture))\(delay), to \(part.endStopName ?? "")"
            + "\(platform(part.endStopCode)) at \(timeStringFromDate(part.endArrival))"
    }
    return ([summary] + steps).joined(separator: ". ")
}

func getHeaderText(_ parts: [Part], _ zones: [String]?) -> Text {
    if let first = parts.first, let last = parts.last {
        let startTime = timeStringFromDate(first.startDeparture)
        let duration = timeDiffFromDates(first.startDeparture, last.endArrival)
        let numOfZones = zones?.count ?? 0
        let timeDateSection = dayStringUnlessToday(first.startDeparture).map { "\($0) \(startTime)" } ?? startTime
        // Trains and cross-border stops have no fare zone; "0 zones" would read as free.
        if numOfZones == 0 {
            return Text("\(timeDateSection) | \(duration) min")
        }
        return Text("\(timeDateSection) | \(duration) min | ^[\(numOfZones) zone](inflect: true)")
    } else {
        return Text("Error")
    }
}

// struct TripPlannerList_Previews: PreviewProvider {
//    static var previews: some View {
//        TripPlannerList([Journey.example])
//    }
// }
