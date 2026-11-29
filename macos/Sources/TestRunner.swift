import AppKit

/// The simulation uses the real worker, serialized with reset and a single owning app instance.
final class TestRunner: @unchecked Sendable {
    static let shared = TestRunner()
    private let queue = DispatchQueue(label: "archief.test-worker", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var worker: WorkflowWorker?
    private var descriptor: Int32 = -1

    func start() throws {
        guard AppFiles.testing, timer == nil else { return }
        let lock = AppFiles.testRoot.deletingLastPathComponent().appendingPathComponent(".archief-test.lock")
        descriptor = open(lock.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw WorkflowError("De testomgeving is al in een ander venster geopend.")
        }
        try TestWorkspace.prepare()
        worker = WorkflowWorker()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: 2)
        source.setEventHandler { self.worker?.step() }
        timer = source
        source.resume()
    }

    func simulateMissedWeek() {
        queue.async { self.worker?.simulateMissedWeek() }
    }

    func chooseFolders(ssd: URL, work: URL) async throws {
        try await changeWorkspace { try TestWorkspace.chooseFolders(ssd: ssd, work: work) }
    }

    func reset() async throws {
        try await changeWorkspace { try TestWorkspace.reset() }
    }

    private func changeWorkspace(_ change: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try change()
                    self.worker = WorkflowWorker()
                    self.worker?.step()
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}
