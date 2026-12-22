import Foundation

/// Pure decisions for cached-file cleanup. The Ingest layer enumerates disk and SwiftData;
/// this type only answers "may we delete?" so a failed library fetch or a degraded
/// in-memory stand-in cannot look like "zero surviving tracks" and wipe every song.
public enum OrphanFilePolicy {

    /// Keys whose files may be deleted. `nil` referenced means the store could not list
    /// survivors — callers must delete nothing. Treating a failed fetch as an empty set
    /// used to make every cached file an orphan (and imported local files have no other
    /// copy to re-download from).
    public static func keysToRemove(candidates: Set<String>, referenced: Set<String>?) -> Set<String>? {
        guard let referenced else { return nil }
        return candidates.subtracting(referenced)
    }

    /// Launch-time sweep may run only against the real library. An in-memory stand-in
    /// (store-open failure) references nothing, so every cached file would look orphaned.
    public static func shouldSweep(libraryIsDegraded: Bool) -> Bool {
        !libraryIsDegraded
    }

    /// Seeding latches a defaults flag; doing it into a throwaway in-memory library would
    /// leave the real store unseeded once it opens again.
    public static func shouldSeedSampleLibrary(libraryIsDegraded: Bool) -> Bool {
        !libraryIsDegraded
    }
}
