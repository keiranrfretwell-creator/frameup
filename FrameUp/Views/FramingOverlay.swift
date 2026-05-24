import SwiftUI

struct FramingOverlay: View {
    let suggestions: [FramingSuggestion]
    let lockedIDs: Set<UUID>
    let viewSize: CGSize
    let imageAspect: CGFloat
    let onTap: (FramingSuggestion) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(suggestions) { suggestion in
                let display = displayRect(for: suggestion.rect)
                let isLocked = lockedIDs.contains(suggestion.id)

                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .stroke(Color.yellow.opacity(isLocked ? 1.0 : 0.85),
                                lineWidth: isLocked ? 4 : 2)
                        .frame(width: display.width, height: display.height)
                        .background(
                            isLocked
                                ? Color.yellow.opacity(0.10)
                                : Color.clear
                        )

                    if isLocked {
                        Image(systemName: "lock.fill")
                            .font(.caption.bold())
                            .foregroundColor(.black)
                            .padding(5)
                            .background(Color.yellow)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .offset(x: 6, y: 6)
                    }
                }
                .frame(width: display.width, height: display.height,
                       alignment: .topLeading)
                .offset(x: display.minX, y: display.minY)
                .contentShape(Rectangle())
                .onTapGesture { onTap(suggestion) }
                .animation(.easeInOut(duration: 0.25), value: display)
            }
        }
        .frame(width: viewSize.width, height: viewSize.height,
               alignment: .topLeading)
    }

    /// Map a normalized image-space rect (top-left origin) into the preview
    /// view's coordinate space, accounting for `.resizeAspectFill` cropping.
    private func displayRect(for normalized: CGRect) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0, imageAspect > 0 else {
            return .zero
        }
        let viewAspect = viewSize.width / viewSize.height

        let displayedW: CGFloat
        let displayedH: CGFloat
        if imageAspect > viewAspect {
            displayedH = viewSize.height
            displayedW = displayedH * imageAspect
        } else {
            displayedW = viewSize.width
            displayedH = displayedW / imageAspect
        }
        let offsetX = (viewSize.width - displayedW) / 2
        let offsetY = (viewSize.height - displayedH) / 2

        return CGRect(
            x: normalized.minX * displayedW + offsetX,
            y: normalized.minY * displayedH + offsetY,
            width: normalized.width * displayedW,
            height: normalized.height * displayedH
        )
    }
}
