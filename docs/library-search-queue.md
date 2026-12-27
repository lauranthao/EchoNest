# EchoNest unified library, search, and queue

## Product behavior

EchoNest follows the useful interaction model of modern native music clients: one library surface can contain tracks from multiple configured sources, search fans out across those sources, and the playback queue contains concrete playable track identities.

This is an independent implementation. It does not copy Minidisc source code, assets, branding, or proprietary UI.

## Library and identity

- A playable `Track.id` remains source-scoped (`sourceID:sourceTrackID`). Never replace it with a title-derived identifier.
- `LibraryTrack` is a presentation/search grouping. It groups matching title + artist + album recordings while retaining every source-specific `Track` variant.
- Playback must enqueue a concrete `Track` variant, not a synthetic `LibraryTrack`.
- No source URL is stored in the library model. Short-lived stream URLs are resolved only when playback starts.

## Search

`UnifiedMusicLibrary.search` trims blank input, searches configured `MusicSource` adapters concurrently, tolerates an individual source failure, and returns available results. If every source fails it throws `allSourcesFailed`; an empty successful search returns an empty array.

Results preserve configured source priority even when network responses complete out of order. Exact source track IDs are deduplicated first; cross-source recording matches are grouped for a single visible result with multiple playable variants. The current matching key is normalized title + artist + album. It deliberately does not merge songs based only on title.

A newer search invalidates the result of an older in-flight search so stale results cannot overwrite the latest query in the UI. The UI should also cancel its debounce task when the query changes or the search screen disappears.

## Queue

`PlaybackQueue` supports append, insert-next, reorder-before, previous/next lookup, advancement, and repeat-all wrapping. Queue operations deduplicate by concrete `Track.id`, not metadata. Repeat-one and shuffle policy remain player-level behavior and should not be mixed into queue storage.

Removing the current item clears the current pointer. The player integration must decide whether to continue with the next item or stop; it must not assume a removed track is still playable.

## Integration contract

- Search result tap: choose one available `LibraryTrack.variants` entry, then call `PlaybackCoordinator.play(_:) `.
- Play next: call `queue.insertNext([track])`.
- Add to queue: call `queue.append(contentsOf: [track])`.
- Queue drag reorder: call `queue.move(trackID:before:)`.
- Next/previous controls: use the queue's current concrete track identity.
- UI must display loading, partial-source failure, empty results, and all-sources-failed states distinctly.

## Current scope limits

This core milestone provides the cross-source search/grouping and queue data operations. It does not yet implement persistent library indexing, offline downloads, artwork caching, smart shuffle, playlist sync, or the SwiftUI screens. Those require separate storage and UI integration work.
