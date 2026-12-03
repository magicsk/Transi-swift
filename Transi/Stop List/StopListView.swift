//
//  StopListView.swift
//  Transi
//
//  Created by magic_sk on 15/01/2023.
//

import Combine
import Fuse
import MapKit
import SwiftUI
import SwiftUIIntrospect

/// Addresses and places in the area the planner covers, from MapKit. None without a connection.
private final class PlaceSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    /// IDS BK's stops. Under a degree each way, which keeps the ids of places apart.
    private static let region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 48.34, longitude: 17.28),
        span: MKCoordinateSpan(latitudeDelta: 0.8, longitudeDelta: 0.98)
    )

    @Published private(set) var results = [MKLocalSearchCompletion]()
    private var search: MKLocalSearch?
    private lazy var completer: MKLocalSearchCompleter = {
        let completer = MKLocalSearchCompleter()
        completer.delegate = self
        completer.region = Self.region
        if #available(iOS 18.0, *) { completer.regionPriority = .required }
        completer.resultTypes = [.address, .pointOfInterest]
        // The stops are listed already.
        completer.pointOfInterestFilter = MKPointOfInterestFilter(excluding: [.publicTransport])
        return completer
    }()

    func find(_ text: String) {
        guard text != completer.queryFragment else { return }
        // A place still being looked up was for the text before.
        search?.cancel()
        search = nil
        if text.isEmpty { results = [] }
        completer.queryFragment = text
    }

    /// Calls `completion` with the place's position. A place without one, or outside the region, leaves the results.
    func resolve(_ result: MKLocalSearchCompletion, completion: @escaping (Stop) -> Void) {
        search?.cancel()
        let search = MKLocalSearch(request: MKLocalSearch.Request(completion: result))
        self.search = search
        search.start { [weak self] response, error in
            // Another place was picked meanwhile.
            guard let self, self.search === search else { return }
            let region = Self.region
            if let position = response?.mapItems.first?.placemark.coordinate,
                abs(position.latitude - region.center.latitude) <= region.span.latitudeDelta / 2,
                abs(position.longitude - region.center.longitude) <= region.span.longitudeDelta / 2
            {
                completion(.place(result.title, lat: position.latitude, lng: position.longitude))
            } else {
                self.results.removeAll { $0 == result }
            }
        }
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        // An answer to a text cleared since. MapKit lists some places more than once.
        var seen = Set<[String]>()
        results = completer.queryFragment.isEmpty
            ? [] : completer.results.filter { seen.insert([$0.title, $0.subtitle]).inserted }
    }

    func completer(_: MKLocalSearchCompleter, didFailWithError _: Error) {
        results = []
    }
}

struct StopListView: View {
    @StateObject var stopsListProvider = GlobalController.stopsListProvider
    @ObservedObject var coordinator: ContentView.Coordinator
    @Binding var isPresented: Bool
    @Binding var stop: Stop
    @State var searchText = ""
    @State private var cachedFilteredStops: [Stop]? = nil
    @StateObject private var places = PlaceSearch()
    /// For the trip planner: addresses and places too, but only stops it can route between, so not railway stations
    /// outside IDS BK.
    let plannable: Bool

    let fuse = Fuse()

    init(
        coordinator: ContentView.Coordinator = .init(.init(selectedIndex: .constant(0))),
        stop: Binding<Stop> = .constant(.empty),
        isPresented: Binding<Bool> = .constant(false),
        plannable: Bool = false
    ) {
        self.coordinator = coordinator
        _isPresented = isPresented
        _stop = stop
        self.plannable = plannable
    }

    private var stops: [Stop] {
        plannable ? stopsListProvider.stops.filter { $0.stationId != nil } : stopsListProvider.stops
    }

    private var displayedItems: [Stop] {
        if let cachedFilteredStops = cachedFilteredStops {
            guard !places.results.isEmpty else { return cachedFilteredStops }
            // An address loosely matches a hundred stops, which would bury the places below them.
            return cachedFilteredStops.enumerated()
                .filter { $0.offset < 5 || Self.matchesWell($0.element) }
                .map(\.element)
        }
        let favoriteIds = Set(stopsListProvider.favoriteStopIds)
        // Actual location (id -1) stays first, then favorites, keeping the provider's order.
        let pinned = stops.filter { $0.id < 0 || favoriteIds.contains($0.id) }
        let others = stops.filter { $0.id >= 0 && !favoriteIds.contains($0.id) }
        return pinned + others
    }

    private static func matchesWell(_ stop: Stop) -> Bool {
        (stop.score ?? 0) < 0.35
    }

    private func performSearch(_ text: String) {
        if plannable { places.find(text) }
        guard !text.isEmpty else {
            cachedFilteredStops = nil
            return
        }
        let pattern = fuse.createPattern(from: text.normalize())
        let scoredStops = stops.map { stop -> Stop in
            var newStop = stop
            let score = (stop.id < 0) ? -2 : fuse.search(pattern, in: stop.normalizedName)?.score
            newStop.score = score
            return newStop
        }
        cachedFilteredStops = scoredStops.filter {
            $0.id < 0 || $0.score != nil
        }.sorted(by: {
            $0.score ?? 0 < $1.score ?? 0
        })
    }

    @ViewBuilder
    private var placesSection: some View {
        if !places.results.isEmpty {
            Section("Addresses and places") {
                ForEach(places.results, id: \.self, content: placeRow)
            }
        }
    }

    private func placeRow(_ place: MKLocalSearchCompletion) -> some View {
        Button {
            places.resolve(place) { stop in
                // Not once the picker was closed without a pick.
                guard isPresented else { return }
                self.stop = stop
                isPresented = false
            }
        } label: {
            Label {
                VStack(alignment: .leading) {
                    Text(place.title).foregroundColor(.label)
                    if !place.subtitle.isEmpty {
                        Text(place.subtitle).font(.footnote).foregroundColor(.secondaryLabel)
                    }
                }
            } icon: {
                StopListIcon("place").accessibilityHidden(true)
            }
        }
    }

    var body: some View {
        ZStack {
            Color.systemGroupedBackground.edgesIgnoringSafeArea(.all)
            VStack(alignment: .leading) {
                if isPresented == true {
                    Text("Search").font(.largeTitle.bold())
                        .padding(.leading, 24.0)
                        .padding(.top, 45.0)
                        .padding(.bottom, -0.1)
                }
                ScrollViewReader { _ in
                    List {
                        let stops = displayedItems
                        // Below stops that match, but above those that barely do, which would hide the place looked for.
                        let placesFirst = !stops.contains { $0.id > 0 && Self.matchesWell($0) }
                        if placesFirst { placesSection }
                        ForEach(stops) { stop in
                            let isFavorite = stopsListProvider.favoriteStopIds.contains(stop.id)
                            Label {
                                HStack {
                                    Text(stop.name ?? "Error")
                                    Spacer()
                                    if isFavorite {
                                        Image(systemName: "star.fill")
                                            .foregroundColor(.yellow)
                                            .accessibilityLabel("Favorite")
                                    }
                                }
                            }
                            icon: {
                                StopListIcon(stop.type)
                            }
                            .contentShape(Rectangle())
                            .accessibilityAddTraits(.isButton)
                            .onTapGesture {
                                if isPresented == true {
                                    self.stop = stop
                                    self.isPresented = false
                                } else {
                                    // Picking a stop pins it, even the one already shown; "Actual location" follows again.
                                    GlobalController.virtualTable.switchLocationChanging(false)
                                    GlobalController.virtualTable.changeStop(stop.id)
                                    coordinator.parent.selectedIndex = 1
                                }
                            }
                            .swipeActions {
                                if stop.id > 0 {
                                    Button {
                                        stopsListProvider.toggleFavorite(stop.id)
                                    } label: {
                                        if isFavorite {
                                            Label("Remove Favorite", systemImage: "star.slash")
                                                .labelStyle(.iconOnly)
                                        } else {
                                            Label("Favorite", systemImage: "star")
                                        }
                                    }
                                    .tint(isFavorite ? .red : .yellow)
                                }
                            }
                        }
                        if !placesFirst { placesSection }
                    }
                    .gesture(
                        DragGesture().onChanged { _ in
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                    )
                    .introspect(.list(style: .insetGrouped), on: .iOS(.v16, .v17, .v18, .v26)) { list in
                        if isPresented {
                            list.contentInset.top = -35.0
                        }
                    }
                }
            }
            if isPresented == true {
                VStack {
                    Spacer()
                    SearchBar(text: $searchText, placeholder: "Search")
                        .padding(.horizontal, 12.0)
                }
            }
        }
        .onChange(of: searchText) { newValue in
            if isPresented { performSearch(newValue) }
        }
        .onChange(of: coordinator.searchText) { newValue in
            if !isPresented { performSearch(newValue) }
        }
        // A search typed before the stop list loaded found nothing; run it again on the loaded list.
        .onChange(of: stopsListProvider.stops.count) { _ in
            performSearch(isPresented ? searchText : coordinator.searchText)
        }
        .onChange(of: isPresented) { newValue in
            if !newValue {
                cachedFilteredStops = nil
                searchText = ""
            }
        }
    }
}

#Preview {
    StopListView()
}
