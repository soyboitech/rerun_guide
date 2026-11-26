// Port of android/core OrderMigration.kt.
import type { PlayOrder } from './Models'

/**
 * Version 2 of the saved state. Until it, every channel edit (a rename, a number, a tune mode, breaks) saved the
 * channel's order too, so an older build's edit holds Shuffle wherever the automatic channel was Shuffle, chosen or
 * not. An edit now saves the order only once the viewer sets it, and an automatic channel of one show's episodes is In
 * order (`ChannelBuilder.isOneShow`), which that Shuffle would keep from a renamed one. So a version 1 Shuffle goes
 * where it was the automatic channel's own: everywhere but the series marathons (In order) and New Releases (Newest
 * first). Any other order was the viewer's and stays. Custom channels keep theirs in their definition, not in an edit.
 */
export const OrderMigration = {
  /** The saved state's version from this migration on. An older build's state has none, which reads as 1. */
  version: 2,

  /**
   * `edits`: the channel edits, by channel id, of state saved at `version` (Swift `inout`: updated in place). Drops
   * version 1's Shuffles and returns true: the state is at `OrderMigration.version` now and wants saving. From version 2
   * on it returns false and changes nothing.
   */
  migrate<Edit extends { readonly order: PlayOrder | null }>(version: number, edits: Map<string, Edit>): boolean {
    if (version >= OrderMigration.version) return false
    edits.forEach((e, id) => {
      if (e.order === 'shuffle' && !id.startsWith('series:') && id !== 'lead:new-movies') edits.set(id, { ...e, order: null })
    })
    return true
  },
}
