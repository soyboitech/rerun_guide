import Foundation

/// A program whose stream is lost (it ended long before the program does, failed once it had started, or stands still)
/// is loaded again at the clock's position. How long a stand is one, and how often: `limit` times, and as often again
/// once it has played well for a while, so a file that really is shorter than its listed runtime is not loaded forever.
public struct StreamRetries: Equatable, Sendable {
    public static let limit = 3
    /// Seconds a stream may stand still, once its first frame has shown.
    public static let stall = 20
    /// A stream that ends with at most this much of the program left has simply ended.
    public static let early: TimeInterval = 30
    /// Seconds of playing, since the last retry, that earn the tries back.
    public static let settled = 120
    /// Under an error card, a server that gave no answer is asked again this often.
    public static let lookAgain: TimeInterval = 30
    public private(set) var used = 0
    private var stood = 0, played = 0

    public init() {}

    /// Another second of a program that is meant to play: `waiting` for its stream or playing, or `ended` with so many
    /// seconds of the program left. True: load it again, one try spent.
    public mutating func tick(waiting: Bool, ended left: TimeInterval? = nil) -> Bool {
        if let left { return left > Self.early && take() }
        if waiting { stood += 1; return stood >= Self.stall && take() }
        stood = 0; played += 1
        if played >= Self.settled { used = 0 }
        return false
    }

    /// The stream failed. True: load it again, one try spent.
    public mutating func take() -> Bool {
        guard used < Self.limit else { return false }
        used += 1; stood = 0; played = 0
        return true
    }
}
