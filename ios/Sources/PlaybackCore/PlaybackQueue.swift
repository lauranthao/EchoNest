import Foundation
public struct Track: Codable, Equatable, Identifiable, Sendable {
 public let id: String; public let title: String; public let artist: String
 public init(id: String, title: String, artist: String) { self.id=id; self.title=title; self.artist=artist }
}
public struct PlaybackQueue: Equatable, Sendable {
 public private(set) var tracks:[Track]; public private(set) var currentTrackID:String?
 public init(tracks:[Track]=[], currentTrackID:String?=nil) {
  var seen=Set<String>(); self.tracks=tracks.filter{seen.insert($0.id).inserted}; self.currentTrackID=currentTrackID
  if let id=currentTrackID, !self.tracks.contains(where:{$0.id==id}) { self.tracks.insert(Track(id:id,title:"",artist:""),at:0) }
 }
 public mutating func play(_ track:Track) {
  if let i=tracks.firstIndex(where:{$0.id==track.id}) { tracks[i]=track } else { tracks.insert(track,at:0) }
  currentTrackID=track.id
 }
 public mutating func remove(trackID:String) { tracks.removeAll{$0.id==trackID}; if currentTrackID==trackID { currentTrackID=nil } }
 public func next(after id:String?=nil)->Track? {
  guard let key=id ?? currentTrackID, let i=tracks.firstIndex(where:{$0.id==key}), tracks.indices.contains(i+1) else{return nil}
  return tracks[i+1]
 }
}
