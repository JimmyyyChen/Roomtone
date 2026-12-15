import Synchronization

// One producer and one consumer. The audio callback never locks or allocates.
final class AudioRing: @unchecked Sendable {
    private let samples: UnsafeMutablePointer<Float>
    private let capacity: Int
    private let readPosition = Atomic<Int>(0)
    private let writePosition = Atomic<Int>(0)
    let enabled = Atomic<Bool>(false)

    init(capacity: Int = 8192) {
        self.capacity = capacity
        samples = .allocate(capacity: capacity)
        samples.initialize(repeating: 0, count: capacity)
    }

    deinit {
        samples.deinitialize(count: capacity)
        samples.deallocate()
    }

    // Only call the write methods from the producer.
    func write(_ input: UnsafePointer<Float>, count: Int, sampleStride: Int = 1) {
        let write = writePosition.load(ordering: .relaxed)
        let free = capacity - (write - readPosition.load(ordering: .acquiring))
        guard count <= free else { return }
        for index in 0..<count { samples[(write + index) % capacity] = input[index * sampleStride] }
        writePosition.store(write + count, ordering: .releasing)
    }

    func write(_ input: [Int16]) {
        let write = writePosition.load(ordering: .relaxed)
        let free = capacity - (write - readPosition.load(ordering: .acquiring))
        guard input.count <= free else { return }
        for (index, sample) in input.enumerated() {
            samples[(write + index) % capacity] = Float(sample) / 32768
        }
        writePosition.store(write + input.count, ordering: .releasing)
    }

    // Only call the read methods from the consumer.
    var available: Int {
        writePosition.load(ordering: .acquiring) - readPosition.load(ordering: .relaxed)
    }

    func discard(_ count: Int) {
        let read = readPosition.load(ordering: .relaxed)
        readPosition.store(read + min(count, available), ordering: .releasing)
    }

    @discardableResult
    func read(into output: UnsafeMutablePointer<Float>, count: Int) -> Int {
        let read = readPosition.load(ordering: .relaxed)
        let received = min(count, available)
        for index in 0..<received { output[index] = samples[(read + index) % capacity] }
        readPosition.store(read + received, ordering: .releasing)
        return received
    }
}
