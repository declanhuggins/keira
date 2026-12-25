import AppKit
import SwiftUI

/// A native macOS slider whose second click resets before AppKit moves the knob.
/// SwiftUI remains the source of truth; AppKit owns only pointer interpretation.
struct ResettableSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let minimumDragInterval: TimeInterval
    let onReset: () -> Void

    init(
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double? = nil,
        minimumDragInterval: TimeInterval = 0,
        onReset: @escaping () -> Void
    ) {
        _value = value
        self.range = range
        self.step = step
        self.minimumDragInterval = minimumDragInterval
        self.onReset = onReset
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(value: $value, range: range, step: step, onReset: onReset)
    }

    func makeNSView(context: Context) -> DoubleClickResetNSSlider {
        let slider = DoubleClickResetNSSlider(
            value: value,
            minValue: range.lowerBound,
            maxValue: range.upperBound,
            target: context.coordinator,
            action: #selector(Coordinator.valueChanged(_:))
        )
        slider.minimumDragInterval = minimumDragInterval
        slider.controlSize = .small
        slider.isContinuous = true
        slider.onDoubleClickReset = context.coordinator.reset
        return slider
    }

    func updateNSView(_ slider: DoubleClickResetNSSlider, context: Context) {
        slider.minimumDragInterval = minimumDragInterval
        context.coordinator.value = $value
        context.coordinator.range = range
        context.coordinator.step = step
        context.coordinator.onReset = onReset
        // SwiftUI may reconcile an older binding snapshot while AppKit is
        // still tracking the pointer. Only sync the knob between gestures.
        guard !slider.isTrackingPointer else { return }
        if slider.minValue != range.lowerBound { slider.minValue = range.lowerBound }
        if slider.maxValue != range.upperBound { slider.maxValue = range.upperBound }
        if slider.doubleValue != value { slider.doubleValue = value }
    }

    @MainActor
    final class Coordinator: NSObject {
        var value: Binding<Double>
        var range: ClosedRange<Double>
        var step: Double?
        var onReset: () -> Void

        init(
            value: Binding<Double>,
            range: ClosedRange<Double>,
            step: Double?,
            onReset: @escaping () -> Void
        ) {
            self.value = value
            self.range = range
            self.step = step
            self.onReset = onReset
        }

        @objc func valueChanged(_ slider: NSSlider) {
            let resolvedValue = snapped(slider.doubleValue)
            if slider.doubleValue != resolvedValue { slider.doubleValue = resolvedValue }
            if value.wrappedValue != resolvedValue { value.wrappedValue = resolvedValue }
        }

        func reset(_ slider: DoubleClickResetNSSlider) {
            onReset()
            slider.doubleValue = value.wrappedValue
        }

        private func snapped(_ proposedValue: Double) -> Double {
            guard let step, step.isFinite, step > 0 else {
                return min(range.upperBound, max(range.lowerBound, proposedValue))
            }
            let steps = ((proposedValue - range.lowerBound) / step).rounded()
            return min(
                range.upperBound,
                max(range.lowerBound, range.lowerBound + (steps * step))
            )
        }
    }
}

final class DoubleClickResetNSSlider: NSSlider {
    var minimumDragInterval: TimeInterval = 0
    var onDoubleClickReset: (DoubleClickResetNSSlider) -> Void = { _ in }

    private(set) var isTrackingPointer = false

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        guard let window, let sliderCell = cell as? NSSliderCell, !isVertical else {
            if event.clickCount == 2 { onDoubleClickReset(self) }
            else { super.mouseDown(with: event) }
            return
        }

        // Track in view coordinates. AppKit can coalesce the last drag sample,
        // so commit the release point too. A second press that turns into a
        // drag is an adjustment, not a double-click reset.
        let knob = sliderCell.knobRect(flipped: isFlipped)
        let travel = bounds.width - knob.width
        guard travel > 0 else { return }
        let start = convert(event.locationInWindow, from: nil)
        let grab = knob.contains(start) ? start.x - knob.midX : 0
        isTrackingPointer = true
        sliderCell.isHighlighted = true
        defer {
            sliderCell.isHighlighted = false
            isTrackingPointer = false
        }

        // Always track the pointer locally. Rate changes can reprogram several
        // decoders, so bound intermediate actions and always flush mouse-up.
        var lastSent = -Double.infinity
        func track(_ x: CGFloat, event: NSEvent) {
            let fraction = min(1, max(0, (x - grab - bounds.minX - knob.width / 2) / travel))
            let progress = userInterfaceLayoutDirection == .rightToLeft ? 1 - fraction : fraction
            doubleValue = minValue + progress * (maxValue - minValue)
            guard event.type == .leftMouseUp || minimumDragInterval <= 0 ||
                  event.timestamp - lastSent >= minimumDragInterval else { return }
            lastSent = event.timestamp
            sendAction(action, to: target)
        }

        var resetting = event.clickCount == 2
        if !resetting && !knob.contains(start) { track(start.x, event: event) }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let point = convert(next.locationInWindow, from: nil)
            if abs(point.x - start.x) >= 2 { resetting = false }
            if !resetting { track(point.x, event: next) }
            if next.type == .leftMouseUp {
                if resetting { onDoubleClickReset(self) }
                break
            }
        }
    }
}
