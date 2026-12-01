//
//  TransiWatchWidget.swift
//  Transi Watch Widget
//
//  Created by magic_sk on 19/11/2026.
//

import SwiftUI
import WidgetKit

@main
struct TransiWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        LauncherWidget()
    }
}

/// Opens Transi from the watch face or the Smart Stack. It shows no departures: those need the app's live board.
struct LauncherWidget: Widget {
    var body: some WidgetConfiguration {
        // The kind of the departures widget it replaces, so faces that had that one may keep their slot.
        StaticConfiguration(kind: "Departures", provider: LauncherProvider()) { _ in
            LauncherView()
        }
        .configurationDisplayName("Transi")
        .description("Opens Transi.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular])
    }
}

struct LauncherEntry: TimelineEntry {
    let date: Date
}

/// One entry for good: the launcher never changes.
struct LauncherProvider: TimelineProvider {
    func placeholder(in _: Context) -> LauncherEntry { LauncherEntry(date: .now) }

    func getSnapshot(in _: Context, completion: @escaping (LauncherEntry) -> Void) {
        completion(LauncherEntry(date: .now))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<LauncherEntry>) -> Void) {
        completion(Timeline(entries: [LauncherEntry(date: .now)], policy: .never))
    }
}

struct LauncherView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .containerBackground(Color.accentColor.opacity(0.3).gradient, for: .widget)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Transi")
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryRectangular:
            HStack(spacing: 8) {
                TransiIcon(background: true)
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Transi")
                        .font(.headline)
                        .widgetAccentable()
                    Text("Departures")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        case .accessoryCorner:
            TransiIcon(background: false)
        default:
            TransiIcon(background: true)
        }
    }
}

/// The app icon: its red glyph on a white circle in full color; on a tinted face the glyph alone takes the tint.
struct TransiIcon: View {
    let background: Bool
    @Environment(\.widgetRenderingMode) private var renderingMode

    /// The icon's gradient, from AppIcon.icon.
    private static let red = LinearGradient(
        colors: [
            Color(.displayP3, red: 0.94510, green: 0.22353, blue: 0.32549),
            Color(.sRGB, red: 0.66275, green: 0.12157, blue: 0.07451),
        ],
        startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.7)
    )

    var body: some View {
        ZStack {
            if renderingMode == .fullColor {
                if background { Circle().fill(.white) }
                glyph.foregroundStyle(Self.red)
            } else {
                if background { AccessoryWidgetBackground() }
                glyph.widgetAccentable()
            }
        }
    }

    private var glyph: some View {
        Image("TransiGlyph")
            .resizable()
            .scaledToFit()
            .scaleEffect(background ? 0.62 : 0.9)
    }
}

#Preview(as: .accessoryCircular) {
    LauncherWidget()
} timeline: {
    LauncherEntry(date: .now)
}

#Preview(as: .accessoryRectangular) {
    LauncherWidget()
} timeline: {
    LauncherEntry(date: .now)
}
