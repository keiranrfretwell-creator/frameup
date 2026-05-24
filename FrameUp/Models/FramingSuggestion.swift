import CoreGraphics
import Foundation

/// A photo opportunity Vision spotted in the current view. `rect` is in
/// normalized image coordinates with a top-left origin (x,y in 0..1) and
/// already includes a small breathing-room padding around the subject.
/// `anchor` is the underlying subject bounding box that produced the rect;
/// it's optional because Live mode doesn't need it — Coach mode reads it
/// once at lock time to seed the rigid-tracking pipeline.
struct FramingSuggestion: Identifiable, Equatable {
    let id: UUID
    let rect: CGRect
    let score: Float
    let anchor: CGRect?

    init(id: UUID = UUID(),
         rect: CGRect,
         score: Float,
         anchor: CGRect? = nil) {
        self.id = id
        self.rect = rect
        self.score = score
        self.anchor = anchor
    }
}
