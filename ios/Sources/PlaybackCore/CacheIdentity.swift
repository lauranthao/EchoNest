import Foundation
/// Cache identity must never depend on an expiring or signed stream URL.
public struct AudioCacheIdentity:Hashable,Codable,Sendable {
 public let providerID:String; public let trackID:String; public let quality:String; public let container:String
 public init(providerID:String,trackID:String,quality:String,container:String) {
  self.providerID=providerID; self.trackID=trackID; self.quality=quality.lowercased(); self.container=container.lowercased()
 }
 public var storageKey:String { [providerID,trackID,quality,container].map{$0.replacingOccurrences(of:"%",with:"%25").replacingOccurrences(of:"|",with:"%7C")}.joined(separator:"|") }
}
