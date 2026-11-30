import AppKit

final class CodexStatusItemView: NSView {
    var onPrimaryClick: (() -> Void)?
    var onContextMenu: ((NSEvent) -> Void)?

    private let iconView = NSImageView()
    private let lampBulbView = NSImageView()
    private let lampBaseView = NSImageView()
    private let topPrefixLabel = NSTextField(labelWithString: "--")
    private let topValueLabel = NSTextField(labelWithString: "--")
    private let bottomPrefixLabel = NSTextField(labelWithString: "--")
    private let bottomValueLabel = NSTextField(labelWithString: "--")
    private var animationTimer: Timer?
    private var idleBlinkTimer: Timer?
    private var isIdleBlinking = false
    private var animationStartedAt = Date()
    private var iconStyle: CodexIconStyle = .sprout
    private var taskActivity = TaskActivitySnapshot.idle
    // These are immutable drawings; cache them so the 30 fps animation only
    // swaps references instead of rasterizing the lamp on every frame.
    private static let hollowLampImage = makeLampBulb(lit: false)
    private static let litLampImage = makeLampBulb(lit: true)
    private static let lampBaseImage = makeLampBase()
    private static let workingSproutColor = NSColor(
        calibratedRed: 0.22,
        green: 0.65,
        blue: 0.30,
        alpha: 1
    )
    private static let completedSproutImage = makeCodexIcon(color: workingSproutColor)
    private static let lightModeSproutImage = makeCodexIcon(color: .black)
    private static let darkModeSproutImage = makeCodexIcon(color: .white)

    private var monochromeSproutImage: NSImage {
        isDarkAppearance ? Self.darkModeSproutImage : Self.lightModeSproutImage
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override var intrinsicContentSize: NSSize {
        // 78 points fits the longest normal countdown (for example
        // "59m 100%") while avoiding a large unused block on the right.
        NSSize(width: 78, height: 22)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    func update(top: String, bottom: String, toolTip: String) {
        updateRow(top, prefixLabel: topPrefixLabel, valueLabel: topValueLabel)
        updateRow(bottom, prefixLabel: bottomPrefixLabel, valueLabel: bottomValueLabel)
        self.toolTip = toolTip
        setAccessibilityLabel(toolTip)
    }

    private func updateRow(
        _ text: String,
        prefixLabel: NSTextField,
        valueLabel: NSTextField
    ) {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separator = normalized.firstIndex(of: " ") else {
            prefixLabel.stringValue = normalized
            valueLabel.stringValue = ""
            return
        }

        prefixLabel.stringValue = String(normalized[..<separator])
        valueLabel.stringValue = String(
            normalized[normalized.index(after: separator)...]
        ).trimmingCharacters(in: .whitespaces)
    }

    func setIconStyle(_ style: CodexIconStyle) {
        guard iconStyle != style else { return }
        iconStyle = style
        animationStartedAt = Date()
        updateAnimationTimer()
        needsLayout = true
        renderIconFrame()
    }

    func updateTaskActivity(_ activity: TaskActivitySnapshot) {
        guard taskActivity != activity else { return }
        if taskActivity.isWorking != activity.isWorking {
            // Start the sprout from the beginning whenever work starts, and
            // keep its fully-grown frame ready when work stops.
            animationStartedAt = Date()
        }
        taskActivity = activity
        updateAnimationTimer()
        renderIconFrame()
    }

    private func setup() {
        wantsLayer = false
        setAccessibilityRole(.button)

        iconView.image = monochromeSproutImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        iconView.contentTintColor = nil

        for lampView in [lampBulbView, lampBaseView] {
            lampView.imageScaling = .scaleProportionallyUpOrDown
            lampView.imageAlignment = .alignCenter
            lampView.toolTip = "Codex 任务状态"
            lampView.setAccessibilityLabel("Codex 任务状态")
        }

        for label in [topPrefixLabel, topValueLabel, bottomPrefixLabel, bottomValueLabel] {
            label.font = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
            label.textColor = .labelColor
            label.lineBreakMode = .byClipping
            label.maximumNumberOfLines = 1
            label.isBezeled = false
            label.drawsBackground = false
            label.isEditable = false
            label.isSelectable = false
            addSubview(label)
        }
        // The descriptive prefix is pinned to the left edge of each row,
        // while the numeric value (including its percent sign) is pinned to
        // the right edge. This keeps both rows aligned even as the countdown
        // changes from hours to minutes.
        topPrefixLabel.alignment = .left
        bottomPrefixLabel.alignment = .left
        topValueLabel.alignment = .right
        bottomValueLabel.alignment = .right
        addSubview(iconView)
        // Draw the base above the bulb layer. The filled bulb extends just
        // behind the base's top stroke, so this ordering hides the fill seam
        // instead of leaving a stray horizontal bar at the neck.
        addSubview(lampBulbView)
        addSubview(lampBaseView)

        updateAnimationTimer()
        renderIconFrame()
    }

    deinit {
        animationTimer?.invalidate()
        idleBlinkTimer?.invalidate()
    }

    override func mouseDown(with event: NSEvent) {
        // A control-click is the macOS equivalent of a secondary click on
        // trackpads, so keep it on the same path as a physical right click.
        if event.modifierFlags.contains(.control) {
            onContextMenu?(event)
        } else {
            onPrimaryClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(event)
    }

    @objc private func animateIcon() {
        if isIdleBlinking,
           Date().timeIntervalSince(animationStartedAt) >= 0.30 {
            isIdleBlinking = false
            updateAnimationTimer()
            renderIconFrame()
            return
        }
        renderIconFrame()
    }

    private func updateAnimationTimer() {
        let shouldAnimate = taskActivity.isWorking || isIdleBlinking
        if shouldAnimate {
            if animationTimer == nil {
                // A tiny menu-bar indicator does not need video frame rates.
                // Reducing redraws matters especially with multiple displays.
                let timer = Timer(
                    timeInterval: 1.0 / 5.0,
                    target: self,
                    selector: #selector(animateIcon),
                    userInfo: nil,
                    repeats: true
                )
                timer.tolerance = 0.04
                animationTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        } else {
            animationTimer?.invalidate()
            animationTimer = nil
        }

        scheduleIdleBlinkIfNeeded()
    }

    private func scheduleIdleBlinkIfNeeded() {
        let shouldBlink = iconStyle == .face
            && !taskActivity.isWorking
            && !taskActivity.hasCompletedTasks
            && !isIdleBlinking

        guard shouldBlink else {
            idleBlinkTimer?.invalidate()
            idleBlinkTimer = nil
            return
        }
        guard idleBlinkTimer == nil else { return }

        let timer = Timer(
            timeInterval: 3.5,
            target: self,
            selector: #selector(beginIdleBlink),
            userInfo: nil,
            repeats: false
        )
        timer.tolerance = 0.5
        idleBlinkTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func beginIdleBlink() {
        idleBlinkTimer?.invalidate()
        idleBlinkTimer = nil
        guard iconStyle == .face,
              !taskActivity.isWorking,
              !taskActivity.hasCompletedTasks
        else {
            updateAnimationTimer()
            return
        }

        isIdleBlinking = true
        animationStartedAt = Date()
        updateAnimationTimer()
        renderIconFrame()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // The status item is hosted by a system window, so its appearance can
        // change independently of NSApp when the user switches modes.
        renderIconFrame()
    }

    private func renderIconFrame() {
        let elapsed = Date().timeIntervalSince(animationStartedAt)

        switch iconStyle {
        case .sprout:
            // A quiet status bar should not keep moving. At rest show the
            // fully-grown sprout; only an actually running Codex task drives
            // the five-second growth/drift loop. A completed-but-unseen task
            // keeps the finished sprout in its green colour as a reminder.
            if taskActivity.isWorking {
                iconView.image = makeSproutIcon(
                    cycleTime: elapsed.truncatingRemainder(dividingBy: 5.0)
                )
            } else {
                iconView.image = taskActivity.hasCompletedTasks
                    ? Self.completedSproutImage
                    : monochromeSproutImage
            }
        case .face:
            iconView.image = Self.makeFaceIcon(
                cycleTime: taskActivity.isWorking || isIdleBlinking ? elapsed : 1,
                activity: taskActivity,
                darkMode: isDarkAppearance
            )
        case .lamp:
            // The layered lamp views become the primary indicator in this
            // mode; the ordinary icon view is hidden during layout.
            iconView.image = nil
        }

        renderTaskLamp(cycleTime: elapsed)
    }

    private func renderTaskLamp(cycleTime: TimeInterval) {
        // The screw base is always a separate, static layer. Only the bulb
        // layer changes, so the animation never makes the whole lamp flicker.
        lampBaseView.image = Self.lampBaseImage
        lampBaseView.contentTintColor = .labelColor
        lampBaseView.alphaValue = 1

        if taskActivity.isWorking {
            // The supplied lit SVG is shown through a slow, eased pulse. A
            // short plateau at full brightness keeps the lamp readable while
            // the longer ramps make the animation feel less mechanical.
            let period = 1.8
            let phase = cycleTime.truncatingRemainder(dividingBy: period)
            let level: CGFloat
            switch phase {
            case 0..<0.72:
                level = Self.easeInOut(CGFloat(phase / 0.72))
            case 0.72..<0.84:
                level = 1
            case 0.84..<1.56:
                level = 1 - Self.easeInOut(CGFloat((phase - 0.84) / 0.72))
            default:
                level = 0
            }

            // Only the bulb/filament layer fades; the screw base never
            // changes opacity.
            lampBulbView.image = Self.litLampImage
            lampBulbView.contentTintColor = nil
            lampBulbView.alphaValue = 0.40 + 0.60 * level
        } else if taskActivity.hasCompletedTasks {
            // A finished-but-unseen task leaves the bulb steadily lit.
            lampBulbView.image = Self.litLampImage
            lampBulbView.contentTintColor = nil
            lampBulbView.alphaValue = 1
        } else {
            // Idle is the bright hollow bulb with a visible filament.
            lampBulbView.image = Self.hollowLampImage
            lampBulbView.contentTintColor = .labelColor
            lampBulbView.alphaValue = 1
        }
    }

    private static func makeTaskLamp(symbolName: String) -> NSImage? {
        if symbolName == "lightbulb" {
            return makeLampBulb(lit: false)
        }

        guard let image = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: "Codex 任务状态"
        ) else { return nil }
        let configuration = NSImage.SymbolConfiguration(
            pointSize: 13,
            weight: .semibold
        )
        let configured = image.withSymbolConfiguration(configuration) ?? image
        configured.isTemplate = true
        return configured
    }

    private static func makeLampBulb(lit: Bool) -> NSImage {
        // Render at 2× and preserve the exact proportions of the supplied
        // 14×21 (off) and 12×20 (lit) SVGs inside the 18×18 status-item slot.
        let renderScale: CGFloat = 2
        let image = NSImage(size: NSSize(width: 18 * renderScale, height: 18 * renderScale))
        image.isTemplate = !lit
        image.lockFocus()

        // SVG coordinates are top-left based. The source off-state canvas is
        // 14×21; fitting its height to 18 points leaves a 1-point side margin.
        let logicalScale: CGFloat = 18 / 21
        let xOrigin = (18 - 14 * logicalScale) / 2
        let point: (CGFloat, CGFloat, CGFloat, CGFloat) -> NSPoint = { x, y, xOffset, yOffset in
            NSPoint(
                x: (xOrigin + (x + xOffset) * logicalScale) * renderScale,
                y: (21 - (y + yOffset)) * logicalScale * renderScale
            )
        }

        let offOutline = NSBezierPath()
        offOutline.move(to: point(3.2823, 13.5996, 0, 0))
        offOutline.line(to: point(3.2823, 11.1922, 0, 0))
        offOutline.curve(
            to: point(0.600098, 6.37739, 0, 0),
            controlPoint1: point(1.43668, 10.0114, 0, 0),
            controlPoint2: point(0.600098, 8.38706, 0, 0)
        )
        offOutline.curve(
            to: point(6.6001, 0.599609, 0, 0),
            controlPoint1: point(0.600098, 3.18641, 0, 0),
            controlPoint2: point(3.28639, 0.599609, 0, 0)
        )
        offOutline.curve(
            to: point(12.6001, 6.37739, 0, 0),
            controlPoint1: point(9.91381, 0.599609, 0, 0),
            controlPoint2: point(12.6001, 3.18641, 0, 0)
        )
        offOutline.curve(
            to: point(9.91789, 11.1922, 0, 0),
            controlPoint1: point(12.6001, 8.38706, 0, 0),
            controlPoint2: point(11.5346, 10.1571, 0, 0)
        )
        offOutline.line(to: point(9.91789, 13.5996, 0, 0))
        offOutline.lineWidth = 1.2 * renderScale
        offOutline.lineCapStyle = .round
        offOutline.lineJoinStyle = .round
        offOutline.flatness = 0.25

        let offFilament = NSBezierPath()
        offFilament.move(to: point(5.60016, 13.099, 0, 0))
        offFilament.line(to: point(5.60016, 8.09902, 0, 0))
        offFilament.curve(
            to: point(5.09987, 6.09732, 0, 0),
            controlPoint1: point(4.10011, 7.59961, 0, 0),
            controlPoint2: point(4.60014, 6.59861, 0, 0)
        )
        offFilament.curve(
            to: point(6.60017, 6.59842, 0, 0),
            controlPoint1: point(5.60015, 5.59857, 0, 0),
            controlPoint2: point(6.10016, 6.59861, 0, 0)
        )
        offFilament.curve(
            to: point(8.10017, 6.09748, 0, 0),
            controlPoint1: point(7.10016, 6.59861, 0, 0),
            controlPoint2: point(7.60018, 5.59601, 0, 0)
        )
        offFilament.curve(
            to: point(7.60016, 8.09902, 0, 0),
            controlPoint1: point(8.60015, 6.59857, 0, 0),
            controlPoint2: point(9.1001, 7.59961, 0, 0)
        )
        offFilament.line(to: point(7.60016, 13.099, 0, 0))
        offFilament.lineWidth = 1.05 * renderScale
        offFilament.lineCapStyle = .round
        offFilament.lineJoinStyle = .round
        offFilament.flatness = 0.25

        if lit {
            // Frame 19 contains a complete filled bulb. It is shifted into
            // the off-state canvas so both states share the same neck/base.
            let litBody = NSBezierPath()
            litBody.move(to: point(6, 0, 1, 0.6))
            litBody.curve(
                to: point(0, 5.77778, 1, 0.6),
                controlPoint1: point(2.68629, 0, 1, 0.6),
                controlPoint2: point(0, 2.5868, 1, 0.6)
            )
            litBody.curve(
                to: point(2.6822, 10.5926, 1, 0.6),
                controlPoint1: point(0, 7.78745, 1, 0.6),
                controlPoint2: point(0.836579, 9.4118, 1, 0.6)
            )
            litBody.line(to: point(2.6822, 13, 1, 0.6))
            litBody.line(to: point(9.31779, 13, 1, 0.6))
            litBody.line(to: point(9.31779, 10.5926, 1, 0.6))
            litBody.curve(
                to: point(12, 5.77778, 1, 0.6),
                controlPoint1: point(10.9345, 9.55748, 1, 0.6),
                controlPoint2: point(12, 7.78745, 1, 0.6)
            )
            litBody.curve(
                to: point(6, 0, 1, 0.6),
                controlPoint1: point(12, 2.5868, 1, 0.6),
                controlPoint2: point(9.31371, 0, 1, 0.6)
            )
            litBody.close()

            NSColor(calibratedRed: 1.0, green: 0.851, blue: 0.510, alpha: 1).setFill()
            litBody.fill()

            let litFilament = NSBezierPath()
            litFilament.move(to: point(5.00007, 12.4994, 1, 0.6))
            litFilament.line(to: point(5.00006, 7.49941, 1, 0.6))
            litFilament.curve(
                to: point(4.49977, 5.49771, 1, 0.6),
                controlPoint1: point(3.50001, 7, 1, 0.6),
                controlPoint2: point(4.00004, 5.999, 1, 0.6)
            )
            litFilament.curve(
                to: point(6.00007, 5.99881, 1, 0.6),
                controlPoint1: point(5.00005, 4.99896, 1, 0.6),
                controlPoint2: point(5.50006, 5.999, 1, 0.6)
            )
            litFilament.curve(
                to: point(7.50007, 5.49787, 1, 0.6),
                controlPoint1: point(6.50006, 5.999, 1, 0.6),
                controlPoint2: point(7.00009, 4.9964, 1, 0.6)
            )
            litFilament.curve(
                to: point(7.00006, 7.49941, 1, 0.6),
                controlPoint1: point(8.00005, 5.99896, 1, 0.6),
                controlPoint2: point(8.5, 7, 1, 0.6)
            )
            litFilament.line(to: point(7.00007, 12.4994, 1, 0.6))
            litFilament.lineWidth = 1.05 * renderScale
            litFilament.lineCapStyle = .round
            litFilament.lineJoinStyle = .round
            NSColor(calibratedRed: 0.106, green: 0.106, blue: 0.114, alpha: 1).setStroke()
            litFilament.stroke()
        } else {
            NSColor(calibratedRed: 0.106, green: 0.106, blue: 0.114, alpha: 1).setStroke()
            offOutline.stroke()
            offFilament.stroke()
        }

        image.unlockFocus()
        return image
    }

    private static func makeLampBase() -> NSImage {
        let renderScale: CGFloat = 2
        let image = NSImage(size: NSSize(width: 18 * renderScale, height: 18 * renderScale))
        image.isTemplate = true
        image.lockFocus()

        let logicalScale: CGFloat = 18 / 21
        let xOrigin = (18 - 14 * logicalScale) / 2
        let point: (CGFloat, CGFloat) -> NSPoint = { x, y in
            NSPoint(
                x: (xOrigin + x * logicalScale) * renderScale,
                y: (21 - y) * logicalScale * renderScale
            )
        }

        let baseTop = NSBezierPath()
        baseTop.move(to: point(3.6001, 15.5996))
        baseTop.line(to: point(9.6001, 15.5996))
        baseTop.lineWidth = 1.15 * renderScale
        baseTop.lineCapStyle = .round

        let baseBottom = NSBezierPath()
        baseBottom.move(to: point(3.6001, 17.5996))
        baseBottom.curve(
            to: point(9.6001, 17.5996),
            controlPoint1: point(5.6001, 17.5996),
            controlPoint2: point(7.6001, 17.5996)
        )
        baseBottom.move(to: point(5.1001, 19.5996))
        baseBottom.line(to: point(8.1001, 19.5996))
        baseBottom.lineWidth = 1.15 * renderScale
        baseBottom.lineCapStyle = .round

        NSColor.black.setStroke()
        baseTop.stroke()
        baseBottom.stroke()

        image.unlockFocus()
        return image
    }

    private func makeSproutIcon(cycleTime: TimeInterval) -> NSImage {

        let stemProgress: CGFloat
        let stemOpacity: CGFloat
        let stemTrimProgress: CGFloat
        let leftLeafProgress: CGFloat
        let rightLeafProgress: CGFloat
        let leftLeafOpacity: CGFloat
        let rightLeafOpacity: CGFloat
        let leftLeafOffset: NSPoint
        let rightLeafOffset: NSPoint
        switch cycleTime {
        case 0..<1.20:
            // First, only the central shoot emerges from the soil.
            stemProgress = Self.easeOut(CGFloat(cycleTime / 1.20))
            stemOpacity = 1
            stemTrimProgress = 0
            leftLeafProgress = 0
            rightLeafProgress = 0
            leftLeafOpacity = 1
            rightLeafOpacity = 1
            leftLeafOffset = .zero
            rightLeafOffset = .zero
        case 1.20..<1.90:
            // Both leaves branch out together as soon as the shoot is up.
            stemProgress = 1
            stemOpacity = 1
            stemTrimProgress = 0
            let leafProgress = Self.easeOut(CGFloat((cycleTime - 1.20) / 0.70))
            leftLeafProgress = leafProgress
            rightLeafProgress = leafProgress
            leftLeafOpacity = 1
            rightLeafOpacity = 1
            leftLeafOffset = .zero
            rightLeafOffset = .zero
        case 1.90..<3.35:
            stemProgress = 1
            stemOpacity = 1
            stemTrimProgress = 0
            leftLeafProgress = 1
            rightLeafProgress = 1
            leftLeafOpacity = 1
            rightLeafOpacity = 1
            leftLeafOffset = .zero
            rightLeafOffset = .zero
        case 3.35..<4.10:
            // Let both leaves float up and out before fading away.
            stemProgress = 1
            stemOpacity = 1
            stemTrimProgress = 0
            let t = CGFloat((cycleTime - 3.35) / 0.75)
            let floatProgress = Self.easeOut(t)
            let sway = CGFloat(sin(Double(t) * Double.pi * 2)) * 0.35
            leftLeafProgress = 1 - 0.04 * floatProgress
            rightLeafProgress = 1 - 0.04 * floatProgress
            leftLeafOpacity = 1 - floatProgress
            rightLeafOpacity = 1 - floatProgress
            leftLeafOffset = NSPoint(x: -4.8 * floatProgress + sway, y: 3.8 * floatProgress)
            rightLeafOffset = NSPoint(x: 4.8 * floatProgress + sway, y: 4.2 * floatProgress)
        case 4.10..<4.45:
            // Once the leaves are gone, the central shoot disappears from the
            // ground upward, leaving the top in place until the end.
            stemProgress = 1
            stemOpacity = 1
            stemTrimProgress = Self.easeOut(CGFloat((cycleTime - 4.10) / 0.35))
            leftLeafProgress = 1
            rightLeafProgress = 1
            leftLeafOpacity = 0
            rightLeafOpacity = 0
            leftLeafOffset = NSPoint(x: -4.8, y: 3.8)
            rightLeafOffset = NSPoint(x: 4.8, y: 4.2)
        default:
            // Leave a quiet beat on the ground before growing again.
            stemProgress = 0
            stemOpacity = 0
            stemTrimProgress = 1
            leftLeafProgress = 0
            rightLeafProgress = 0
            leftLeafOpacity = 0
            rightLeafOpacity = 0
            leftLeafOffset = .zero
            rightLeafOffset = .zero
        }

        return Self.makeCodexIcon(
            stemProgress: stemProgress,
            stemOpacity: stemOpacity,
            stemTrimProgress: stemTrimProgress,
            leftLeafProgress: leftLeafProgress,
            rightLeafProgress: rightLeafProgress,
            leftLeafOpacity: leftLeafOpacity,
            rightLeafOpacity: rightLeafOpacity,
            leftLeafOffset: leftLeafOffset,
            rightLeafOffset: rightLeafOffset,
            color: Self.workingSproutColor
        )
    }

    private static func easeOut(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return 1 - pow(1 - t, 3)
    }

    private static func makeFaceIcon(
        cycleTime: TimeInterval,
        activity: TaskActivitySnapshot,
        darkMode: Bool
    ) -> NSImage {
        let image = NSImage(size: NSSize(width: 21, height: 21))
        image.isTemplate = false
        image.lockFocus()

        let working = activity.isWorking
        let completed = !working && activity.hasCompletedTasks
        let blink = working || completed ? 0 : blinkAmount(at: cycleTime)
        let eyeOpen = max(0.08, 1 - blink)
        // The cloud stays completely still while the eyes make a soft,
        // continuous left-to-right glance.
        let eyeShift = working ? Self.taskEyeShift(at: cycleTime) : 0
        // Coordinates follow the supplied 86×22 SVG after its cloud is
        // shifted into the 21×21 face slot.
        let eyeY: CGFloat = 9.5
        let leftEyeX = 6.5 + eyeShift
        let rightEyeX = 13.5 + eyeShift

        let cloud = makeCloudPath()
        let eyeColor: NSColor
        if working || completed {
            let cloudGradient = NSGradient(colors: [
                NSColor(calibratedRed: 0.13, green: 0.25, blue: 0.95, alpha: 1),
                NSColor(calibratedRed: 0.64, green: 0.38, blue: 0.90, alpha: 1)
            ])!
            cloudGradient.draw(in: cloud, angle: 90)
            eyeColor = .white
        } else {
            // Inactive faces invert with the system appearance: white cloud /
            // black eyes in dark mode, black cloud / white eyes in light mode.
            let cloudColor = darkMode ? NSColor.white : NSColor.black
            cloudColor.setFill()
            cloud.fill()
            eyeColor = darkMode ? .black : .white
        }

        drawFaceEye(
            center: NSPoint(x: leftEyeX, y: eyeY),
            openAmount: eyeOpen,
            direction: 1,
            working: working,
            color: eyeColor
        )
        drawFaceEye(
            center: NSPoint(x: rightEyeX, y: eyeY),
            openAmount: eyeOpen,
            direction: -1,
            working: working,
            color: eyeColor
        )

        image.unlockFocus()
        return image
    }

    private static func blinkAmount(at cycleTime: TimeInterval) -> CGFloat {
        guard cycleTime < 0.30 else { return 0 }
        let progress = CGFloat(cycleTime / 0.30)
        return progress < 0.5
            ? easeInOut(progress * 2)
            : easeInOut((1 - progress) * 2)
    }

    private static func taskEyeShift(at cycleTime: TimeInterval) -> CGFloat {
        // Start from neutral, move quickly to the left, ease back slowly,
        // then repeat the same gesture to the right. The final neutral hold
        // makes each glance readable without any discontinuous jump.
        let phase = cycleTime.truncatingRemainder(dividingBy: 2.0)
        let amplitude: CGFloat = 1.05
        switch phase {
        case 0..<0.15:
            return -amplitude * Self.easeOut(CGFloat(phase / 0.15))
        case 0.15..<0.70:
            return -amplitude * (1 - Self.easeInOut(CGFloat((phase - 0.15) / 0.55)))
        case 0.70..<0.85:
            return amplitude * Self.easeOut(CGFloat((phase - 0.70) / 0.15))
        case 0.85..<1.40:
            return amplitude * (1 - Self.easeInOut(CGFloat((phase - 0.85) / 0.55)))
        default:
            return 0
        }
    }

    private static func easeInOut(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    private static func makeCloudPath() -> NSBezierPath {
        let cloud = NSBezierPath()
        // Recreate the supplied SVG's seven smooth cloud subpaths. The
        // original artboard places the cloud at x≈7…27 and y≈0…21, so this
        // transform drops that artwork directly into the 21×21 face slot.
        let p: (CGFloat, CGFloat) -> NSPoint = { x, y in
            NSPoint(x: x - 7, y: 21 - y)
        }

        cloud.move(to: p(18.2126, 3.57937))
        cloud.line(to: p(13.0132, 5.03765))
        cloud.curve(
            to: p(10.1035, 10.2158),
            controlPoint1: p(10.7798, 5.66407),
            controlPoint2: p(9.47705, 7.98241)
        )
        cloud.line(to: p(10.9406, 13.2006))
        cloud.curve(
            to: p(16.1188, 16.1104),
            controlPoint1: p(11.567, 15.4341),
            controlPoint2: p(13.8854, 16.7368)
        )
        cloud.line(to: p(21.3182, 14.6521))
        cloud.curve(
            to: p(24.2279, 9.47393),
            controlPoint1: p(23.5516, 14.0257),
            controlPoint2: p(24.8543, 11.7073)
        )
        cloud.line(to: p(23.3907, 6.4891))
        cloud.curve(
            to: p(18.2126, 3.57937),
            controlPoint1: p(22.7643, 4.25569),
            controlPoint2: p(20.446, 2.95296)
        )
        cloud.close()

        let cloudLobes: [[(CGFloat, CGFloat)]] = [
            [
                (16.5782, 9.23162), (18.9712, 8.56047), (20.3669, 6.07653),
                (19.6958, 3.68358), (19.0246, 1.29064), (16.5407, -0.105142),
                (14.1477, 0.566014), (11.7548, 1.23717), (10.359, 3.72111),
                (11.0302, 6.11406), (11.7013, 8.507), (14.1853, 9.90278)
            ],
            [
                (19.8189, 20.7844), (22.2119, 20.1132), (23.6077, 17.6293),
                (22.9365, 15.2363), (22.2654, 12.8434), (19.7814, 11.4476),
                (17.3885, 12.1187), (14.9955, 12.7899), (13.5997, 15.2738),
                (14.2709, 17.6668), (14.9421, 20.0597), (17.426, 21.4555)
            ],
            [
                (12.5743, 13.4699), (14.9673, 12.7987), (16.363, 10.3148),
                (15.6919, 7.92187), (15.0207, 5.52892), (12.5368, 4.13314),
                (10.1438, 4.8043), (7.7509, 5.47545), (6.35511, 7.95939),
                (7.02627, 10.3523), (7.69743, 12.7453), (10.1814, 14.1411)
            ],
            [
                (14.1944, 19.2472), (16.5874, 18.5761), (17.983, 16.0922),
                (17.312, 13.6992), (16.6408, 11.3063), (14.1569, 9.91048),
                (11.764, 10.5816), (9.37102, 11.2528), (7.97523, 13.7367),
                (8.64639, 16.1297), (9.31754, 18.5226), (11.8015, 19.9184)
            ],
            [
                (23.8228, 16.5461), (26.2158, 15.8749), (27.6116, 13.391),
                (26.9404, 10.998), (26.2693, 8.6051), (23.7853, 7.20931),
                (21.3924, 7.88047), (18.9994, 8.55162), (17.6037, 11.0356),
                (18.2748, 13.4285), (18.946, 15.8215), (21.4299, 17.2172)
            ],
            [
                (22.2027, 10.7687), (24.5957, 10.0976), (25.9915, 7.61364),
                (25.3203, 5.22069), (24.6491, 2.82775), (22.1652, 1.43197),
                (19.7723, 2.10312), (17.3793, 2.77428), (15.9835, 5.25822),
                (16.6547, 7.65117), (17.3258, 10.0441), (19.8098, 11.4399)
            ]
        ]

        let controls = [
            [(18.9712, 8.56047), (20.3669, 6.07653), (19.6958, 3.68358),
             (19.0246, 1.29064), (16.5407, -0.105142), (14.1477, 0.566014),
             (11.7548, 1.23717), (10.359, 3.72111), (11.0302, 6.11406),
             (11.7013, 8.507), (14.1853, 9.90278), (16.5782, 9.23162)],
            [(22.2119, 20.1132), (23.6077, 17.6293), (22.9365, 15.2363),
             (22.2654, 12.8434), (19.7814, 11.4476), (17.3885, 12.1187),
             (14.9955, 12.7899), (13.5997, 15.2738), (14.2709, 17.6668),
             (14.9421, 20.0597), (17.426, 21.4555), (19.8189, 20.7844)],
            [(14.9673, 12.7987), (16.363, 10.3148), (15.6919, 7.92187),
             (15.0207, 5.52892), (12.5368, 4.13314), (10.1438, 4.8043),
             (7.7509, 5.47545), (6.35511, 7.95939), (7.02627, 10.3523),
             (7.69743, 12.7453), (10.1814, 14.1411), (12.5743, 13.4699)],
            [(16.5874, 18.5761), (17.983, 16.0922), (17.312, 13.6992),
             (16.6408, 11.3063), (14.1569, 9.91048), (11.764, 10.5816),
             (9.37102, 11.2528), (7.97523, 13.7367), (8.64639, 16.1297),
             (9.31754, 18.5226), (11.8015, 19.9184), (14.1944, 19.2472)],
            [(26.2158, 15.8749), (27.6116, 13.391), (26.9404, 10.998),
             (26.2693, 8.6051), (23.7853, 7.20931), (21.3924, 7.88047),
             (18.9994, 8.55162), (17.6037, 11.0356), (18.2748, 13.4285),
             (18.946, 15.8215), (21.4299, 17.2172), (23.8228, 16.5461)],
            [(24.5957, 10.0976), (25.9915, 7.61364), (25.3203, 5.22069),
             (24.6491, 2.82775), (22.1652, 1.43197), (19.7723, 2.10312),
             (17.3793, 2.77428), (15.9835, 5.25822), (16.6547, 7.65117),
             (17.3258, 10.0441), (19.8098, 11.4399), (22.2027, 10.7687)]
        ]

        for index in cloudLobes.indices {
            let points = cloudLobes[index]
            let lobeControls = controls[index]
            cloud.move(to: p(points[0].0, points[0].1))
            for segment in 0..<4 {
                let controlIndex = segment * 3
                let endpoint = segment == 3
                    ? points[0]
                    : points[controlIndex + 3]
                cloud.curve(
                    to: p(endpoint.0, endpoint.1),
                    controlPoint1: p(lobeControls[controlIndex].0, lobeControls[controlIndex].1),
                    controlPoint2: p(lobeControls[controlIndex + 1].0, lobeControls[controlIndex + 1].1)
                )
            }
            cloud.close()
        }
        return cloud
    }

    private static func drawFaceEye(
        center: NSPoint,
        openAmount: CGFloat,
        direction: CGFloat,
        working: Bool,
        color: NSColor
    ) {
        let openness = min(1, max(0, openAmount))
        if working {
            let width: CGFloat = 2.45
            // Match the open chevron's visible height, including its stroke,
            // so the working eyes do not look shorter than the idle eyes.
            let height: CGFloat = 6.8 * (0.86 + 0.14 * openness)
            let focusedEye = NSBezierPath(
                roundedRect: NSRect(
                    x: center.x - width / 2,
                    y: center.y - height / 2,
                    width: width,
                    height: height
                ),
                xRadius: width / 2,
                yRadius: width / 2
            )
            color.setFill()
            focusedEye.fill()
            return
        }

        color.setStroke()
        let eye = NSBezierPath()
        if openAmount < 0.25 {
            eye.move(to: NSPoint(x: center.x - 1.2, y: center.y))
            eye.line(to: NSPoint(x: center.x + 1.2, y: center.y))
        } else {
            // The reference mark occupies roughly one third of the cloud's
            // height, so keep the chevrons tall and prominent.
            let height = 2.5 * (0.86 + 0.14 * openness)
            let halfWidth: CGFloat = 0.5
            eye.move(to: NSPoint(x: center.x - direction * halfWidth, y: center.y + height))
            eye.line(to: NSPoint(x: center.x + direction * halfWidth, y: center.y))
            eye.line(to: NSPoint(x: center.x - direction * halfWidth, y: center.y - height))
        }
        eye.lineWidth = 1.95
        eye.lineCapStyle = .round
        eye.lineJoinStyle = .round
        eye.stroke()
    }

    override func layout() {
        super.layout()

        let bounds = self.bounds.insetBy(dx: 1, dy: 1)
        let lampAsPrimaryIndicator = iconStyle == .lamp
        // Match the supplied 86×22 reference: the primary indicator starts
        // around x=7 and the quota rows fill the remaining width.
        let iconFrame = NSRect(x: bounds.minX + 6, y: bounds.minY - 0.5, width: 21, height: 21)
        iconView.frame = iconFrame
        iconView.isHidden = lampAsPrimaryIndicator

        let labelX = iconFrame.maxX + 4
        let lampSize: CGFloat = 18
        // Keep the two aligned columns, but size their shared text block to
        // the actual content. This preserves left/right alignment without
        // stretching a short value such as "3h 87%" across the whole item.
        let prefixWidth = max(
            topPrefixLabel.intrinsicContentSize.width,
            bottomPrefixLabel.intrinsicContentSize.width
        )
        let valueWidth = max(
            topValueLabel.intrinsicContentSize.width,
            bottomValueLabel.intrinsicContentSize.width
        )
        let naturalLabelWidth = ceil(prefixWidth + valueWidth + 5)
        let availableLabelWidth = max(32, bounds.maxX - labelX - 1)
        let labelWidth = min(availableLabelWidth, max(32, naturalLabelWidth))
        let topRow = NSRect(x: labelX, y: bounds.midY, width: labelWidth, height: 10)
        let bottomRow = NSRect(x: labelX, y: bounds.minY, width: labelWidth, height: 10)
        topPrefixLabel.frame = topRow
        topValueLabel.frame = topRow
        bottomPrefixLabel.frame = bottomRow
        bottomValueLabel.frame = bottomRow
        let lampFrame: NSRect
        if lampAsPrimaryIndicator {
            lampFrame = NSRect(
                x: iconFrame.midX - lampSize / 2,
                y: iconFrame.midY - lampSize / 2,
                width: lampSize,
                height: lampSize
            )
        } else {
            lampFrame = .zero
        }
        lampBulbView.frame = lampFrame
        lampBaseView.frame = lampFrame
        lampBulbView.isHidden = !lampAsPrimaryIndicator
        lampBaseView.isHidden = !lampAsPrimaryIndicator
    }

    private static func makeCodexIcon(
        stemProgress: CGFloat = 1,
        stemOpacity: CGFloat = 1,
        stemTrimProgress: CGFloat = 0,
        leftLeafProgress: CGFloat = 1,
        rightLeafProgress: CGFloat = 1,
        leftLeafOpacity: CGFloat = 1,
        rightLeafOpacity: CGFloat = 1,
        leftLeafOffset: NSPoint = .zero,
        rightLeafOffset: NSPoint = .zero,
        color: NSColor
    ) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18))
        // The sprout has its own green fill/stroke, so leave it as a
        // full-colour image instead of allowing the status item to tint it.
        image.isTemplate = false
        image.lockFocus()

        let sproutColor = color

        // Keep a short soil line visible while the sprout is hidden. Its
        // lower placement lines up with the bottom row of quota text.
        sproutColor.setStroke()
        let ground = NSBezierPath()
        ground.move(to: NSPoint(x: 5.5, y: 1.8))
        ground.line(to: NSPoint(x: 12.5, y: 1.8))
        ground.lineWidth = 1.25
        ground.lineCapStyle = .round
        ground.stroke()

        guard stemProgress > 0.01 else {
            image.unlockFocus()
            return image
        }

        // The shoot grows first, with both leaves drawn separately afterward.
        let stem = NSBezierPath()
        stem.move(to: NSPoint(x: 9.0, y: 1.8))
        stem.curve(
            to: NSPoint(x: 9.0, y: 10.3),
            controlPoint1: NSPoint(x: 9.2, y: 4.9),
            controlPoint2: NSPoint(x: 8.9, y: 8.0)
        )
        stem.lineWidth = 1.45
        stem.lineCapStyle = .round
        sproutColor.withAlphaComponent(stemOpacity).setStroke()
        let stemTransform = NSAffineTransform()
        stemTransform.translateX(by: 0, yBy: 1.8)
        stemTransform.scaleX(by: 1, yBy: stemProgress)
        stemTransform.translateX(by: 0, yBy: -1.8)
        NSGraphicsContext.saveGraphicsState()
        if stemTrimProgress > 0.01 {
            let clampedTrim = min(1, max(0, stemTrimProgress))
            let trimY = 1.8 + (10.3 - 1.8) * clampedTrim
            let visibleStemRegion = NSBezierPath(
                rect: NSRect(x: -1, y: trimY, width: 20, height: 18)
            )
            visibleStemRegion.addClip()
        }
        stemTransform.concat()
        stem.stroke()
        NSGraphicsContext.restoreGraphicsState()

        let leftLeaf = NSBezierPath()
        leftLeaf.move(to: NSPoint(x: 8.8, y: 8.0))
        leftLeaf.curve(
            to: NSPoint(x: 3.1, y: 11.8),
            controlPoint1: NSPoint(x: 4.1, y: 7.9),
            controlPoint2: NSPoint(x: 3.0, y: 9.8)
        )
        leftLeaf.curve(
            to: NSPoint(x: 8.8, y: 9.9),
            controlPoint1: NSPoint(x: 4.7, y: 12.4),
            controlPoint2: NSPoint(x: 7.1, y: 11.6)
        )
        leftLeaf.close()
        if leftLeafProgress > 0.01 {
            let leftTransform = NSAffineTransform()
            leftTransform.translateX(by: 8.8, yBy: 9.0)
            leftTransform.scaleX(by: leftLeafProgress, yBy: leftLeafProgress)
            leftTransform.translateX(by: -8.8, yBy: -9.0)
            leftTransform.translateX(by: leftLeafOffset.x, yBy: leftLeafOffset.y)
            NSGraphicsContext.saveGraphicsState()
            leftTransform.concat()
            sproutColor.withAlphaComponent(leftLeafOpacity).setFill()
            leftLeaf.fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        let rightLeaf = NSBezierPath()
        rightLeaf.move(to: NSPoint(x: 9.0, y: 10.0))
        rightLeaf.curve(
            to: NSPoint(x: 15.0, y: 13.9),
            controlPoint1: NSPoint(x: 13.9, y: 9.5),
            controlPoint2: NSPoint(x: 15.3, y: 11.4)
        )
        rightLeaf.curve(
            to: NSPoint(x: 9.0, y: 11.8),
            controlPoint1: NSPoint(x: 13.5, y: 14.5),
            controlPoint2: NSPoint(x: 10.8, y: 13.4)
        )
        rightLeaf.close()
        if rightLeafProgress > 0.01 {
            let rightTransform = NSAffineTransform()
            rightTransform.translateX(by: 9.0, yBy: 10.9)
            rightTransform.scaleX(by: rightLeafProgress, yBy: rightLeafProgress)
            rightTransform.translateX(by: -9.0, yBy: -10.9)
            rightTransform.translateX(by: rightLeafOffset.x, yBy: rightLeafOffset.y)
            NSGraphicsContext.saveGraphicsState()
            rightTransform.concat()
            sproutColor.withAlphaComponent(rightLeafOpacity).setFill()
            rightLeaf.fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        image.unlockFocus()
        return image
    }
}
