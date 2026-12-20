import AppKit

/// Lightweight CoreGraphics view rendering a Japanese pitch accent mora diagram
/// (Low/High connected graph + particle drop node + `[n]` pattern pill).
@MainActor
public final class YomitanPitchAccentView: NSView {
    private let morae: [String]
    private let pattern: YomitanPitchPattern
    private let highLevels: [Bool]
    private let particleHigh: Bool

    private static let stepWidth: CGFloat = 20
    private static let leftPadding: CGFloat = 6
    private static let topY: CGFloat = 24
    private static let bottomY: CGFloat = 12
    private static let textY: CGFloat = 2
    private static let badgeWidth: CGFloat = 78

    public init(reading: String, pattern: YomitanPitchPattern) {
        let baseReading = pattern.reading.isEmpty ? reading : pattern.reading
        let morae = YomitanJapanese.splitMorae(baseReading)
        self.morae = morae
        self.pattern = pattern

        // Japanese pitch accent rules:
        // pos == 0: L H H... (particle H)
        // pos == 1: H L L... (particle L)
        // pos >= 2: L H..(pos-1) L... (particle L)
        var levels: [Bool] = []
        levels.reserveCapacity(morae.count)
        for index in morae.indices {
            switch pattern.position {
            case 0:
                levels.append(index > 0)
            case 1:
                levels.append(index == 0)
            default:
                levels.append(index > 0 && index < pattern.position)
            }
        }
        self.highLevels = levels
        self.particleHigh = (pattern.position == 0 && !morae.isEmpty)

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var intrinsicContentSize: NSSize {
        let graphWidth = Self.leftPadding + CGFloat(morae.count + 1) * Self.stepWidth + 10
        return NSSize(width: graphWidth + Self.badgeWidth, height: 36)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !morae.isEmpty else { return }

        let accentColor: NSColor = switch pattern.position {
        case 0: .systemBlue
        case 1: .systemRed
        default: pattern.position == morae.count ? .systemGreen : .systemOrange
        }

        var points: [NSPoint] = []
        points.reserveCapacity(morae.count + 1)

        for i in morae.indices {
            let x = Self.leftPadding + CGFloat(i) * Self.stepWidth + Self.stepWidth / 2
            let y = highLevels[i] ? Self.topY : Self.bottomY
            points.append(NSPoint(x: x, y: y))
        }
        let particlePoint = NSPoint(
            x: Self.leftPadding + CGFloat(morae.count) * Self.stepWidth + Self.stepWidth / 2,
            y: particleHigh ? Self.topY : Self.bottomY
        )
        points.append(particlePoint)

        // Draw connecting line
        let linePath = NSBezierPath()
        linePath.lineWidth = 1.6
        for (i, pt) in points.enumerated() {
            if i == 0 {
                linePath.move(to: pt)
            } else {
                linePath.line(to: pt)
            }
        }
        accentColor.withAlphaComponent(0.85).setStroke()
        linePath.stroke()

        // Draw mora nodes + characters
        let kanaAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ]
        let particleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]

        for i in morae.indices {
            let pt = points[i]
            let isDevoiced = pattern.devoicePositions.contains(i + 1)
            let isNasal = pattern.nasalPositions.contains(i + 1)

            let radius: CGFloat = 3.2
            let circle = NSBezierPath(
                ovalIn: NSRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
            )
            if isDevoiced {
                NSColor.windowBackgroundColor.setFill()
                circle.fill()
                accentColor.setStroke()
                circle.lineWidth = 1.4
                circle.stroke()
            } else {
                accentColor.setFill()
                circle.fill()
            }

            if isNasal {
                let ring = NSBezierPath(
                    ovalIn: NSRect(x: pt.x - 5.2, y: pt.y - 5.2, width: 10.4, height: 10.4)
                )
                ring.lineWidth = 0.9
                accentColor.withAlphaComponent(0.65).setStroke()
                ring.stroke()
            }

            let kanaStr = NSAttributedString(string: morae[i], attributes: kanaAttrs)
            let size = kanaStr.size()
            kanaStr.draw(at: NSPoint(x: pt.x - size.width / 2, y: Self.textY - 2))
        }

        // Trailing particle marker (open triangle/circle)
        let pRadius: CGFloat = 3.0
        let particleCircle = NSBezierPath(
            ovalIn: NSRect(
                x: particlePoint.x - pRadius,
                y: particlePoint.y - pRadius,
                width: pRadius * 2,
                height: pRadius * 2
            )
        )
        NSColor.windowBackgroundColor.setFill()
        particleCircle.fill()
        accentColor.setStroke()
        particleCircle.lineWidth = 1.4
        particleCircle.stroke()

        let caretStr = NSAttributedString(string: "が", attributes: particleAttrs)
        let caretSize = caretStr.size()
        caretStr.draw(at: NSPoint(x: particlePoint.x - caretSize.width / 2, y: Self.textY - 2))

        // Badge on right: "[0] 平板" or "[2] 尾高"
        let categoryLabel: String
        if pattern.position == 0 {
            categoryLabel = "平板"
        } else if pattern.position == 1 {
            categoryLabel = "頭高"
        } else if pattern.position == morae.count {
            categoryLabel = "尾高"
        } else {
            categoryLabel = "中高"
        }

        let badgeRect = NSRect(
            x: Self.leftPadding + CGFloat(morae.count + 1) * Self.stepWidth + 6,
            y: 10,
            width: 66,
            height: 18
        )
        let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 5, yRadius: 5)
        accentColor.withAlphaComponent(0.14).setFill()
        badgePath.fill()

        let badgeText = "[\(pattern.position)] \(categoryLabel)"
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: accentColor,
        ]
        let badgeStr = NSAttributedString(string: badgeText, attributes: badgeAttrs)
        let badgeSize = badgeStr.size()
        badgeStr.draw(at: NSPoint(
            x: badgeRect.midX - badgeSize.width / 2,
            y: badgeRect.midY - badgeSize.height / 2
        ))
    }
}
