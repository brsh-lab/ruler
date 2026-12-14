import AppKit
import SwiftUI

enum DICOMTool: String, CaseIterable {
    case browse, cursor, window, pan, zoom, length, trajectory

    var drawsLine: Bool { self == .length || self == .trajectory }

    var title: String {
        switch self {
        case .browse: ui("Browse slices")
        case .cursor: ui("3D Cursor")
        case .window: ui("Brightness and contrast")
        case .pan: ui("Pan")
        case .zoom: ui("Zoom")
        case .length: ui("Length")
        case .trajectory: ui("Trajectory")
        }
    }

    var symbol: String {
        switch self {
        case .browse: "square.stack"
        case .cursor: "scope"
        case .window: "circle.lefthalf.filled"
        case .pan: "hand.raised"
        case .zoom: "magnifyingglass"
        case .length: "ruler"
        case .trajectory: "point.topleft.down.to.point.bottomright.filled.curvepath"
        }
    }
}

struct DICOMLength: Identifiable, Codable, Equatable {
    var id = UUID()
    let plane: DICOMPlane
    let slice: Int
    let start: CGPoint
    let end: CGPoint

    func millimeters(in volume: DICOMVolume) -> Double {
        hypot((end.x - start.x) * volume.spacing[plane.horizontal],
              (end.y - start.y) * volume.spacing[plane.vertical])
    }
}

struct DICOMSliceView: NSViewRepresentable {
    let volume: DICOMVolume
    let plane: DICOMPlane
    let position: SIMD3<Int>
    let displayWindow: DICOMWindow
    let tool: DICOMTool
    let showCursor: Bool
    let reset: UUID
    let lengths: [DICOMLength]
    let trajectories: [DICOMLength]
    let activate: () -> Void
    let step: (Int) -> Void
    let moveCursor: (SIMD3<Int>) -> Void
    let applyWindow: (Double, Double) -> Void
    let addLine: (DICOMLength, DICOMTool) -> Void

    func makeNSView(context: Context) -> SliceCanvas { SliceCanvas() }
    func updateNSView(_ canvas: SliceCanvas, context: Context) { canvas.configure(self) }

    final class SliceCanvas: NSView {
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private var configuration: DICOMSliceView?
        private var image: NSImage?
        private var zoom: CGFloat = 1
        private var pan = CGPoint.zero
        private var last = CGPoint.zero
        private var dragStart = CGPoint.zero
        private var remainder: CGFloat = 0
        private var action: DICOMTool?
        private var firstLength: CGPoint?
        private var draft: DICOMLength?
        private var sliceScroll: CGFloat = 0

        func configure(_ next: DICOMSliceView) {
            let previous = configuration
            let identityChanged = previous?.volume !== next.volume || previous?.plane != next.plane
            let sliceChanged = identityChanged || previous?.position[next.plane.rawValue] != next.position[next.plane.rawValue]
            let windowChanged = previous?.displayWindow != next.displayWindow
            if identityChanged || previous?.reset != next.reset {
                zoom = 1
                pan = .zero
                sliceScroll = 0
            }
            if sliceChanged || previous?.tool != next.tool {
                firstLength = nil
                draft = nil
            }
            configuration = next
            if sliceChanged || windowChanged {
                image = next.volume.image(in: next.plane, index: next.position[next.plane.rawValue], window: next.displayWindow)
                    .map { NSImage(cgImage: $0, size: .zero) }
            }
            if previous?.plane != next.plane {
                setAccessibilityElement(true)
                setAccessibilityLabel(next.plane.name)
            }
            needsDisplay = true
        }

        private var imageRect: CGRect {
            guard let c = configuration else { return .zero }
            let width = Double(c.volume.size[c.plane.horizontal]) * c.volume.spacing[c.plane.horizontal]
            let height = Double(c.volume.size[c.plane.vertical]) * c.volume.spacing[c.plane.vertical]
            let scale = min(max(1, bounds.width - 36) / width, max(1, bounds.height - 44) / height) * zoom
            return CGRect(x: bounds.midX + pan.x - width * scale / 2, y: bounds.midY + pan.y - height * scale / 2,
                          width: width * scale, height: height * scale)
        }

        private func fromSlice(_ point: CGPoint, in c: DICOMSliceView) -> CGPoint {
            let rect = imageRect
            return CGPoint(x: rect.minX + (point.x + 0.5) * rect.width / Double(c.volume.size[c.plane.horizontal]),
                           y: rect.minY + (point.y + 0.5) * rect.height / Double(c.volume.size[c.plane.vertical]))
        }

        private func toSlice(_ point: CGPoint, in c: DICOMSliceView) -> CGPoint? {
            let rect = imageRect
            guard rect.contains(point) else { return nil }
            let width = Double(c.volume.size[c.plane.horizontal]), height = Double(c.volume.size[c.plane.vertical])
            return CGPoint(x: min(width - 1, max(0, (point.x - rect.minX) * width / rect.width - 0.5)),
                           y: min(height - 1, max(0, (point.y - rect.minY) * height / rect.height - 0.5)))
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor(srgbRed: 0.057, green: 0.058, blue: 0.063, alpha: 1).setFill()
            bounds.fill()
            guard let c = configuration else { return }
            let rect = imageRect
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: bounds).addClip()
            image?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if c.showCursor {
                let p = fromSlice(c.plane.sliceCoordinates(c.position, size: c.volume.size), in: c)
                let horizontalPlane: DICOMPlane = c.plane == .axial ? .coronal : .axial
                let verticalPlane: DICOMPlane = c.plane == .sagittal ? .coronal : .sagittal
                line(CGPoint(x: rect.minX, y: p.y), CGPoint(x: p.x - 6, y: p.y), horizontalPlane.color)
                line(CGPoint(x: p.x + 6, y: p.y), CGPoint(x: rect.maxX, y: p.y), horizontalPlane.color)
                line(CGPoint(x: p.x, y: rect.minY), CGPoint(x: p.x, y: p.y - 6), verticalPlane.color)
                line(CGPoint(x: p.x, y: p.y + 6), CGPoint(x: p.x, y: rect.maxY), verticalPlane.color)
            }

            for length in c.lengths where length.plane == c.plane && length.slice == c.position[c.plane.rawValue] {
                draw(length, in: c)
            }
            for line in c.trajectories where line.plane == c.plane && line.slice == c.position[c.plane.rawValue] {
                draw(line, in: c, color: .systemTeal)
            }
            if let draft { draw(draft, in: c, color: action == .trajectory ? .systemTeal : .systemYellow) }
            else if let firstLength {
                let point = fromSlice(firstLength, in: c)
                NSColor.systemYellow.setFill()
                NSBezierPath(ovalIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)).fill()
            }
            NSGraphicsContext.restoreGraphicsState()

            guard c.volume.patientGeometry else { return }
            let edges = c.plane.edges
            badge(edges.top, at: CGPoint(x: bounds.midX, y: 12))
            badge(edges.left, at: CGPoint(x: 12, y: bounds.midY))
            badge(edges.right, at: CGPoint(x: bounds.maxX - 12, y: bounds.midY))
            badge(edges.bottom, at: CGPoint(x: bounds.midX, y: bounds.maxY - 12))
        }

        private func line(_ p: CGPoint, _ q: CGPoint, _ color: NSColor) {
            color.setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1
            path.move(to: p)
            path.line(to: q)
            path.stroke()
        }

        private func badge(_ title: String, at point: CGPoint, color: NSColor = .white) {
            let text = NSAttributedString(string: title, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: color,
            ])
            let size = text.size()
            let rect = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                              width: size.width, height: size.height)
            NSColor.black.withAlphaComponent(0.65).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: -3, dy: -1), xRadius: 3, yRadius: 3).fill()
            text.draw(in: rect)
        }

        private func draw(_ length: DICOMLength, in c: DICOMSliceView, color: NSColor = .systemYellow) {
            let p = fromSlice(length.start, in: c), q = fromSlice(length.end, in: c)
            line(p, q, color)
            color.setFill()
            for endpoint in [p, q] {
                NSBezierPath(ovalIn: CGRect(x: endpoint.x - 2, y: endpoint.y - 2, width: 4, height: 4)).fill()
            }
            let label = ui("%@ mm", length.millimeters(in: c.volume).formatted(.number.precision(.fractionLength(1))))
            badge(label, at: CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2 - 12), color: color)
        }

        private func begin(_ event: NSEvent, tool: DICOMTool) {
            guard let c = configuration, !tool.drawsLine || c.volume.calibrated,
                  tool != .trajectory || c.volume.patientGeometry else { return }
            window?.makeFirstResponder(self)
            c.activate()
            last = convert(event.locationInWindow, from: nil)
            dragStart = last
            remainder = 0
            action = tool
            if tool == .cursor { placeCursor(last, in: c) }
        }

        private func placeCursor(_ point: CGPoint, in c: DICOMSliceView) {
            guard let point = toSlice(point, in: c) else { return }
            var index = c.position
            index[c.plane.horizontal] = Int(point.x.rounded())
            let row = Int(point.y.rounded())
            index[c.plane.vertical] = c.plane.descending ? c.volume.size[c.plane.vertical] - 1 - row : row
            c.moveCursor(index)
        }

        private func drag(_ event: NSEvent) {
            guard let c = configuration, let action else { return }
            let p = convert(event.locationInWindow, from: nil)
            let dx = p.x - last.x, dy = p.y - last.y
            switch action {
            case .browse:
                remainder += dy
                let delta = Int(remainder / 5)
                if delta != 0 { remainder -= CGFloat(delta) * 5; c.step(delta) }
            case .cursor:
                placeCursor(p, in: c)
            case .window:
                c.applyWindow(dx, -dy)
            case .pan:
                pan.x += dx
                pan.y += dy
                needsDisplay = true
            case .zoom:
                setZoom(exp(-dy / 160), at: dragStart)
            case .length, .trajectory:
                if let p0 = firstLength ?? toSlice(dragStart, in: c), let p1 = toSlice(p, in: c) {
                    draft = DICOMLength(plane: c.plane, slice: c.position[c.plane.rawValue], start: p0, end: p1)
                    needsDisplay = true
                }
            }
            last = p
        }

        private func finish(_ event: NSEvent) {
            defer { action = nil }
            guard let action, action.drawsLine, action == configuration?.tool, let c = configuration else { return }
            let point = convert(event.locationInWindow, from: nil)
            if let p = toSlice(point, in: c) {
                if let p0 = firstLength ?? (hypot(point.x - dragStart.x, point.y - dragStart.y) > 3 ? toSlice(dragStart, in: c) : nil) {
                    if p0 != p {
                        c.addLine(DICOMLength(plane: c.plane, slice: c.position[c.plane.rawValue], start: p0, end: p), action)
                    }
                    firstLength = nil
                } else {
                    firstLength = p
                }
            }
            draft = nil
            needsDisplay = true
        }

        private func setZoom(_ factor: CGFloat, at point: CGPoint) {
            let newZoom = min(16, max(0.12, zoom * factor))
            let ratio = newZoom / zoom
            pan.x = point.x - bounds.midX - (point.x - bounds.midX - pan.x) * ratio
            pan.y = point.y - bounds.midY - (point.y - bounds.midY - pan.y) * ratio
            zoom = newZoom
            needsDisplay = true
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) || event.modifierFlags.contains(.option) {
                begin(event, tool: .window)
            } else if event.modifierFlags.contains(.shift) {
                begin(event, tool: .pan)
            } else {
                begin(event, tool: configuration?.tool ?? .browse)
            }
        }
        override func mouseDragged(with event: NSEvent) { drag(event) }
        override func mouseUp(with event: NSEvent) { finish(event) }
        override func rightMouseDown(with event: NSEvent) { begin(event, tool: .zoom) }
        override func rightMouseDragged(with event: NSEvent) { drag(event) }
        override func rightMouseUp(with event: NSEvent) { finish(event) }
        override func otherMouseDown(with event: NSEvent) {
            switch event.buttonNumber {
            case 2: begin(event, tool: .window)
            case 3: begin(event, tool: .pan)
            case 4: begin(event, tool: .length)
            default: super.otherMouseDown(with: event)
            }
        }
        override func otherMouseDragged(with event: NSEvent) { drag(event) }
        override func otherMouseUp(with event: NSEvent) { finish(event) }

        override func magnify(with event: NSEvent) {
            configuration?.activate()
            setZoom(max(0.05, 1 + event.magnification), at: convert(event.locationInWindow, from: nil))
        }

        override func scrollWheel(with event: NSEvent) {
            guard let c = configuration, event.scrollingDeltaY != 0 else { return }
            c.activate()
            if !event.modifierFlags.intersection([.command, .control]).isEmpty {
                setZoom(exp(event.scrollingDeltaY / 55), at: convert(event.locationInWindow, from: nil))
            } else if event.hasPreciseScrollingDeltas {
                if event.phase == .began { sliceScroll = 0 }
                sliceScroll -= event.scrollingDeltaY
                let requested = Int(sliceScroll / 9)
                if requested != 0 { sliceScroll -= CGFloat(requested) * 9; c.step(requested) }
            } else {
                c.step(event.scrollingDeltaY > 0 ? -1 : 1)
            }
        }
    }
}
