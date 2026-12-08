//
//  TripPlannerView.swift
//  Transi
//
//  Created by magic_sk on 08/05/2023.
//

import SwiftUI

struct TripPlannerView: View {
    @StateObject var tripPlannerController = GlobalController.tripPlanner
    @Namespace private var namespace
    @State private var showSettings = false
    @State private var stop: Stop = .example
    @State private var lastField = ""
    @State private var showStopList = false
    @State private var dateDialog = false
    @State private var showScheduledTrips = false
    @State private var path = [Journey]()
    /// Not while a trip's detail or another tab is on top.
    @State private var isOnScreen = false
    /// A journey to show once the planner's sheets have gone, so the detail can present its own.
    @State private var journeyAfterSheets: Journey?
    /// The pager's page, which the user swipes; it follows the fields when they change on their own.
    @State private var selectedPage = Self.newTripID
    /// Shows a swiped-to page's search in the fields once the swipe has settled.
    @State private var pageChange: Task<Void, Never>?
    private static let feedbackGenerator: UIImpactFeedbackGenerator = {
        let gen = UIImpactFeedbackGenerator(style: .rigid)
        gen.prepare()
        return gen
    }()

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Color.systemGroupedBackground.edgesIgnoringSafeArea(.all)
                VStack(spacing: .zero) {
                    TripPlannerSearchInputs(
                        lastField: $lastField,
                        showStopList: settling($showStopList),
                        beforeSwitch: settlePage
                    )
                    HStack {
                        Picker(selection: settling($tripPlannerController.arrivalDeparture)) {
                            Text("Departure").tag(ArrivalDeparture.departure)
                            Text("Arrival").tag(ArrivalDeparture.arrival)
                        }
                        .pickerStyle(.segmented)
                        .width(175.0)
                        Spacer()
                        TripPlannerDateButton(
                            $tripPlannerController.arrivalDepartureDate, dateDialog: settling($dateDialog),
                            customDate: tripPlannerController.arrivalDepartureCustomDate)
                    }
                    .padding(.horizontal, 24.0)
                    .padding(.top, -10.0)
                    .padding(.bottom, 10.0)
                    CurrentTripButton(show: show)
                    ScheduledTripsButton { showScheduledTrips = true }
                    ZStack {
                        VStack(spacing: .zero) {
                            recentSearchIndicator
                            // The recent searches, oldest first, then the New trip page.
                            TabView(selection: $selectedPage) {
                                ForEach(pagedSearches) { search in
                                    tripResults(for: search)
                                        .tag(search.id)
                                }
                                newTripPage
                                    .tag(Self.newTripID)
                            }
                            .tabViewStyle(PageTabViewStyle(indexDisplayMode: .never))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .backgroundFill(.systemGroupedBackground)
                        LoadingView($tripPlannerController.loading)
                    }
                }
                .padding(.top, -16.0)
                .onAppear {
                    isOnScreen = true
                    if pageChange == nil { selectedPage = selectedPageID }
                }
                .onDisappear {
                    isOnScreen = false
                    // Before another tab or a deep link sets the fields.
                    settlePage()
                }
                .navigationTitle(Text("Trip planner"))
                .navigationDestination(for: Journey.self) { journey in
                    // A new detail when another journey takes this one's place, like the trip followed instead.
                    TripDetailView(journey: journey).id(journey)
                }
                .toolbar {
                    if tripPlannerController.recentSearches.contains(where: { $0.id == selectedPage }) {
                        Button(action: removeSelectedSearch) {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("Remove this search")
                    }
                    let settingsButton = Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                    if #available(iOS 18.0, *) {
                        settingsButton
                            .matchedTransitionSource(id: "settings", in: namespace)
                    } else {
                        settingsButton
                    }
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: showJourneyAfterSheets) {
                if #available(iOS 18.0, *) {
                    SettingsView()
                        .navigationTransition(.zoom(sourceID: "settings", in: namespace))
                } else {
                    SettingsView()
                }
            }
            .sheet(isPresented: $dateDialog, onDismiss: showJourneyAfterSheets) {
                TripPlannerDatePicker($dateDialog)
            }
            .sheet(isPresented: $showStopList, onDismiss: showJourneyAfterSheets) {
                // Applied on every pick, not on a change of `stop`: re-picking the last stop, say to retry a failed
                // search, was ignored.
                StopListView(stop: Binding(get: { stop }, set: { picked in
                    stop = picked
                    if lastField == "from" {
                        tripPlannerController.from = picked
                    } else {
                        tripPlannerController.to = picked
                    }
                    tripPlannerController.fetchTrip()
                }), isPresented: self.$showStopList, plannable: true)
            }
            .sheet(isPresented: $showScheduledTrips, onDismiss: showJourneyAfterSheets) {
                ScheduledTripsSheet()
            }
            .alert(
                isPresented: $tripPlannerController.error.isNotNil(),
                error: tripPlannerController.error
            ) { _ in
            } message: { error in
                if let message = error.failureReason {
                    Text(message)
                }
            }
            .onReceive(GlobalController.appState.$pendingJourney.compactMap { $0 }) { journey in
                // Received as it is set, which would overwrite a nil set now.
                DispatchQueue.main.async {
                    if GlobalController.appState.pendingJourney == journey {
                        GlobalController.appState.pendingJourney = nil
                    }
                }
                guard showSettings || dateDialog || showStopList || showScheduledTrips else {
                    show(journey)
                    return
                }
                // The detail presents its own sheet, which can't come up over these.
                journeyAfterSheets = journey
                showSettings = false
                dateDialog = false
                showStopList = false
                showScheduledTrips = false
            }
            .onChange(of: selectedPage) { page in
                pageChange?.cancel()
                pageChange = nil
                guard page != selectedPageID else { return }
                // Changing the fields redraws every page and may start a search, which made the swipe stutter and
                // land on the wrong page.
                // ponytail: waits out the page animation by time; TabView reports no end of its scrolling.
                pageChange = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled else { return }
                    show(page: page)
                }
            }
            .onChange(of: selectedPageID) { page in
                // A search saved, a field changed or the results expired; not while a swipe waits to be shown.
                guard pageChange == nil, page != selectedPage else { return }
                selectedPage = page
            }
            .onChange(of: tripPlannerController.arrivalDeparture) { _ in
                Self.feedbackGenerator.impactOccurred()
                if !tripPlannerController.currentSearchMatchesCriteria() {
                    tripPlannerController.fetchTrip()
                }
            }
        }
    }

    /// Replaces another journey's detail, but not this one's.
    private func show(_ journey: Journey) {
        if path.last != journey {
            path = [journey]
        }
    }

    private func showJourneyAfterSheets() {
        guard let journey = journeyAfterSheets else { return }
        journeyAfterSheets = nil
        show(journey)
    }

    private var currentSearchID: RecentTripSearch.ID {
        RecentTripSearch(
            from: tripPlannerController.from,
            to: tripPlannerController.to,
            trip: nil
        ).id
    }

    private var pagedSearches: [RecentTripSearch] {
        Array(tripPlannerController.recentSearches.reversed())
    }

    /// The New trip page's tag, which no search has.
    private static let newTripID = "new-trip"

    /// The page of the search in the fields, or the New trip page while they hold none of the recent searches.
    private var selectedPageID: String {
        let id = currentSearchID
        return tripPlannerController.recentSearches.contains { $0.id == id } ? id : Self.newTripID
    }

    /// Puts the page's search in the fields: a recent one, or a new trip.
    private func show(page: String) {
        pageChange?.cancel()
        pageChange = nil
        if page == Self.newTripID {
            tripPlannerController.startNewTrip()
        } else if let search = tripPlannerController.recentSearches.first(where: { $0.id == page }) {
            tripPlannerController.showRecentSearch(search)
        } else {
            // Dropped from the history meanwhile, past its limit.
            selectedPage = selectedPageID
        }
    }

    /// Shows a swiped-to page's search in the fields now, before an edit changes them, instead of after the swipe.
    private func settlePage() {
        if pageChange != nil { show(page: selectedPage) }
    }

    /// The binding, which first shows a swiped-to page's search in the fields.
    private func settling<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(get: { binding.wrappedValue }, set: { settlePage(); binding.wrappedValue = $0 })
    }

    /// Removes the selected recent search and shows the next newer one, or the New trip page after the newest.
    private func removeSelectedSearch() {
        let pages = pagedSearches.map(\.id)
        guard let index = pages.firstIndex(of: selectedPage) else { return }
        let next = index + 1 < pages.count ? pages[index + 1] : Self.newTripID
        tripPlannerController.removeRecentSearch(id: selectedPage)
        selectedPage = next
        show(page: next)
    }

    private var recentSearchIndicator: some View {
        let selected = selectedPage
        let pages = pagedSearches.map(\.id) + [Self.newTripID]
        return HStack(spacing: 7.0) {
            ForEach(pages, id: \.self) { id in
                Capsule()
                    .fill(id == selected ? Color.accentColor : Color.secondary)
                    .opacity(id == selected ? 1.0 : 0.3)
                    .frame(width: id == selected ? 16.0 : 6.0, height: 6.0)
            }
        }
        .padding(.vertical, 7.0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            selected == Self.newTripID
                ? Text("New trip, page \(pagedSearches.count + 1) of \(pagedSearches.count + 1)")
                : Text("Recent search, page \((pages.firstIndex(of: selected) ?? 0) + 1) of \(pages.count)")
        )
        .accessibilityHint("Swipe the results left or right to switch")
    }

    /// The last page: a destination to pick, or the search started from it until it is a recent one. Not another page's
    /// search, which the fields still hold while swiping here.
    @ViewBuilder
    private var newTripPage: some View {
        if selectedPageID == Self.newTripID, tripPlannerController.to.name?.isEmpty == false {
            currentTripResults
        } else {
            VStack(spacing: 6.0) {
                Image(systemName: "mappin.and.ellipse")
                    .font(.system(size: 72.0, weight: .light))
                    .foregroundColor(.tertiaryLabel)
                    .padding(.bottom, 6.0)
                    .accessibilityHidden(true)
                Text("Where to?")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Pick a destination to see your connections.")
                    .foregroundColor(.secondaryLabel)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32.0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func tripResults(for search: RecentTripSearch) -> some View {
        // The search in the fields until it's saved, as one that found nothing.
        let trip = tripPlannerController.pendingSearch?.id == search.id ? tripPlannerController.trip : search.trip
        if let trip, trip.journey != nil {
            TripPlannerList(
                trip,
                search.id == currentSearchID && tripPlannerController.loading,
                search.id == currentSearchID && tripPlannerController.loadingMore,
                isCurrent: search.id == currentSearchID && isOnScreen
            ) { journey in
                guard search.id == currentSearchID else { return }
                tripPlannerController.loadMoreTripsIfNeeded(journey)
            }
        } else {
            emptyTripPlanner(for: search)
        }
    }

    @ViewBuilder
    private var currentTripResults: some View {
        if tripPlannerController.trip.journey != nil {
            TripPlannerList(
                tripPlannerController.trip,
                tripPlannerController.loading,
                tripPlannerController.loadingMore,
                isCurrent: isOnScreen,
                loadMoreTripsIfNeeded: tripPlannerController.loadMoreTripsIfNeeded
            )
        } else {
            emptyTripPlanner(for: nil)
        }
    }

    /// For a recent search's page, or the New trip page's search (nil).
    private func emptyTripPlanner(for search: RecentTripSearch?) -> some View {
        let stopsChosen = search != nil || tripPlannerController.from.name?.isEmpty == false
            && tripPlannerController.to.name?.isEmpty == false
        return VStack {
            Image(systemName: "signpost.right.and.left")
                .font(.system(size: 96.0, weight: .light))
                .foregroundColor(.tertiaryLabel)
                .padding(.bottom, 2.5)
            // Also shown after a failed or empty search, or once saved results expired, with both stops filled in.
            if stopsChosen {
                Text("No connections to show.").foregroundColor(.secondaryLabel)
                Button("Search") {
                    // A page swiped to whose search isn't in the fields yet.
                    if let search, search.id != currentSearchID {
                        show(page: search.id)
                    } else {
                        tripPlannerController.fetchTrip()
                    }
                }
                .buttonStyle(.bordered)
                .padding(.top, 4.0)
                .disabled(tripPlannerController.loading)
            } else {
                Text("Choose where to go.").foregroundColor(.secondaryLabel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The trip followed on the Lock Screen, which after a relaunch has no other way back in the app. It observes the trip
/// Live Activity itself, so the trip's refreshes redraw only this entry, not the whole planner.
private struct CurrentTripButton: View {
    @StateObject private var tripLiveActivity = GlobalController.tripLiveActivity
    let show: (Journey) -> Void

    var body: some View {
        if let journey = tripLiveActivity.journey {
            PlannerEntry(
                icon: "dot.radiowaves.left.and.right", title: Text("Current trip"),
                subtitle: Text("\(journey.parts?.first?.startStopName ?? "Start") → \(journey.parts?.last?.endStopName ?? "End")")
            ) {
                show(journey)
            }
            .accessibilityHint("Shows the trip on the map, step by step")
        }
    }
}

/// Opens the scheduled trips, while there are any.
private struct ScheduledTripsButton: View {
    @StateObject private var tripSchedule = GlobalController.tripSchedule
    let open: () -> Void

    var body: some View {
        if !tripSchedule.trips.isEmpty {
            PlannerEntry(
                icon: "calendar.badge.clock", title: Text("Scheduled trips: \(tripSchedule.trips.count)"), action: open
            )
            .accessibilityHint("Shows them, where you can cancel them")
        }
    }
}

/// A full-width entry above the planner's results.
private struct PlannerEntry: View {
    let icon: String
    let title: Text
    var subtitle: Text? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12.0) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2.0) {
                    title
                        .font(.headline)
                    if let subtitle {
                        subtitle
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8.0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.tertiaryLabel)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16.0)
            .padding(.vertical, 12.0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondarySystemGroupedBackground)
            .cornerRadius(26.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16.0)
        .padding(.bottom, 10.0)
    }
}

#Preview {
    TripPlannerView()
}
