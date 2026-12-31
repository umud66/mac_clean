import CoreGraphics
import Foundation

public struct BubbleItem: Identifiable, Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        case node(FileNode)
        case others(count: Int, totalSize: UInt64)
    }

    public let id: String
    public let content: Content
    public let title: String
    public let size: UInt64
    public let center: CGPoint
    public let radius: CGFloat

    public init(
        id: String,
        content: Content,
        title: String,
        size: UInt64,
        center: CGPoint,
        radius: CGFloat
    ) {
        self.id = id
        self.content = content
        self.title = title
        self.size = size
        self.center = center
        self.radius = radius
    }

    public var node: FileNode? {
        if case let .node(n) = content { return n }
        return nil
    }
}

/// Computes a CleanMyMac Space Lens style organic proportional bubble packing layout.
/// Largest items sit near the center; smaller items pack tightly around them without overlap.
public enum BubbleLayout {
    private struct DraftBubble {
        let id: String
        let content: BubbleItem.Content
        let title: String
        let size: UInt64
        var radius: CGFloat
        var x: CGFloat = 0
        var y: CGFloat = 0
    }

    public static func layout(
        nodes: [FileNode],
        in canvasSize: CGSize,
        useAllocatedSize: Bool = true,
        maxBubbles: Int = 22
    ) -> [BubbleItem] {
        guard canvasSize.width > 40, canvasSize.height > 40, !nodes.isEmpty else {
            return []
        }

        let sorted = nodes.sorted {
            $0.displaySize(useAllocated: useAllocatedSize) > $1.displaySize(useAllocated: useAllocatedSize)
        }

        var drafts: [DraftBubble] = []
        let primaryLimit = max(1, maxBubbles - 1)
        let primaryNodes = Array(sorted.prefix(primaryLimit))
        let overflowNodes = sorted.count > primaryLimit ? Array(sorted.dropFirst(primaryLimit)) : []

        let maxSize = max(1, primaryNodes.first?.displaySize(useAllocated: useAllocatedSize) ?? 1)

        // Use area-proportional radius with a gentle floor so small items remain clickable.
        func rawRadius(for bytes: UInt64) -> CGFloat {
            let ratio = Double(bytes) / Double(maxSize)
            let sqrtRatio = sqrt(max(0.0, ratio))
            return CGFloat(24.0 + 76.0 * sqrtRatio)
        }

        for node in primaryNodes {
            let sz = node.displaySize(useAllocated: useAllocatedSize)
            drafts.append(DraftBubble(
                id: node.id,
                content: .node(node),
                title: node.name,
                size: sz,
                radius: rawRadius(for: sz)
            ))
        }

        if !overflowNodes.isEmpty {
            let overflowTotal = overflowNodes.reduce(UInt64(0)) { $0 &+ $1.displaySize(useAllocated: useAllocatedSize) }
            drafts.append(DraftBubble(
                id: "__others__",
                content: .others(count: overflowNodes.count, totalSize: overflowTotal),
                title: "其他 \(overflowNodes.count) 项",
                size: overflowTotal,
                radius: max(26, min(58, rawRadius(for: overflowTotal)))
            ))
        }

        // Pack circles organically around (0, 0) using golden-angle candidate search
        // plus tight tangent placement to minimize wasted space.
        let padding: CGFloat = 5.0
        var placed: [DraftBubble] = []
        placed.reserveCapacity(drafts.count)

        for var bubble in drafts {
            if placed.isEmpty {
                bubble.x = 0
                bubble.y = 0
                placed.append(bubble)
                continue
            }

            if placed.count == 1 {
                let first = placed[0]
                let dist = first.radius + bubble.radius + padding
                bubble.x = dist * cos(0.35)
                bubble.y = dist * sin(0.35)
                placed.append(bubble)
                continue
            }

            // Try tangent positions against pairs of already placed circles, choosing
            // the non-overlapping candidate closest to the origin.
            var bestPos: CGPoint?
            var bestDistSq: CGFloat = .greatestFiniteMagnitude

            for i in 0..<placed.count {
                for j in (i + 1)..<placed.count {
                    let candidates = tangentCandidates(
                        c1: placed[i],
                        c2: placed[j],
                        r: bubble.radius,
                        padding: padding
                    )
                    for candidate in candidates {
                        if !overlapsAny(point: candidate, radius: bubble.radius, placed: placed, padding: padding - 0.5) {
                            let dSq = candidate.x * candidate.x + candidate.y * candidate.y
                            if dSq < bestDistSq {
                                bestDistSq = dSq
                                bestPos = candidate
                            }
                        }
                    }
                }
            }

            // Fallback spiral search if no tangent pair was free
            if bestPos == nil {
                var angle: CGFloat = 0
                var radial: CGFloat = placed[0].radius + bubble.radius + padding
                for _ in 0..<360 {
                    let candidate = CGPoint(x: radial * cos(angle), y: radial * sin(angle))
                    if !overlapsAny(point: candidate, radius: bubble.radius, placed: placed, padding: padding) {
                        bestPos = candidate
                        break
                    }
                    angle += 0.35
                    radial += 1.2
                }
            }

            if let pos = bestPos {
                bubble.x = pos.x
                bubble.y = pos.y
            }
            placed.append(bubble)
        }

        // Compute bounding box of packed cluster and scale+center to fit canvasSize
        var minX: CGFloat = .greatestFiniteMagnitude
        var maxX: CGFloat = -.greatestFiniteMagnitude
        var minY: CGFloat = .greatestFiniteMagnitude
        var maxY: CGFloat = -.greatestFiniteMagnitude

        for b in placed {
            minX = min(minX, b.x - b.radius)
            maxX = max(maxX, b.x + b.radius)
            minY = min(minY, b.y - b.radius)
            maxY = max(maxY, b.y + b.radius)
        }

        let clusterWidth = max(1, maxX - minX)
        let clusterHeight = max(1, maxY - minY)
        let margin: CGFloat = 24
        let availWidth = max(40, canvasSize.width - margin * 2)
        let availHeight = max(40, canvasSize.height - margin * 2)

        let scale = min(availWidth / clusterWidth, availHeight / clusterHeight, 1.35)
        let clusterCenterX = (minX + maxX) / 2
        let clusterCenterY = (minY + maxY) / 2
        let canvasCenterX = canvasSize.width / 2
        let canvasCenterY = canvasSize.height / 2

        return placed.map { b in
            let cx = canvasCenterX + (b.x - clusterCenterX) * scale
            let cy = canvasCenterY + (b.y - clusterCenterY) * scale
            let r = max(16, b.radius * scale)
            return BubbleItem(
                id: b.id,
                content: b.content,
                title: b.title,
                size: b.size,
                center: CGPoint(x: cx, y: cy),
                radius: r
            )
        }
    }

    private static func overlapsAny(
        point: CGPoint,
        radius: CGFloat,
        placed: [DraftBubble],
        padding: CGFloat
    ) -> Bool {
        for other in placed {
            let dx = point.x - other.x
            let dy = point.y - other.y
            let minDist = radius + other.radius + padding
            if dx * dx + dy * dy < minDist * minDist {
                return true
            }
        }
        return false
    }

    private static func tangentCandidates(
        c1: DraftBubble,
        c2: DraftBubble,
        r: CGFloat,
        padding: CGFloat
    ) -> [CGPoint] {
        let r1 = c1.radius + r + padding
        let r2 = c2.radius + r + padding
        let dx = c2.x - c1.x
        let dy = c2.y - c1.y
        let d = hypot(dx, dy)
        guard d > 0.001, d < r1 + r2, d > abs(r1 - r2) else {
            return []
        }

        let a = (r1 * r1 - r2 * r2 + d * d) / (2 * d)
        let hSq = r1 * r1 - a * a
        guard hSq >= 0 else { return [] }
        let h = sqrt(hSq)

        let xm = c1.x + a * dx / d
        let ym = c1.y + a * dy / d
        let rx = -dy * (h / d)
        let ry = dx * (h / d)

        return [
            CGPoint(x: xm + rx, y: ym + ry),
            CGPoint(x: xm - rx, y: ym - ry)
        ]
    }
}
