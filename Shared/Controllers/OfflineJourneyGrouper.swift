import Foundation

final class OfflineJourneyGrouper {
    func group(_ candidates: [OfflineJourneyCandidate], mode: ArrivalDeparture) -> [OfflineGroupedJourney] {
        let candidates = prune(candidates)
        var groups = [GroupKey: [OfflineJourneyCandidate]]()
        for candidate in candidates {
            groups[groupKey(candidate), default: []].append(candidate)
        }
        let rank = ranker(for: mode)
        let journeys = groups.values.map { group in
            let sorted = group.sorted(by: rank)
            return OfflineGroupedJourney(representative: sorted[0], alternatives: Array(sorted.dropFirst()))
        }
        return withoutNeedlessTransfers(journeys)
            .sorted { rank($0.representative, $1.representative) }
    }

    private static let needlessTransferSlackMinutes = 3
    private static let needlessTransferWalkSlackSeconds = 180

    /// Drops journeys that change more often than another one, yet save at most a few minutes over it.
    private func withoutNeedlessTransfers(_ journeys: [OfflineGroupedJourney]) -> [OfflineGroupedJourney] {
        var kept = [OfflineGroupedJourney]()
        for journey in journeys.sorted(by: { $0.representative.transferCount < $1.representative.transferCount })
            where !kept.contains(where: { isSimplerAlternative($0.representative, to: journey.representative) }) {
            kept.append(journey)
        }
        return kept
    }

    private func isSimplerAlternative(_ lhs: OfflineJourneyCandidate, to rhs: OfflineJourneyCandidate) -> Bool {
        lhs.transferCount < rhs.transferCount &&
            minute(lhs.departureSeconds) >= minute(rhs.departureSeconds) - Self.needlessTransferSlackMinutes &&
            minute(lhs.arrivalSeconds) <= minute(rhs.arrivalSeconds) + Self.needlessTransferSlackMinutes &&
            lhs.walkSeconds <= rhs.walkSeconds + Self.needlessTransferWalkSlackSeconds &&
            endpointKey(lhs) == endpointKey(rhs)
    }

    private static let maxTransferWaitSeconds = 2 * 60 * 60

    private func prune(_ candidates: [OfflineJourneyCandidate]) -> [OfflineJourneyCandidate] {
        let withoutLoops = candidates.filter {
            !hasRepeatedTransitLine($0) && !revisitsStop($0) && !hasExcessiveTransferWait($0)
        }
        let source = withoutLoops.isEmpty ? candidates : withoutLoops
        let nonDominated = source.filter { candidate in
            !source.contains { other in
                other.rides != candidate.rides && dominates(other, candidate)
            }
        }
        let useful = nonDominated.isEmpty ? source : nonDominated
        return pruneExtremeDurationDetours(useful)
    }

    private static let maxDurationDetourSlackSeconds = 30 * 60
    private static let maxDurationDetourMultiplier = 2

    private func pruneExtremeDurationDetours(_ candidates: [OfflineJourneyCandidate]) -> [OfflineJourneyCandidate] {
        let durations = candidates.map(durationSeconds).filter { $0 > 0 }
        guard let bestDuration = durations.min() else { return candidates }
        let limit = max(
            bestDuration + Self.maxDurationDetourSlackSeconds,
            bestDuration * Self.maxDurationDetourMultiplier
        )
        let filtered = candidates.filter { durationSeconds($0) <= limit }
        return filtered.isEmpty ? candidates : filtered
    }

    private func hasRepeatedTransitLine(_ candidate: OfflineJourneyCandidate) -> Bool {
        var seen = Set<String>()
        for line in transitLines(candidate) {
            if seen.contains(line) {
                return true
            }
            seen.insert(line)
        }
        return false
    }

    /// A journey that comes back to a stop it already left (e.g. ride away,
    /// ride back to the origin, board a third line) is never a sensible
    /// suggestion. Consecutive duplicates (platform changes at the same stop)
    /// are fine.
    private func revisitsStop(_ candidate: OfflineJourneyCandidate) -> Bool {
        var visited = [String]()
        // A point end is no stop: its label may be anything, the other end's label too.
        let names = candidate.parts.flatMap { [$0.startStopName, $0.endStopName] }
            .dropFirst(candidate.startsAtPoint ? 1 : 0).dropLast(candidate.endsAtPoint ? 1 : 0)
        for rawName in names {
            guard let rawName else { continue }
            let name = normalizedName(rawName)
            if name == visited.last { continue }
            if visited.contains(name) { return true }
            visited.append(name)
        }
        return false
    }

    /// Waiting hours at a transfer stop for the day's next departure is never
    /// a journey worth suggesting.
    private func hasExcessiveTransferWait(_ candidate: OfflineJourneyCandidate) -> Bool {
        for (previous, part) in zip(candidate.parts, candidate.parts.dropFirst()) {
            let wait = part.startDeparture.timeIntervalSince(previous.endArrival)
            if Int(wait) > Self.maxTransferWaitSeconds {
                return true
            }
        }
        return false
    }

    /// Times compare in whole minutes, as the list shows them: a variant leaving a few seconds later
    /// with more changes or walking looks the same and only adds noise.
    private func dominates(_ lhs: OfflineJourneyCandidate, _ rhs: OfflineJourneyCandidate) -> Bool {
        let lhsDeparture = minute(lhs.departureSeconds), rhsDeparture = minute(rhs.departureSeconds)
        let lhsArrival = minute(lhs.arrivalSeconds), rhsArrival = minute(rhs.arrivalSeconds)
        guard endpointKey(lhs) == endpointKey(rhs),
              lhsDeparture >= rhsDeparture,
              lhsArrival <= rhsArrival,
              lhs.transferCount <= rhs.transferCount else {
            return false
        }
        // Walking only breaks ties: a journey an hour slower must not survive to save a few minutes of walking.
        return lhsDeparture > rhsDeparture ||
            lhsArrival < rhsArrival ||
            lhs.transferCount < rhs.transferCount ||
            lhs.walkSeconds < rhs.walkSeconds
    }

    private func minute(_ seconds: Int) -> Int {
        Int((Double(seconds) / 60).rounded(.down))
    }

    private func endpointKey(_ candidate: OfflineJourneyCandidate) -> EndpointKey {
        EndpointKey(
            startStopName: normalizedName(candidate.parts.first?.startStopName ?? ""),
            endStopName: normalizedName(candidate.parts.last?.endStopName ?? "")
        )
    }

    private struct EndpointKey: Hashable {
        let startStopName: String
        let endStopName: String
    }

    private struct GroupKey: Hashable {
        let firstStopName: String
        let lastStopName: String
        let lines: [String]
        let bucketedArrival: Int
    }

    private func groupKey(_ candidate: OfflineJourneyCandidate) -> GroupKey {
        let transitParts = candidate.parts.filter { $0.routeType != 64 }
        return GroupKey(
            firstStopName: normalizedName(candidate.parts.first?.startStopName ?? ""),
            lastStopName: normalizedName(candidate.parts.last?.endStopName ?? ""),
            lines: transitParts.compactMap(\.routeShortName),
            bucketedArrival: candidate.arrivalSeconds / 180
        )
    }

    private func transitLines(_ candidate: OfflineJourneyCandidate) -> [String] {
        candidate.parts
            .filter { $0.routeType != 64 }
            .compactMap(\.routeShortName)
    }

    private func normalizedName(_ name: String) -> String {
        name.replacingOccurrences(of: "Bratislava, ", with: "")
            .replacingOccurrences(of: "Rovinka, ", with: "")
            .replacingOccurrences(of: "Dunajská Lužná, ", with: "")
            .replacingOccurrences(of: "Miloslavov, ", with: "")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "sk_SK"))
    }

    private func ranker(for mode: ArrivalDeparture) -> (OfflineJourneyCandidate, OfflineJourneyCandidate) -> Bool {
        switch mode {
        case .departure:
            return rankDeparture
        case .arrival:
            return rankArrival
        }
    }

    private func rankDeparture(_ lhs: OfflineJourneyCandidate, _ rhs: OfflineJourneyCandidate) -> Bool {
        let lhsDuration = durationSeconds(lhs)
        let rhsDuration = durationSeconds(rhs)
        if lhsDuration != rhsDuration { return lhsDuration < rhsDuration }
        if lhs.transferCount != rhs.transferCount { return lhs.transferCount < rhs.transferCount }
        if lhs.walkSeconds != rhs.walkSeconds { return lhs.walkSeconds < rhs.walkSeconds }
        if lhs.arrivalSeconds != rhs.arrivalSeconds { return lhs.arrivalSeconds < rhs.arrivalSeconds }
        return lhs.departureSeconds < rhs.departureSeconds
    }

    private func rankArrival(_ lhs: OfflineJourneyCandidate, _ rhs: OfflineJourneyCandidate) -> Bool {
        let lhsDuration = durationSeconds(lhs)
        let rhsDuration = durationSeconds(rhs)
        if lhsDuration != rhsDuration { return lhsDuration < rhsDuration }
        if lhs.transferCount != rhs.transferCount { return lhs.transferCount < rhs.transferCount }
        if lhs.walkSeconds != rhs.walkSeconds { return lhs.walkSeconds < rhs.walkSeconds }
        if lhs.departureSeconds != rhs.departureSeconds { return lhs.departureSeconds > rhs.departureSeconds }
        return lhs.arrivalSeconds < rhs.arrivalSeconds
    }

    private func durationSeconds(_ candidate: OfflineJourneyCandidate) -> Int {
        candidate.arrivalSeconds - candidate.departureSeconds
    }
}
