import SwiftUI

struct PronunciationFlow: Layout {
    // Intrinsic syllable sizes are independent of the wrapping width. SwiftUI
    // invalidates this cache when the subviews (including their fonts) change.
    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        arrange(width: proposal.width ?? .greatestFiniteMagnitude, sizes: cache)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        _ = arrange(width: bounds.width, sizes: cache) { index, point in
            let size = cache[index]
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                                  proposal: ProposedViewSize(width: min(bounds.width, size.width), height: size.height))
        }
    }

    private func arrange(width: CGFloat, sizes: [CGSize], place: (Int, CGPoint) -> Void = { _, _ in }) -> CGSize {
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, maximum: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            if x > 0 && x + size.width > width { x = 0; y += height + 4; height = 0 }
            place(index, CGPoint(x: x, y: y))
            x += size.width + 8
            maximum = max(maximum, x - 8); height = max(height, size.height)
        }
        return CGSize(width: min(width, maximum), height: y + height)
    }
}
