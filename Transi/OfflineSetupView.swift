//
//  OfflineSetupView.swift
//  Transi
//
//  Created by magic_sk on 07/12/2026.
//

import SwiftUI

/// Asks once whether to use the timetables and the trip planner without internet, with the same two settings as
/// Settings. Not while either is already on.
struct OfflineSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var timetableDatabase = GlobalController.timetableDatabase
    @AppStorage(Stored.offlineTimetables) private var offlineTimetables = false
    @AppStorage(Stored.offlineTripPlanner) private var offlineTripPlanner = false
    /// What the timetables download, once the manifest says.
    @State private var downloadBytes: Int?
    @State private var showForegroundDownloadWarning = false
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize = 64.0

    /// Whether to ask on this launch. Marks it done without asking when offline mode is already on.
    static func isNeeded() -> Bool {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Stored.offlineSetupDone) else { return false }
        if defaults.bool(forKey: Stored.offlineTimetables) || defaults.bool(forKey: Stored.offlineTripPlanner) {
            defaults.set(true, forKey: Stored.offlineSetupDone)
            return false
        }
        return true
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: iconSize))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Use Transi offline?")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(message)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .padding(.top, 56)

                VStack(spacing: 0) {
                    Toggle("Offline timetables", isOn: $offlineTimetables)
                        .frame(minHeight: 44)
                    Divider()
                    Toggle("Offline trip planner", isOn: $offlineTripPlanner)
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.secondarySystemGroupedBackground, in: RoundedRectangle(cornerRadius: 26))
                // As in Settings: a failed download, such as on cellular without cellular updates, says so.
                TimetableDownloadStatusRow()
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(Color.systemGroupedBackground.ignoresSafeArea())
        .continueBar { dismiss() }
        // Seen once it is on screen, however it is closed.
        .onAppear {
            UserDefaults.standard.set(true, forKey: Stored.offlineSetupDone)
            timetableDatabase.fetchManifest { result in
                if case let .success(manifest) = result {
                    downloadBytes = manifest.databases.base.sizeBytesGz + manifest.databases.schedule.sizeBytesGz
                }
            }
        }
        .onChange(of: offlineTimetables) { _ in apply() }
        .onChange(of: offlineTripPlanner) { isOn in
            // The planner plans from the timetables.
            if isOn { offlineTimetables = true }
            apply()
        }
        .alert("Keep Transi open", isPresented: $showForegroundDownloadWarning) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This iOS version cannot continue the timetable database download after you leave the app.")
        }
    }

    private var message: String {
        let size = downloadBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        return String(localized: "Timetables and trip planning keep working without internet.") + " "
            + (size.map { String(localized: "The timetables download once, about \($0).") }
                ?? String(localized: "The timetables download once."))
    }

    /// Starts or stops the download as Settings does.
    private func apply() {
        if #unavailable(iOS 26.0), offlineTimetables || offlineTripPlanner {
            showForegroundDownloadWarning = true
        }
        timetableDatabase.applyOfflineSettings()
    }
}

#Preview {
    Text("Transi")
        .sheet(isPresented: .constant(true)) { OfflineSetupView() }
}
