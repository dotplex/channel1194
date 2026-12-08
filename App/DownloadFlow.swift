// What the Download Profile screen shows: the typed address, one download at a time, the
// failure of the last one, the profile under review, and adding it. The screen only reads
// the state and calls the actions.
//
// The address lives only as long as the screen; nothing of it is stored. A download ends
// when the screen is left or the app leaves the foreground.

import AppCore
import Observation
import Shared

@MainActor
@Observable
final class DownloadFlow {
    enum Phase: Equatable {
        /// Waiting for an address; `failure` is why the last download gave no profile.
        case entering(failure: ProfileDownloadFailure?)
        case downloading
        case reviewing(ProfileCandidate)
    }

    /// The text in the address field, kept while the profile is under review.
    var address = ""
    private(set) var phase = Phase.entering(failure: nil)
    /// Storing the profile under review failed; cleared by the next attempt or by Cancel.
    private(set) var addFailed = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isAdding = false

    var isDownloading: Bool { phase == .downloading }

    /// Whether the field holds nothing to download.
    var isAddressEmpty: Bool {
        address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Starts downloading the typed address with `downloader`, unless a download runs or the
    /// field is empty. Clears the failure of the last download.
    func download(with downloader: ProfileDownloader) {
        guard !isDownloading, !isAddressEmpty else { return }
        let typed = address
        phase = .downloading
        task = Task { [weak self] in
            let result = await downloader.download(from: typed)
            guard !Task.isCancelled else { return }
            self?.finish(result)
        }
    }

    private func finish(_ result: Result<ProfileCandidate, ProfileDownloadFailure>) {
        guard isDownloading else { return }
        task = nil
        switch result {
        case .success(let candidate):
            addFailed = false
            phase = .reviewing(candidate)
        case .failure(.cancelled):
            phase = .entering(failure: nil)
        case .failure(let failure):
            phase = .entering(failure: failure)
        }
    }

    /// Ends a running download; nothing is shown for it.
    func cancelDownload() {
        task?.cancel()
        task = nil
        if isDownloading { phase = .entering(failure: nil) }
    }

    /// Drops the profile under review without storing it; the address stays in the field.
    func cancelReview() {
        addFailed = false
        phase = .entering(failure: nil)
    }

    /// Stores the profile under review. Returns the stored profile, or nil when nothing was
    /// stored.
    func add(to store: ProfileStore) async -> Profile? {
        guard !isAdding, case .reviewing(let candidate) = phase else { return nil }
        isAdding = true
        defer { isAdding = false }
        addFailed = false
        do {
            return try await store.add(candidate)
        } catch {
            addFailed = true
            return nil
        }
    }
}
