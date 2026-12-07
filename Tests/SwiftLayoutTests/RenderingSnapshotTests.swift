import SwiftUI
import XCTest
@testable import SwiftLayout

/// Snapshots of what the Swift side actually draws: path construction from
/// engine segments, arrowhead triangles, label placement, canvas placement,
/// and a rasterized `GraphVisualizationView`.
final class RenderingSnapshotTests: XCTestCase {
    @MainActor
    func testDrawablePathAndPlacementSceneMatchesSnapshot() async {
        let coordinator = await makeSnapshotCoordinator()
        XCTAssertNil(coordinator.lastError)

        let state = SnapshotRenderingState(
            coordinator: coordinator,
            placementBounds: CGRect(x: -140, y: -90, width: 280, height: 180),
            canvasSize: CGSize(width: 400, height: 300)
        )
        assertTextSnapshot(
            SnapshotStore.encodeJSON(state),
            named: "rendering-cycle.json"
        )
    }

    @MainActor
    func testGraphVisualizationImageMatchesSnapshot() async throws {
        guard #available(macOS 13.0, *) else {
            throw XCTSkip("ImageRenderer requires macOS 13")
        }

        let coordinator = await makeSnapshotCoordinator()
        XCTAssertNil(coordinator.lastError)

        let canvasSize = CGSize(width: 360, height: 260)
        let offset = GraphPlacement.offset(
            boundingBox: coordinator.boundingBox,
            canvasSize: canvasSize,
            anchor: .center,
            padding: 24,
            nodeMargin: 24
        )
        let view = SnapshotGraphView(coordinator: coordinator, offset: offset)
            .frame(width: canvasSize.width, height: canvasSize.height)
            .environment(\.colorScheme, .light)

        let image = try XCTUnwrap(SnapshotStore.render(view, size: canvasSize))
        assertImageSnapshot(image, named: "graph-visualization.png")
    }
}

private struct SnapshotGraphView: View {
    @ObservedObject var coordinator: GraphLayoutCoordinator<SnapshotNode>
    let offset: CGSize

    var body: some View {
        ZStack {
            Color.white
            GraphVisualizationView(
                coordinator: coordinator,
                offset: offset,
                nodeContent: { node in
                    AnyView(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(node.color)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.black, lineWidth: 1)
                            )
                            .frame(
                                width: CGFloat(node.width),
                                height: CGFloat(node.height)
                            )
                    )
                },
                edgeLabelContent: { _ in
                    // Deliberately text-free so rasterization stays stable
                    // across architectures and OS updates. Label text and
                    // position are pinned by the JSON snapshots.
                    AnyView(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(red: 0.95, green: 0.7, blue: 0.2))
                            .frame(width: 28, height: 14)
                    )
                }
            )
        }
    }
}

private extension SnapshotNode {
    var color: Color {
        switch name {
        case "start": return Color(red: 0.16, green: 0.32, blue: 0.6)
        case "end": return Color(red: 0.1, green: 0.55, blue: 0.45)
        default: return Color(red: 0.55, green: 0.3, blue: 0.6)
        }
    }
}
