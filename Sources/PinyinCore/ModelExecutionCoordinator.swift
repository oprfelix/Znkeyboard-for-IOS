import Foundation

/// Owns the extension's models. The lock protects only mailbox state; model access, creation
/// and retirement are confined to the serial worker queue.
public final class ModelExecutionCoordinator: @unchecked Sendable {
    public enum ModelDemand: Equatable, Sendable {
        case disabled
        case paused
        case enabled(modelPath: String, vocabPath: String)
    }

    private struct Request: Sendable {
        let id: UUID
        let texts: [String]
        let assemble: @Sendable ([Float]) -> [PinyinEngine.Candidate]?
        let deliver: @MainActor @Sendable ([PinyinEngine.Candidate]) -> Void
    }

    private struct Delivery: Sendable {
        let id: UUID
        let candidates: [PinyinEngine.Candidate]
        let apply: @MainActor @Sendable ([PinyinEngine.Candidate]) -> Void
    }

    /// The reference never exposes its model across the owner queue.
    private final class OwnedScorer: @unchecked Sendable {
        let value: SentenceScorer
        init(_ value: SentenceScorer) { self.value = value }
    }

    private typealias RetiredWork = (Request?, Delivery?)

    private enum Work {
        case configure(ModelDemand, UUID)
        case score(Request)
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "pinyin.sentence-model", qos: .userInitiated)
    private let measureFootprint: @Sendable () -> Double
    private let load: @Sendable (String, String) -> SentenceScorer?
    // Lock-owned state. Only the latest binding and request are authorized to deliver.
    private var binding: UUID?
    private var demand = ModelDemand.disabled
    private var configuration = UUID()
    private var configured: UUID?
    private var ready = false
    private var latest: UUID?
    private var pending: Request?
    private var delivery: Delivery?
    private var pumpOccupied = false
    private var deliveryScheduled = false
    private var loadedMemory = 0.0
    private var calls = 0
    private var millis = 0.0
    // Worker-queue-owned state, accessed during deinit only after all worker captures have ended.
    private var scorer: OwnedScorer?
    private var loadedDemand: ModelDemand?

    public init(
        measureFootprint: @escaping @Sendable () -> Double = { 0 },
        load: @escaping @Sendable (String, String) -> SentenceScorer? = { CharModel(path: $0, vocabPath: $1) }
    ) {
        self.measureFootprint = measureFootprint
        self.load = load
    }

    deinit {
        // Keep the last reference on the owner queue even if the coordinator was dropped elsewhere.
        let retired = scorer
        scorer = nil
        if let retired { queue.async { withExtendedLifetime(retired) {} } }
    }

    public func bind() -> UUID {
        lock.lock()
        let next = UUID()
        binding = next
        let retired = updateDemandLocked(.paused)
        lock.unlock()
        withExtendedLifetime(retired) {}
        return next
    }

    public func unbind(_ identity: UUID) {
        lock.lock()
        guard binding == identity else { lock.unlock(); return }
        binding = nil
        let retired = updateDemandLocked(.disabled)
        lock.unlock()
        withExtendedLifetime(retired) {}
    }

    public func setModelDemand(_ value: ModelDemand, binding identity: UUID) {
        lock.lock()
        guard binding == identity, value != demand || (!ready && configuration == configured && !pumpOccupied) else {
            lock.unlock()
            return
        }
        let retired = updateDemandLocked(value)
        lock.unlock()
        withExtendedLifetime(retired) {}
    }

    public func isReady(_ identity: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return binding == identity && ready
    }

    @_spi(Testing) public var workerIdle: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !pumpOccupied
    }

    @_spi(Testing) public var hasPendingDelivery: Bool {
        lock.lock()
        defer { lock.unlock() }
        return delivery != nil
    }

    public func invalidate(_ identity: UUID) {
        lock.lock()
        guard binding == identity else { lock.unlock(); return }
        let retired = invalidateLocked()
        lock.unlock()
        withExtendedLifetime(retired) {}
    }

    public func submit(
        binding identity: UUID, texts: [String],
        assemble: @escaping @Sendable ([Float]) -> [PinyinEngine.Candidate]?,
        deliver: @escaping @MainActor @Sendable ([PinyinEngine.Candidate]) -> Void
    ) {
        lock.lock()
        guard binding == identity, ready else { lock.unlock(); return }
        let retired = invalidateLocked()
        let id = UUID()
        latest = id
        pending = Request(id: id, texts: texts, assemble: assemble, deliver: deliver)
        schedulePumpLocked()
        lock.unlock()
        withExtendedLifetime(retired) {}
    }

    public func takeStats() -> (Int, Double, Double) {
        lock.lock()
        defer { calls = 0; millis = 0; lock.unlock() }
        return (calls, millis, loadedMemory)
    }

    private func invalidateLocked() -> RetiredWork {
        // Captures may own references. Release them after unlocking.
        let retired = (pending, delivery)
        latest = nil
        pending = nil
        delivery = nil
        return retired
    }

    private func updateDemandLocked(_ value: ModelDemand) -> RetiredWork {
        let retired = invalidateLocked()
        demand = value
        configuration = UUID()
        ready = false
        schedulePumpLocked()
        return retired
    }

    private var needsWorkerLocked: Bool { configured != configuration || pending != nil }

    private func schedulePumpLocked() {
        guard !pumpOccupied, needsWorkerLocked else { return }
        pumpOccupied = true
        queue.async { [self] in runWorker() }
    }

    private func takeWork() -> Work? {
        lock.lock()
        defer { lock.unlock() }
        if configured != configuration {
            configured = configuration
            return .configure(demand, configuration)
        }
        guard let request = pending else { return nil }
        pending = nil
        return .score(request)
    }

    private func runWorker() {
        dispatchPrecondition(condition: .onQueue(queue))
        defer {
            // Submission and this release/requeue share a lock, so either side starts the pump.
            lock.lock()
            pumpOccupied = false
            schedulePumpLocked()
            lock.unlock()
        }
        switch takeWork() {
        case let .configure(demand, version):
            configure(demand, version: version)
        case let .score(request):
            run(request)
        case nil:
            break
        }
    }

    private func configure(_ value: ModelDemand, version: UUID) {
        switch value {
        case .paused:
            return
        case .disabled:
            scorer = nil
            loadedDemand = nil
        case let .enabled(modelPath, vocabPath):
            if loadedDemand == value, scorer != nil {
                lock.lock()
                if configuration == version { ready = true }
                lock.unlock()
                return
            }
            let before = measureFootprint()
            let loaded = load(modelPath, vocabPath).map(OwnedScorer.init)
            let added = measureFootprint() - before
            lock.lock()
            guard configuration == version else { lock.unlock(); return }
            let retired = scorer
            scorer = loaded
            loadedDemand = value
            loadedMemory = max(loadedMemory, added)
            ready = loaded != nil
            lock.unlock()
            withExtendedLifetime(retired) {}
        }
    }

    private func run(_ request: Request) {
        lock.lock()
        let shouldScore = request.id == latest && ready
        lock.unlock()
        guard shouldScore, let scorer else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        let scores = scorer.value.score(request.texts)
        let duration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        lock.lock()
        calls += 1
        millis += duration
        let current = request.id == latest
        lock.unlock()
        guard current, let scores, let candidates = request.assemble(scores) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard request.id == latest, ready else { return }
        precondition(delivery == nil)
        delivery = Delivery(id: request.id, candidates: candidates, apply: request.deliver)
        guard !deliveryScheduled else { return }
        deliveryScheduled = true
        DispatchQueue.main.async { [self] in deliverLatest() }
    }

    @MainActor private func deliverLatest() {
        lock.lock()
        let outcome = delivery
        let authorized = outcome?.id == latest && ready
        delivery = nil
        deliveryScheduled = false
        lock.unlock()
        if authorized, let outcome { outcome.apply(outcome.candidates) }
    }
}
