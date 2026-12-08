//
//  TripPlannerSearchInputs.swift
//  Transi
//
//  Created by magic_sk on 04/02/2024.
//

import SwiftUI

struct TripPlannerSearchInputs: View {
    @Binding private var lastField: String
    @Binding private var showStopList: Bool
    /// Runs before the stops are switched.
    private let beforeSwitch: () -> Void
    @StateObject var tripPlannerController = GlobalController.tripPlanner

    init(lastField: Binding<String>, showStopList: Binding<Bool>, beforeSwitch: @escaping () -> Void = {}) {
        _lastField = lastField
        _showStopList = showStopList
        self.beforeSwitch = beforeSwitch
    }

    var body: some View {
        VStack(spacing: .zero) {
            HStack(spacing: .zero) {
                Button {
                    lastField = "from"
                    showStopList = true
                } label: {
                    HStack(spacing: .zero) {
                        getInputIcon(tripPlannerController.from.type ?? "")
                        Text(fieldName(tripPlannerController.from, tripPlannerController.stopsInPlace.from) ?? "From")
                            .foregroundColor(
                                tripPlannerController.from.name?.isEmpty == false
                                    ? .label : .placeholderText
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 44.0)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    "From, \(fieldName(tripPlannerController.from, tripPlannerController.stopsInPlace.from) ?? "not selected")"
                )

                Button {
                    switchStops()
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .foregroundColor(.label)
                        .frame(width: 44.0, height: 44.0)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Switch stops")
            }
            Divider().padding(.leading, 40.0)
            Button {
                lastField = "to"
                showStopList = true
            } label: {
                HStack(spacing: .zero) {
                    getInputIcon(tripPlannerController.to.type ?? "")
                    Text(fieldName(tripPlannerController.to, tripPlannerController.stopsInPlace.to) ?? "To")
                        .foregroundColor(
                            tripPlannerController.to.name?.isEmpty == false
                                ? .label : .placeholderText
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 44.0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                "To, \(fieldName(tripPlannerController.to, tripPlannerController.stopsInPlace.to) ?? "not selected")"
            )
        }
        .modifier(ListStackModifier())
    }

    /// The stop, or the location or place with the stop an online planner searched from or to in its place.
    private func fieldName(_ stop: Stop, _ stopInPlace: Stop?) -> String? {
        guard let name = stop.plannerName, let stopName = stopInPlace?.name else { return stop.plannerName }
        return "\(name) (\(stopName))"
    }

    func switchStops() {
        beforeSwitch()
        let temp = tripPlannerController.from
        tripPlannerController.from = tripPlannerController.to
        tripPlannerController.to = temp
        tripPlannerController.fetchTrip()
    }

    func getInputIcon(_ iconType: String) -> some View {
        switch iconType {
        case "bus":
            return CircleIcon("bus.fill", .white, .systemRed)
        case "regio_bus":
            return CircleIcon("bus.fill", .white, .systemYellow)
        case "train":
            return CircleIcon("tram.fill", .white, .systemBlue)
        case "location":
            return CircleIcon("location.fill", .white, .systemBlue)
        case "place":
            return CircleIcon("mappin", .white, .systemPurple)
        default:
            return CircleIcon("circle.inset.filled", .white, .systemFill)
        }
    }
}

#Preview {
    ZStack {
        Color.systemGroupedBackground.edgesIgnoringSafeArea(.all)
        VStack {
            TripPlannerSearchInputs(
                lastField: .constant("to"),
                showStopList: .constant(false)
            )
        }
    }
}
