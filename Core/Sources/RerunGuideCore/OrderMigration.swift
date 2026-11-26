import Foundation

/// Version 2 of the saved state. Until it, every channel edit (a rename, a number, a tune mode, breaks) saved the
/// channel's order too, so an older build's edit holds Shuffle wherever the automatic channel was Shuffle, chosen or
/// not. An edit now saves the order only once the viewer sets it, and an automatic channel of one show's episodes is In
/// order (`ChannelBuilder.isOneShow`), which that Shuffle would keep from a renamed one. So a version 1 Shuffle goes
/// where it was the automatic channel's own: everywhere but the series marathons (In order) and New Releases (Newest
/// first). Any other order was the viewer's and stays. Custom channels keep theirs in their definition, not in an edit.
public enum OrderMigration {
    /// The saved state's version from this migration on. An older build's state has none, which reads as 1.
    public static let version = 2

    /// `edits`: the channel edits, by channel id, of state saved at `version`; `order` is an edit's saved order. Drops
    /// version 1's Shuffles in place and returns true: the state is at `OrderMigration.version` now and wants saving.
    /// From version 2 on it returns false and changes nothing.
    public static func migrate<Edit>(version: Int, edits: inout [String: Edit], order: WritableKeyPath<Edit, PlayOrder?>) -> Bool {
        guard version < Self.version else { return false }
        for (id, e) in edits where e[keyPath: order] == .shuffle && !id.hasPrefix("series:") && id != "lead:new-movies" {
            edits[id]?[keyPath: order] = nil
        }
        return true
    }
}
