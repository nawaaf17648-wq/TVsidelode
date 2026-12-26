import SwiftUI
import UIKit

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

@MainActor
final class InstallJob: ObservableObject {
    enum State: Equatable {
        case idle
        case running(InstallPhase)
        case success
        case failure(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var file: URL?
    /// The TV that the current state belongs to
    @Published private(set) var targetID: UUID?
    private var cancelFlag = CancelFlag()
    var onSuccess: (@MainActor (UUID, AppMeta) -> Void)?

    var isRunning: Bool { if case .running = state { return true }; return false }

    /// Copies the picked file into the app, so access stays valid after the picker closes.
    func pick(_ result: Result<URL, Error>) {
        guard !isRunning else { return }
        do {
            let source = try result.get()
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("picked")
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: copy)
            switch copy.pathExtension.lowercased() {
            case "wgt": _ = try SamsungInstaller.packageID(of: Data(contentsOf: copy))
            default: try TVInstaller.validate(ipk: copy)
            }
            file = copy
            state = .idle
        } catch {
            file = nil
            targetID = nil
            state = .failure(error.localizedDescription)
        }
    }

    func start(tv: SavedTV, credentials: TVCredentials?) {
        guard !isRunning, let file else { return }
        guard let credentials else {
            targetID = tv.id
            state = .failure("بيانات الإقران مفقودة. احذف التلفاز وأضفه من جديد.")
            return
        }
        let host = tv.host
        run(targetID: tv.id) { phase, isCancelled in
            try TVInstaller(host: host).install(ipk: file, credentials: credentials,
                                                phase: phase, isCancelled: isCancelled)
        }
    }

    /// Runs an install on a background thread and publishes its progress.
    func run(targetID id: UUID, work: @escaping ((InstallPhase) -> Void, () -> Bool) throws -> Void) {
        guard !isRunning else { return }
        targetID = id
        let flag = CancelFlag()
        cancelFlag = flag
        let package = file
        state = .running(.connecting)
        UIApplication.shared.isIdleTimerDisabled = true
        let background = UIApplication.shared.beginBackgroundTask { flag.set() }

        DispatchQueue.global(qos: .userInitiated).async {
            var meta: AppMeta?
            let result = Result {
                try work({ phase in DispatchQueue.main.async { self.state = .running(phase) } },
                         { flag.isSet })
                meta = package.map(AppMeta.read)
            }
            DispatchQueue.main.async {
                switch result {
                case .success:
                    self.state = .success
                    // an installed file leaves the picker
                    if let package { try? FileManager.default.removeItem(at: package) }
                    self.file = nil
                    if let meta { self.onSuccess?(id, meta) }
                case .failure(let error): self.state = .failure(error.localizedDescription)
                }
                UIApplication.shared.isIdleTimerDisabled = false
                UIApplication.shared.endBackgroundTask(background)
            }
        }
    }

    func cancel() { cancelFlag.set() }
}
