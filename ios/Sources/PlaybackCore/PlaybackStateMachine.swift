import Foundation
public enum PlaybackFailure:String,Equatable,Sendable { case resolveFailed, networkUnavailable, invalidAudioResponse, decoderFailed, cancelled }
public enum PlaybackState:Equatable,Sendable {
 case idle, preparing(trackID:String), playing(trackID:String), paused(trackID:String), failed(trackID:String,reason:PlaybackFailure)
 public var trackID:String? { switch self { case .idle:return nil; case let .preparing(id),let .playing(id),let .paused(id),let .failed(id,_):return id } }
}
public enum PlaybackTransitionError:Error,Equatable { case invalidTransition(from:PlaybackState,to:PlaybackState) }
public struct PlaybackStateMachine:Sendable {
 public private(set) var state:PlaybackState = .idle
 public init(){}
 public mutating func transition(to next:PlaybackState)throws {
  let allowed:Bool
  switch (state,next) {
  case (.idle,.preparing),(.preparing,.playing),(.preparing,.failed),(.preparing,.preparing),(.preparing,.idle),
       (.playing,.paused),(.playing,.preparing),(.playing,.failed),(.playing,.idle),
       (.paused,.playing),(.paused,.preparing),(.paused,.idle),(.failed,.preparing),(.failed,.idle): allowed=true
  default: allowed=false
  }
  guard allowed else { throw PlaybackTransitionError.invalidTransition(from:state,to:next) }; state=next
 }
}
