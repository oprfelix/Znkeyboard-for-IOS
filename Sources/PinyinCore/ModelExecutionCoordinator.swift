import Foundation

/// Bounded, text-free software timing. Each series retains the most recent 256 samples.
/// Percentiles use nearest rank and are computed only by the diagnostics consumer.
public final class RerankPerformance: @unchecked Sendable {
    public enum SettleSource: String, CaseIterable, Sendable {
        case external, characterCommit, commit, space, backspace, returnKey, language
        case fieldChange, spelling, candidate, longPress, expand, fix, pointing, edit, snapshot
    }
    public enum Metric: String, CaseIterable, Sendable {
        case baseQueue, baseCompute, baseDelivery, baseApply, inputToBaseApplication, settle
        case settleWait, settleCompute, inputToSettledCandidates, synchronousBaseCompute
        case recoveryToBaseApplication, recoveryToSettledCandidates
        case debounce, modelQueue, inference, completeInference, cancelledInference, modelDelivery, cancellationReturn
    }
    public enum DecodePhase: String, CaseIterable, Sendable {
        case fullWordCandidates, fullSentenceDecode, fullIsWholePinyin
        case fullInitialCandidates, fullOtherSplitCandidates, fullAssemble
        case nineKeyParse, nineKeyWordCandidates, nineKeySentenceDecode, nineKeyAssemble
        case nineKeyDisplay, nineKeySpellings
    }
    public enum Counter: String, CaseIterable, Sendable {
        // Complete, finite, dimension-valid model returns, including returns logically revoked later.
        case completedInference
        // Waiting request superseded by submit versus removed by invalidate/configuration change.
        case pendingReplaced, pendingRevoked
        // First cancellation request while the scorer call has not yet returned.
        case runningCancelled
        // Computed result rejected or queued delivery withdrawn; nil cancelled returns are excluded.
        case staleDiscarded
        // A completed base-decode result that could not be presented for its job/lifecycle.
        case staleBaseDecode
    }
    public struct Summary: Sendable {
        public let count: Int
        public let retained: Int
        public let p50: Double?
        public let p95: Double?
        public let p99: Double?
        public let maximum: Double?
    }
    private struct Series {
        var samples: [Double] = []
        var count = 0
        var cursor = 0
        var maximum: Double?
        mutating func add(_ value: Double) {
            count += 1
            maximum = max(maximum ?? value, value)
            if samples.count < 256 { samples.append(value) }
            else { samples[cursor] = value; cursor = (cursor + 1) % 256 }
        }
    }
    private let lock = NSLock()
    private let window = UUID()
    private var series: [Metric: Series] = [:]
    private var decodePhases: [DecodePhase: Series] = [:]
    private var counters: [Counter: Int] = [:]
    private var settleSources: [SettleSource: Int] = [:]
    public init() {}
    public static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    public func record(_ metric: Metric, from start: UInt64, to end: UInt64 = RerankPerformance.now()) {
        guard end >= start else { return }
        add(metric, milliseconds: Double(end - start) / 1_000_000)
    }
    public func add(_ metric: Metric, milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds >= 0 else { return }
        lock.lock()
        series[metric, default: Series()].add(milliseconds)
        lock.unlock()
    }
    public func recordDecodePhase(_ phase: DecodePhase, from start: UInt64, to end: UInt64 = RerankPerformance.now()) {
        guard end >= start else { return }
        let value = Double(end - start) / 1_000_000
        guard value.isFinite else { return }
        lock.lock()
        decodePhases[phase, default: Series()].add(value)
        lock.unlock()
    }
    public func increment(_ counter: Counter) {
        lock.lock()
        counters[counter, default: 0] += 1
        lock.unlock()
    }

    public func recordSettle(source: SettleSource) {
        lock.lock()
        settleSources[source, default: 0] += 1
        lock.unlock()
    }

    public func settleSourceCounts() -> [SettleSource: Int] {
        lock.lock()
        defer { lock.unlock() }
        return settleSources
    }
    public func counter(_ counter: Counter) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counters[counter, default: 0]
    }
    public func summaries() -> [Metric: Summary] {
        lock.lock()
        let snapshot = series
        lock.unlock()
        return snapshot.mapValues(Self.summary)
    }
    public func decodePhaseSummaries() -> [DecodePhase: Summary] {
        lock.lock()
        let snapshot = decodePhases
        lock.unlock()
        return snapshot.mapValues(Self.summary)
    }
    private static func summary(_ entry: Series) -> Summary {
            let sorted = entry.samples.sorted()
            func percentile(_ p: Double) -> Double? {
                guard !sorted.isEmpty else { return nil }
                return sorted[max(0, Int(ceil(p * Double(sorted.count))) - 1)]
            }
            return Summary(count: entry.count, retained: sorted.count, p50: percentile(0.5),
                           p95: percentile(0.95), p99: percentile(0.99), maximum: entry.maximum)
    }
    /// Call from a background diagnostics queue. Contains no request identifiers or input data.
    public func report() -> String {
        let values = summaries()
        let timings = Metric.allCases.compactMap { key -> String? in
            guard let s = values[key] else { return nil }
            return "\(key.rawValue) n=\(s.count) retained=\(s.retained) P50=\(s.p50 ?? 0) P95=\(s.p95 ?? 0) P99=\(s.p99 ?? 0) max=\(s.maximum ?? 0) ms"
        }
        let counts = Counter.allCases.map { "\($0.rawValue)=\(counter($0))" }
        let sourceCounts = settleSourceCounts()
        let sources = SettleSource.allCases.map { "settle.\($0.rawValue)=\(sourceCounts[$0, default: 0])" }
        let phaseSnapshot = decodePhaseSummaries()
        let phases = DecodePhase.allCases.map { phase -> String in
            guard let summary = phaseSnapshot[phase] else {
                return "decode.\(phase.rawValue) count=0 status=not_executed"
            }
            return "decode.\(phase.rawValue) count=\(summary.count) retained=\(summary.retained) P50=\(summary.p50 ?? 0) P95=\(summary.p95 ?? 0) P99=\(summary.p99 ?? 0) max=\(summary.maximum ?? 0) ms"
        }
        return (["window=\(window) cumulative counts/max; percentiles=latest256; sampling=100%"] + timings + phases + counts + sources).joined(separator: "\n")
    }
}

/// A single inference's cancellation timestamp. No callbacks or owner references.
private final class InferenceCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var requested: UInt64?
    private var returned = false
    func finish() -> (UInt64, UInt64?) {
        lock.lock()
        defer { lock.unlock() }
        returned = true
        return (RerankPerformance.now(), requested)
    }
    func cancel() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard requested == nil, !returned else { return false }
        requested = RerankPerformance.now()
        return true
    }
    var timestamp: UInt64? { lock.lock(); defer { lock.unlock() }; return requested }
    var isCancelled: Bool { timestamp != nil }
}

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
        let submitted: UInt64
        let assemble: @Sendable ([Float]) -> [PinyinEngine.Candidate]?
        let deliver: @MainActor @Sendable ([PinyinEngine.Candidate]) -> Void
    }

    private struct Delivery: Sendable {
        let id: UUID
        let candidates: [PinyinEngine.Candidate]
        let returned: UInt64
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
    public let performance = RerankPerformance()
    private var activeCancellation: InferenceCancellation?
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
        if pending != nil { performance.increment(.pendingReplaced) }
        let retired = invalidateLocked(replacingPending: true)
        let id = UUID()
        latest = id
        pending = Request(id: id, texts: texts, submitted: RerankPerformance.now(), assemble: assemble, deliver: deliver)
        schedulePumpLocked()
        lock.unlock()
        withExtendedLifetime(retired) {}
    }

    public func takeStats() -> (Int, Double, Double) {
        lock.lock()
        defer { calls = 0; millis = 0; lock.unlock() }
        return (calls, millis, loadedMemory)
    }

    private func invalidateLocked(replacingPending: Bool = false) -> RetiredWork {
        // Captures may own references. Release them after unlocking.
        let retired = (pending, delivery)
        if pending != nil && !replacingPending { performance.increment(.pendingRevoked) }
        if delivery != nil { performance.increment(.staleDiscarded) }
        if activeCancellation?.cancel() == true { performance.increment(.runningCancelled) }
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
        guard request.id == latest, ready, let scorer else { lock.unlock(); return }
        let token = InferenceCancellation()
        activeCancellation = token
        let start = RerankPerformance.now()
        lock.unlock()
        performance.record(.modelQueue, from: request.submitted, to: start)
        let scores: [Float]?
        if let cancellable = scorer.value as? CancellableSentenceScorer {
            scores = cancellable.score(request.texts, isCancelled: { token.isCancelled })
        } else {
            scores = scorer.value.score(request.texts)
        }
        let (returned, cancelledAt) = token.finish()
        let duration = Double(returned - start) / 1_000_000
        lock.lock()
        activeCancellation = nil
        calls += 1
        millis += duration
        let current = request.id == latest && !token.isCancelled
        lock.unlock()
        performance.record(.inference, from: start, to: returned)
        if let cancelledAt { performance.record(.cancellationReturn, from: cancelledAt, to: returned) }
        if let scores, scores.count == request.texts.count, scores.allSatisfy({ $0.isFinite }) {
            performance.increment(.completedInference)
            performance.record(.completeInference, from: start, to: returned)
        } else if scores == nil, cancelledAt != nil {
            performance.record(.cancelledInference, from: start, to: returned)
        }
        guard current else {
            if scores != nil { performance.increment(.staleDiscarded) }
            return
        }
        guard let scores, let candidates = request.assemble(scores) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard request.id == latest, ready else { performance.increment(.staleDiscarded); return }
        precondition(delivery == nil)
        delivery = Delivery(id: request.id, candidates: candidates, returned: returned, apply: request.deliver)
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
        if authorized, let outcome {
            performance.record(.modelDelivery, from: outcome.returned)
            outcome.apply(outcome.candidates)
        }
    }
}
