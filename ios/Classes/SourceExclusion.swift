import Foundation
import HealthKit

/// Drops HealthKit samples written by apps the host app has excluded.
///
/// The library knows no app by name: the host sets the bundle IDs through
/// `HumangoHealthPlugin.excludedSourceBundleIds`.
enum SourceExclusion {
    private static let lock = NSLock()
    private static var storedBundleIds: [String] = []

    static var bundleIds: [String] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedBundleIds
        }
        set {
            // An empty entry would match every source.
            let cleaned = newValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            lock.lock()
            defer { lock.unlock() }
            storedBundleIds = cleaned
        }
    }

    /// True when `bundleId` equals an excluded ID or is a component of it
    /// (`com.example.app.watchkitapp` for `com.example.app`). Ignores case.
    static func isExcluded(_ bundleId: String) -> Bool {
        let candidate = bundleId.lowercased()
        return bundleIds.contains { candidate == $0 || candidate.hasPrefix($0 + ".") }
    }

    /// Like `isExcluded(_:)`, and logs the drop.
    static func shouldDrop(_ sample: HKSample, dataType: String) -> Bool {
        shouldDrop(bundleId: sample.sourceRevision.source.bundleIdentifier, dataType: dataType)
    }

    static func shouldDrop(bundleId: String, dataType: String) -> Bool {
        guard isExcluded(bundleId) else { return false }
        debugPrint("[Humango] SourceExclusion: dropped sample — source=\(bundleId) type=\(dataType)")
        return true
    }

    static func allowed<Sample: HKSample>(_ samples: [Sample], dataType: String) -> [Sample] {
        samples.filter { !shouldDrop($0, dataType: dataType) }
    }

    /// Narrows `predicate` to samples from sources that are not excluded.
    ///
    /// Needed when a query has a limit: filtering its result would return nothing
    /// when an excluded app wrote the newest sample.
    static func excludingSources(
        from predicate: NSPredicate,
        sampleType: HKSampleType,
        healthStore: HKHealthStore
    ) async throws -> NSPredicate {
        guard !bundleIds.isEmpty else { return predicate }
        let sources: Set<HKSource> = try await withCheckedThrowingContinuation { continuation in
            let query = HKSourceQuery(sampleType: sampleType, samplePredicate: nil) { _, sources, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: sources ?? [])
            }
            healthStore.execute(query)
        }
        return self.predicate(predicate, excluding: sources.filter { isExcluded($0.bundleIdentifier) })
    }

    static func predicate(_ predicate: NSPredicate, excluding sources: Set<HKSource>) -> NSPredicate {
        guard !sources.isEmpty else { return predicate }
        return NSCompoundPredicate(andPredicateWithSubpredicates: [
            predicate,
            NSCompoundPredicate(notPredicateWithSubpredicate: HKQuery.predicateForObjects(from: sources)),
        ])
    }
}
