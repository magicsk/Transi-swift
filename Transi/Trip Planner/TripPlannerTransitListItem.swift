//
//  TripPlannerTransitListItem.swift
//  Transi
//
//  Created by magic_sk on 14/05/2023.
//

import MarqueeText
import SwiftUI

struct TripPlannerTransitListItem: View {
    let part: Part
    /// Whether the row has a place for this ride's live delay, and the delay in seconds once known.
    let showsDelay: Bool
    let delaySeconds: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Keeps the times in a column; they never wrap or truncate, which a fixed width did above the default size.
    @ScaledMetric(relativeTo: .body) private var timeWidth = 47.5

    init(_ part: Part, showsDelay: Bool = false, delaySeconds: Int? = nil) {
        self.part = part
        self.showsDelay = showsDelay
        self.delaySeconds = delaySeconds
    }

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                HStack(alignment: .top) {
                    // Wraps where a scrolling marquee would be hard to read or move too much.
                    if reduceMotion || dynamicTypeSize.isAccessibilitySize {
                        Text(part.tripHeadsign ?? "Error")
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        MarqueeText(
                            text: part.tripHeadsign ?? "Error",
                            font: UIFont.preferredFont(forTextStyle: .headline),
                            leftFade: 16,
                            rightFade: 16,
                            startDelay: 0
                        )
                        // It only works out whether to scroll when it appears.
                        .id(showsDelay)
                    }
                    // Right above the departure time, whose own line has no room left beside the stop.
                    if showsDelay, !dynamicTypeSize.isAccessibilitySize {
                        delay
                    }
                }
                .padding(.leading, 20.0)
                // Stacked at accessibility sizes, the boarding and alighting stops need a gap between them.
                VStack(alignment: .leading, spacing: dynamicTypeSize.isAccessibilitySize ? 8.0 : nil) {
                    stopLine(part.startDeparture, part.startStopName, part.startStopCode, showsDelay: showsDelay)
                    stopLine(part.endArrival, part.endStopName, part.endStopCode)
                }.padding(.leading, 25.5)
            }
        } icon: {
            VStack(spacing: .zero) {
                LineText(part.routeShortName ?? "Error", 20.0).frame(minWidth: 50.0)
                Rectangle()
                    .frame(width: 2.5, height: 40.0)
                    .foregroundColor(colorFromLineNum(part.routeShortName ?? "Error")!)
            }.padding(.leading, 20.0)
        }
        // A list's automatic style flows a wrapped title under the badge at accessibility text sizes.
        .ifCondition(dynamicTypeSize.isAccessibilitySize) { $0.labelStyle(.titleAndIcon) }
    }

    /// A time, stop and platform side by side, or the time above the stop at accessibility text sizes, where the
    /// three don't fit beside the line badge and the time would wrap or overlap the stop.
    private func stopLine(_ time: Date, _ name: String?, _ code: String?, showsDelay: Bool = false) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2.0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return layout {
            Text(timeStringFromDate(time))
                .monospacedDigit()
                .fixedSize()
                .frame(minWidth: timeWidth, alignment: .leading)
            if showsDelay, dynamicTypeSize.isAccessibilitySize {
                delay
            }
            HStack(alignment: .bottom) {
                Text(name ?? "Error")
                TripPlannerStopCodeView(code: code)
            }
        }
    }

    /// The same size for any delay and while it is unknown, so live updates never move the row.
    private var delay: some View {
        DelayText(seconds: 600)
            .lineLimit(1)
            .hidden()
            .overlay(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing) {
                DelayText(seconds: delaySeconds)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
            }
            // Before the headsign beside it.
            .layoutPriority(1)
    }
}

struct TripPlannerStopCodeView: View {
    let code: String?

    var body: some View {
        if let stopCode = code, !stopCode.isEmpty {
            HStack(alignment: .bottom, spacing: -2.0) {
                Image("stop")
                    .scaledToFit()
                    .foregroundColor(.systemGray)
                Text(stopCode)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.systemGray)
            }
        } else {
            EmptyView()
        }
    }
}

#Preview {
    TripPlannerTransitListItem(Part.example)
    Spacer()
}
