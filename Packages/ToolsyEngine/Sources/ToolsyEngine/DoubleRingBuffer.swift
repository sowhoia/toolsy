/// Fixed-capacity ring buffer for chart history samples: O(1) append without CoW copies or `memmove`.
struct DoubleRingBuffer: Equatable {
    private var storage: [Double] = []
    let capacity: Int
    private var head = 0
    private(set) var count = 0

    init(capacity: Int) {
        self.capacity = max(0, capacity)
    }

    static func == (lhs: DoubleRingBuffer, rhs: DoubleRingBuffer) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for index in 0..<lhs.count {
            let lhsIndex = (lhs.head + index) % lhs.capacity
            let rhsIndex = (rhs.head + index) % rhs.capacity
            if lhs.storage[lhsIndex] != rhs.storage[rhsIndex] {
                return false
            }
        }
        return true
    }

    mutating func append(_ value: Double) {
        guard capacity > 0 else { return }
        if storage.count < capacity {
            storage.append(value)
            count = storage.count
        } else {
            storage[head] = value
            head += 1
            if head == capacity {
                head = 0
            }
        }
    }

    func elements() -> [Double] {
        guard count > 0 else { return [] }
        if head == 0 {
            return storage
        }
        var result: [Double] = []
        result.reserveCapacity(count)
        result.append(contentsOf: storage[head..<count])
        result.append(contentsOf: storage[0..<head])
        return result
    }
}
