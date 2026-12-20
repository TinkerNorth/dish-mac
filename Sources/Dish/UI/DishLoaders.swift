// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

extension EnvironmentValues {
    @Entry var dishAnimationsPaused = false
}

/// A rotating arc on a 64-unit canvas: the stroke is 6/64 of the size, the
/// arc covers 50/138 of the ring, and one turn takes 1.2 s.
struct DishSpinner: View {

    var size: CGFloat = 16
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dishAnimationsPaused) private var animationsPaused
    @State private var rotate = false

    private var shouldAnimate: Bool {
        !reduceMotion && !animationsPaused
    }

    var body: some View {
        let stroke = size * (6.0 / 64.0)
        let arcFraction: CGFloat = 50.0 / 138.0
        return ZStack {
            Circle()
                .stroke(DishTheme.spinnerTrack, lineWidth: stroke)
            Circle()
                .trim(from: 0, to: arcFraction)
                .stroke(DishTheme.primary, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                .rotationEffect(.degrees(shouldAnimate ? (rotate ? 360 : 0) : -90))
                .animation(shouldAnimate ? .linear(duration: 1.2).repeatForever(autoreverses: false) : nil, value: rotate)
        }
        .frame(width: size, height: size)
        .onAppear {
            rotate = shouldAnimate
        }
        .onChange(of: shouldAnimate) { _, active in
            rotate = active
        }
        .accessibilityLabel(L10n.app.loading)
    }
}

/// Three dots pulsing in opacity (0.25 to 1) and radius (4 to 6 units) on a
/// 1.2 s triangle wave, staggered 0.18 s apart.
struct DishDots: View {

    var size: CGFloat = 16
    var paused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dishAnimationsPaused) private var animationsPaused

    private var isPaused: Bool {
        paused || reduceMotion || animationsPaused
    }

    var body: some View {
        Group {
            if isPaused {
                staticDots
            } else {
                animatedDots
            }
        }
        .accessibilityLabel(L10n.app.working)
    }

    private var staticDots: some View {
        let scale = size / 64.0
        let diameter = scale * 10.0
        return HStack(spacing: scale * 6.0) {
            ForEach(0 ..< 3, id: \.self) { index in
                Circle()
                    .fill(DishTheme.primary)
                    .frame(width: diameter, height: diameter)
                    .opacity(0.45 + 0.25 * Double(index))
            }
        }
        .frame(width: size, height: size)
    }

    private var animatedDots: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: isPaused)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            let scale = size / 64.0
            HStack(spacing: scale * 6.0) {
                ForEach(0 ..< 3, id: \.self) { index in
                    let phase = ((now + Double(index) * 0.18).truncatingRemainder(dividingBy: 1.2)) / 1.2
                    let tri = CGFloat(1.0 - abs(phase - 0.5) * 2.0)
                    let opacity = 0.25 + 0.75 * Double(tri)
                    let radius = scale * (4.0 + 2.0 * tri)
                    Circle()
                        .fill(DishTheme.primary)
                        .frame(width: radius * 2, height: radius * 2)
                        .opacity(opacity)
                }
            }
            .frame(width: size, height: size)
        }
    }
}

/// An 80-unit highlight sliding across a 240-unit track every 1.4 s,
/// entering and leaving through the edges.
struct DishBar: View {

    var width: CGFloat = 240
    var paused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dishAnimationsPaused) private var animationsPaused

    private var isPaused: Bool {
        paused || reduceMotion || animationsPaused
    }

    private var height: CGFloat {
        width * (16.0 / 240.0)
    }

    private var trackHeight: CGFloat {
        width * (8.0 / 240.0)
    }

    private var sliderWidth: CGFloat {
        width * (80.0 / 240.0)
    }

    var body: some View {
        Group {
            if isPaused {
                barTrack(offset: (width - sliderWidth) / 2)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: isPaused)) { timeline in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    let phase = CGFloat(now.truncatingRemainder(dividingBy: 1.4) / 1.4)
                    let offset = -sliderWidth + (width + sliderWidth) * phase
                    barTrack(offset: offset)
                }
            }
        }
        .accessibilityLabel(L10n.app.loading)
    }

    private func barTrack(offset: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: trackHeight / 2)
                .fill(DishTheme.barTrack)
                .frame(width: width, height: trackHeight)
            RoundedRectangle(cornerRadius: trackHeight / 2)
                .fill(DishTheme.primary)
                .frame(width: sliderWidth, height: trackHeight)
                .offset(x: offset)
        }
        .frame(width: width, height: height, alignment: .leading)
        .clipped()
    }
}

/// The share of one period, 0 to 1, handed to its content on the display's
/// clock while running and parked at 0 otherwise: the wire's dashes crawl
/// on it at the loaders' pace. The one clock a view may read is this one.
struct DishCrawl<Content: View>: View {

    let running: Bool
    var periodSeconds = 1.2
    @ViewBuilder let content: (CGFloat) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dishAnimationsPaused) private var animationsPaused

    private var isPaused: Bool {
        !running || reduceMotion || animationsPaused
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: isPaused)) { timeline in
            content(share(at: timeline.date.timeIntervalSinceReferenceDate))
        }
    }

    private func share(at seconds: TimeInterval) -> CGFloat {
        guard !isPaused else { return 0 }
        return CGFloat(seconds.truncatingRemainder(dividingBy: periodSeconds) / periodSeconds)
    }
}
