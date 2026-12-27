import XCTest
@testable import PlaybackCore
final class PlaybackCoreTests:XCTestCase {
 func testQueueAddsCurrentOnceAtFront(){ var q=PlaybackQueue(tracks:[Track(id:"a",title:"A",artist:"X"),Track(id:"b",title:"B",artist:"Y")]); q.play(Track(id:"c",title:"C",artist:"Z")); q.play(Track(id:"a",title:"A2",artist:"X")); XCTAssertEqual(q.tracks.map(\.id),["c","a","b"]); XCTAssertEqual(q.currentTrackID,"a") }
 func testQueueDeduplicatesAndRemovingCurrentClearsIt(){ var q=PlaybackQueue(tracks:[Track(id:"a",title:"A",artist:"X"),Track(id:"a",title:"dup",artist:"X")],currentTrackID:"a"); XCTAssertEqual(q.tracks.count,1); q.remove(trackID:"a"); XCTAssertNil(q.currentTrackID) }
 func testCannotPlayWithoutPreparing(){ var m=PlaybackStateMachine(); XCTAssertThrowsError(try m.transition(to:.playing(trackID:"x"))); XCTAssertEqual(m.state,.idle) }
 func testPreparePlayPauseResume()throws{ var m=PlaybackStateMachine(); try m.transition(to:.preparing(trackID:"x")); try m.transition(to:.playing(trackID:"x")); try m.transition(to:.paused(trackID:"x")); try m.transition(to:.playing(trackID:"x")); XCTAssertEqual(m.state,.playing(trackID:"x")) }
 func testCacheIdentityIsStableAndQualitySpecific(){ let a=AudioCacheIdentity(providerID:"p",trackID:"t",quality:"LOSSLESS",container:"FLAC"); let b=AudioCacheIdentity(providerID:"p",trackID:"t",quality:"lossless",container:"flac"); let c=AudioCacheIdentity(providerID:"p",trackID:"t",quality:"standard",container:"flac"); XCTAssertEqual(a,b); XCTAssertNotEqual(a.storageKey,c.storageKey) }
}
