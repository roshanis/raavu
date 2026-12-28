/// Which search for rings the screen still waits for. The link always finishes a search it began (8 seconds), so that Bluetooth is left
/// in order. When the person has left the screen meanwhile, what it found, or why it couldn't run, isn't shown any more: the
/// Ring tab would list rings nobody looked for there.
public struct RingSearch: Equatable, Sendable {
    private var current = 0

    public init() {}

    /// A new search. Its number goes with the result.
    public mutating func begin() -> Int {
        current += 1
        return current
    }

    /// The screen that asked was left, or its list was closed.
    public mutating func leave() { current += 1 }

    public func isAwaited(_ search: Int) -> Bool { search == current }
}
