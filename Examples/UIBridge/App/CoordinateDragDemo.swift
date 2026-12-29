import SwiftUI

/// A normal draggable view, independent of any Calendar geometry or model.
struct CoordinateDragDemo: View {
    @State private var center = CGPoint(x: 80, y: 100)
    @State private var translation = CGSize.zero
    @State private var completedDrags = 0

    var body: some View {
        VStack(spacing: 24) {
            Text("Coordinate dragging")
            ZStack(alignment: .topLeading) {
                Color.gray.opacity(0.15)
                RoundedRectangle(cornerRadius: 10)
                    .fill(.blue)
                    .frame(width: 80, height: 80)
                    .position(x: center.x + translation.width, y: center.y + translation.height)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { translation = $0.translation }
                        .onEnded {
                            center.x += $0.translation.width
                            center.y += $0.translation.height
                            translation = .zero
                            completedDrags += 1
                        })
                    .accessibilityElement()
                    .accessibilityLabel("Draggable tile")
                    .accessibilityIdentifier("dragTile")
            }
            .frame(width: 320, height: 320)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("dragCanvas")
            Text("Completed drags: \(completedDrags)").accessibilityIdentifier("completedDrags")
        }
    }
}
