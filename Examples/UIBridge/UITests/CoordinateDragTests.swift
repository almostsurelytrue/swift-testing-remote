import UITesting

@MainActor
@Suite(.launchesApp(arguments: ["-CoordinateDragDemo"]))
struct CoordinateDragTests {
    @Test
    func normalizedEndpointsAndCenterDrag() async throws {
        let app = LaunchedApp.current
        let tile = app[AccessibilityID("dragTile")]
        let canvas = app[AccessibilityID("dragCanvas")]
        let bounds = try await canvas.read(\.frame)
        try await tile.press(for: .milliseconds(400), fromNormalizedPoint: CGPoint(x: 0.5, y: 0.5),
                             thenDragTo: canvas, toNormalizedPoint: CGPoint(x: 0.75, y: 0.8),
                             velocity: .slow, thenHoldFor: .milliseconds(100))
        try await app.staticTexts["completedDrags"].wait(until: .label("Completed drags: 1"))
        var frame = try await tile.read(\.frame)
        #expect(abs(frame.midX - (bounds.minX + bounds.width * 0.75)) < 3)
        #expect(abs(frame.midY - (bounds.minY + bounds.height * 0.8)) < 3)

        let offset = CGSize(width: frame.width * 0.25, height: frame.height * 0.25)
        try await tile.press(for: .milliseconds(400), fromNormalizedPoint: CGPoint(x: 0.25, y: 0.25),
                             thenDragTo: canvas, toNormalizedPoint: CGPoint(x: 0.35, y: 0.4),
                             velocity: .slow)
        try await app.staticTexts["completedDrags"].wait(until: .label("Completed drags: 2"))
        frame = try await tile.read(\.frame)
        #expect(abs(frame.midX - (bounds.minX + bounds.width * 0.35 + offset.width)) < 3)
        #expect(abs(frame.midY - (bounds.minY + bounds.height * 0.4 + offset.height)) < 3)

        // Without points, the drag goes from center to center.
        try await tile.press(for: .milliseconds(400), thenDragTo: canvas, velocity: .slow)
        try await app.staticTexts["completedDrags"].wait(until: .label("Completed drags: 3"))
        frame = try await tile.read(\.frame)
        #expect(abs(frame.midX - bounds.midX) < 3)
        #expect(abs(frame.midY - bounds.midY) < 3)
    }

    @Test
    func invalidEndpointDoesNotStartGesture() async throws {
        let app = LaunchedApp.current
        let tile = app[AccessibilityID("dragTile")]
        let before = try await tile.read(\.frame)
        try await withKnownIssue("Invalid normalized point is rejected before touch") {
            try await tile.press(for: .milliseconds(400), fromNormalizedPoint: CGPoint(x: -0.1, y: 0.5),
                                 thenDragTo: app[AccessibilityID("dragCanvas")],
                                 toNormalizedPoint: CGPoint(x: 0.5, y: 0.5))
            Issue.record("unreachable after rejected point")
        } matching: { issue in
            issue.comments.map(\.rawValue).joined().contains("finite normalized points")
        }
        #expect(app.staticTexts["completedDrags"].label == "Completed drags: 0")
        #expect(tile.frame == before)
    }
}
