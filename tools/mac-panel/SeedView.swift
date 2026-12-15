// SPDX-License-Identifier: GPL-3.0-or-later
//
// The app's icon (icon.svg), animated, for the setup page, in two parts. As the window opens
// the green tile comes in and the seed drops into it, and breathes there while the page waits:
// a seed not yet planted. Start iOS plants it ([plant]): a stem grows out of it and its two
// leaves unfold, which is the icon, and the leaves sway while iOS starts. The idea is the one
// of the boot animation iDroid's Android app had: the picture is a function of the time alone,
// drawn each frame in the icon's own units (1024 a side, y down), with no images or animation
// files.
//
// The times are the launch's, shared by every SeedView: a page made again (the setup's
// progress replaces the ready page) carries on where the last left off. The sprouting has a
// clock of its own that moves at most a 30th of a second a frame: starting the VM holds the
// main thread for a moment just as it begins, and on the wall clock the stem and the leaves
// were out before a frame showed them. It also begins a moment after the press. With Reduce
// Motion on, the pictures stand still: the seed, then the whole icon once planted. The display
// link runs only while the view is in a window.

import AppKit
import QuartzCore

@MainActor
final class SeedView: NSView {
    /// When the story began this launch.
    private static var began: CFTimeInterval?
    /// The sprouting's own clock, in seconds, from a little before it shows (nil: not planted),
    /// and the frame it last moved at.
    private static var grown: CGFloat?
    private static var lastFrame: CFTimeInterval = 0
    private static let pause: CGFloat = 0.3  // between the press and the first growth

    /// Start iOS: the seed sprouts (once a launch).
    static func plant() {
        guard grown == nil else { return }
        grown = -pause
        lastFrame = CACurrentMediaTime()
    }
    private var link: CADisplayLink?

    init(size: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Carryseed")
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    private var stillOnly: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil, !stillOnly else { return }
        if Self.began == nil { Self.began = CACurrentMediaTime() }
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    // The story at the screen's rate; the slow sway after it at 20 frames a second, which is
    // smooth enough for it and a third of the drawing.
    @objc private func tick() {
        needsDisplay = true
        let now = CACurrentMediaTime()
        if let g = Self.grown {
            Self.grown = g + CGFloat(min(now - Self.lastFrame, 1.0 / 30))
        }
        Self.lastFrame = now
        let (t, grown) = times
        let busy = t < Story.settled || (grown.map { $0 < Story.sprouted } ?? false)
        let rate: Float = busy ? 60 : 20
        if let link, link.preferredFrameRateRange.maximum != rate {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
        }
    }

    /// Seconds since the story began, and since the seed was planted (nil before).
    private var times: (CGFloat, CGFloat?) {
        let still: CGFloat = 100
        guard !stillOnly, let began = Self.began else { return (still, Self.grown == nil ? nil : still) }
        return (CGFloat(CACurrentMediaTime() - began), Self.grown.flatMap { $0 >= 0 ? $0 : nil })
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        let unit = min(bounds.width, bounds.height) / 1024
        c.saveGState()
        c.translateBy(x: (bounds.width - 1024 * unit) / 2, y: (bounds.height - 1024 * unit) / 2)
        c.scaleBy(x: unit, y: unit)
        let (t, grown) = times
        Story.draw(c, at: t, grown: grown)
        c.restoreGState()
    }
}

// The picture at a time, in icon.svg's units.
private enum Story {
    // Seconds from the window's story's start.
    static let tileIn: CGFloat = 0.35                         // the tile has come in
    static let drop: CGFloat = 0.3, land: CGFloat = 0.75      // the seed falls into the tile
    static let settled: CGFloat = 1.3                         // and breathes from here
    // Seconds from the planting.
    static let grow: CGFloat = 0, grown: CGFloat = 0.65       // the stem grows out of the seed
    static let leftOpen: CGFloat = 0.4, rightOpen: CGFloat = 0.6, unfold: CGFloat = 0.6
    static let sprouted: CGFloat = 1.4                        // the leaves sway from here
    static let sway: CGFloat = 3.4, breath: CGFloat = 2.8     // their periods

    /// The picture `t` seconds into the story, the seed planted `grown` seconds ago (nil: not).
    static func draw(_ c: CGContext, at t: CGFloat, grown g: CGFloat?) {
        // The tile grows into place about its middle.
        let tileIn = cubicOut(seg(t, 0, tileIn))
        c.saveGState()
        c.setAlpha(tileIn)
        c.translateBy(x: 512, y: 512)
        let s = 0.92 + 0.08 * tileIn
        c.scaleBy(x: s, y: s)
        c.translateBy(x: -512, y: -512)

        let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                          cornerWidth: 185, cornerHeight: 185, transform: nil)
        c.addPath(tile)
        c.clip()
        linear(c, rgb(0x34A86A), rgb(0x11523A), from: CGPoint(x: 100, y: 100), to: CGPoint(x: 924, y: 924))
        if let glow = CGGradient(colorsSpace: nil, colors: [NSColor.white.withAlphaComponent(0.18).cgColor,
                                                            NSColor.white.withAlphaComponent(0).cgColor] as CFArray,
                                 locations: [0, 1]) {
            c.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 364), startRadius: 0,
                                 endCenter: CGPoint(x: 512, y: 364), endRadius: 494, options: [])
        }

        // Idle motion fades in, so nothing jumps: the seed's breath once it has landed, the
        // leaves' sway once they are out.
        let rest = smooth(seg(t, settled - 0.3, settled + 0.4))
        let g = g ?? -1
        let idle = smooth(seg(g, sprouted - 0.2, sprouted + 0.5))
        let wave = sin(2 * .pi * g / sway)

        // The stem, revealed from the seed upwards.
        let up = smooth(seg(g, grow, grown))
        if up > 0 {
            c.saveGState()
            let top = 485 - 200 * up
            c.clip(to: CGRect(x: 0, y: top, width: 1024, height: 1024 - top))
            let stem = CGMutablePath()
            stem.move(to: CGPoint(x: 512, y: 470))
            stem.addCurve(to: CGPoint(x: 512, y: 300), control1: CGPoint(x: 504, y: 410),
                          control2: CGPoint(x: 522, y: 360))
            c.addPath(stem)
            c.setLineWidth(30)
            c.setLineCap(.round)
            c.setStrokeColor(rgb(0x9EE07A))
            c.strokePath()
            c.restoreGState()
        }

        // The leaves unfold from where they meet the stem, with a little overshoot, then sway.
        leaf(c, base: CGPoint(x: 510, y: 360), open: backOut(seg(g, leftOpen, leftOpen + unfold)),
             folded: 28, swing: 3.5 * idle * wave, box: CGRect(x: 342, y: 222, width: 168, height: 138)) { p in
            p.move(to: CGPoint(x: 510, y: 360))
            p.addCurve(to: CGPoint(x: 342, y: 236), control1: CGPoint(x: 440, y: 352), control2: CGPoint(x: 372, y: 300))
            p.addCurve(to: CGPoint(x: 510, y: 360), control1: CGPoint(x: 430, y: 222), control2: CGPoint(x: 500, y: 270))
        }
        leaf(c, base: CGPoint(x: 514, y: 322), open: backOut(seg(g, rightOpen, rightOpen + unfold)),
             folded: -28, swing: -3 * idle * sin(2 * .pi * g / sway + 0.9),
             box: CGRect(x: 514, y: 184, width: 202, height: 152)) { p in
            p.move(to: CGPoint(x: 514, y: 322))
            p.addCurve(to: CGPoint(x: 716, y: 196), control1: CGPoint(x: 548, y: 236), control2: CGPoint(x: 632, y: 184))
            p.addCurve(to: CGPoint(x: 514, y: 322), control1: CGPoint(x: 694, y: 284), control2: CGPoint(x: 608, y: 336))
        }

        // The seed: it falls from above the tile, squashes as it lands and settles, then
        // breathes on its bottom.
        if t >= drop {
            let fall = seg(t, drop, land)
            let dy = -560 * (1 - fall * fall)
            let bounce = ring(t - land, 9, 6)
            let breathe = 0.015 * rest * sin(2 * .pi * t / breath)
            c.saveGState()
            c.translateBy(x: 0, y: dy)
            c.translateBy(x: 512, y: 650)
            c.rotate(by: -14 * .pi / 180)
            c.translateBy(x: -512, y: -650)
            c.translateBy(x: 512, y: 830)
            c.scaleBy(x: 1 + 0.09 * bounce + breathe, y: 1 - 0.12 * bounce + breathe)
            c.translateBy(x: -512, y: -830)
            let seed = CGMutablePath()
            seed.move(to: CGPoint(x: 512, y: 448))
            seed.addCurve(to: CGPoint(x: 512, y: 830), control1: CGPoint(x: 654, y: 532), control2: CGPoint(x: 668, y: 760))
            seed.addCurve(to: CGPoint(x: 512, y: 448), control1: CGPoint(x: 356, y: 760), control2: CGPoint(x: 370, y: 532))
            c.saveGState()
            c.addPath(seed)
            c.clip()
            linear(c, rgb(0xF8D586), rgb(0xC47A2C), from: CGPoint(x: 389, y: 448), to: CGPoint(x: 635, y: 830))
            c.restoreGState()
            let shine = CGMutablePath()
            shine.move(to: CGPoint(x: 512, y: 500))
            shine.addCurve(to: CGPoint(x: 512, y: 784), control1: CGPoint(x: 566, y: 580), control2: CGPoint(x: 566, y: 716))
            c.addPath(shine)
            c.setLineWidth(16)
            c.setLineCap(.round)
            c.setStrokeColor(rgb(0xFFF4D6, alpha: 0.55))
            c.strokePath()
            c.restoreGState()
        }
        c.restoreGState()
    }

    /// A leaf grown from `base` as `open` goes 0 to 1 (past 1 a little: the overshoot), turned
    /// `folded` degrees while closed and `swing` degrees as it sways.
    private static func leaf(_ c: CGContext, base: CGPoint, open: CGFloat, folded: CGFloat, swing: CGFloat,
                             box: CGRect, shape: (CGMutablePath) -> Void) {
        guard open > 0.001 else { return }
        let path = CGMutablePath()
        shape(path)
        c.saveGState()
        c.translateBy(x: base.x, y: base.y)
        c.rotate(by: (folded * (1 - min(open, 1)) + swing) * .pi / 180)
        c.scaleBy(x: open, y: open)
        c.translateBy(x: -base.x, y: -base.y)
        c.addPath(path)
        c.clip()
        linear(c, rgb(0xE4FBC4), rgb(0x8ED866), from: box.origin, to: CGPoint(x: box.maxX, y: box.maxY))
        c.restoreGState()
    }

    private static func linear(_ c: CGContext, _ a: CGColor, _ b: CGColor, from: CGPoint, to: CGPoint) {
        guard let g = CGGradient(colorsSpace: nil, colors: [a, b] as CFArray, locations: [0, 1]) else { return }
        c.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    // Easing, as the Android app's: 0 to 1 over [a, b], then shaped.
    private static func seg(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { min(1, max(0, (t - a) / (b - a))) }
    private static func smooth(_ x: CGFloat) -> CGFloat { x * x * (3 - 2 * x) }
    private static func cubicOut(_ x: CGFloat) -> CGFloat { 1 - pow(1 - x, 3) }
    private static func backOut(_ x: CGFloat) -> CGFloat {
        let k: CGFloat = 1.7
        return 1 + (k + 1) * pow(x - 1, 3) + k * pow(x - 1, 2)
    }
    /// A damped wobble after a hit `dt` seconds ago: 0 before it, then dying away.
    private static func ring(_ dt: CGFloat, _ hz: CGFloat, _ decay: CGFloat) -> CGFloat {
        dt < 0 ? 0 : exp(-decay * dt) * cos(2 * .pi * hz * dt)
    }
}
