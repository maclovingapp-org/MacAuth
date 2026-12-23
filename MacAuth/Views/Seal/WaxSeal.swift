import AppKit
import MacAuthCore
import SwiftUI

/// The wavy outline of a pressed blob of sealing wax.
struct ScallopShape: Shape {
    var lobes = 13
    var depth: CGFloat = 0.05

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        let steps = 240
        for step in 0...steps {
            let angle = Double(step) / Double(steps) * .pi * 2
            let r = radius * (1 - depth + depth * cos(Double(lobes) * angle))
            let point = CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// What is pressed into the wax.
enum SealMark: Equatable {
    case letters(String)
    case keyhole
    case symbol(String)
}

/// A wax seal: a lit, scalloped blob of wax with a pressed ring and a debossed
/// mark. Purely decorative for VoiceOver.
struct WaxSeal: View {
    var wax: Seal.WaxColor = .red
    var mark: SealMark
    var size: CGFloat = 84
    var casting = true

    var body: some View {
        let base = wax.base
        ZStack {
            ScallopShape()
                .fill(RadialGradient(
                    colors: [Color(nsColor: base.shaded(0.28)), Color(nsColor: base), Color(nsColor: base.shaded(-0.38))],
                    center: UnitPoint(x: 0.34, y: 0.26), startRadius: 0, endRadius: size * 0.85
                ))
            ScallopShape()
                .stroke(Color.white.opacity(0.18), lineWidth: max(0.6, size * 0.008))
                .scaleEffect(0.97)
            Circle()
                .stroke(Color(nsColor: base.shaded(-0.38)).opacity(0.55), lineWidth: size * 0.024)
                .frame(width: size * 0.64, height: size * 0.64)
            Circle()
                .stroke(Color.white.opacity(0.2), lineWidth: max(0.5, size * 0.01))
                .frame(width: size * 0.64, height: size * 0.64)
                .offset(y: size * 0.012)
            pressed
        }
        .frame(width: size, height: size)
        .shadow(color: casting ? Seal.shadowStrong : .clear, radius: size * 0.08, y: size * 0.07)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var pressed: some View {
        let deep = LinearGradient(colors: [Color(nsColor: wax.base.shaded(-0.62)), Color(nsColor: wax.base.shaded(-0.8))],
                                  startPoint: .top, endPoint: .bottom)
        switch mark {
        case let .letters(text):
            let font = Seal.serif(size * (text.count > 1 ? 0.34 : 0.46))
            ZStack {
                Text(text).font(font).foregroundStyle(Color.white.opacity(0.22)).offset(y: size * 0.015)
                Text(text).font(font).foregroundStyle(deep)
            }
            .minimumScaleFactor(0.5)
            .lineLimit(1)
            .frame(width: size * 0.56)
        case .keyhole:
            KeyholeShape()
                .fill(deep)
                .frame(width: size * 0.22, height: size * 0.34)
                .background(KeyholeShape().fill(Color.white.opacity(0.2)).offset(y: size * 0.012))
        case let .symbol(name):
            Image(systemName: name)
                .font(.system(size: size * 0.3, weight: .bold))
                .foregroundStyle(deep)
        }
    }
}

/// The keyhole from MacAuth's icon.
struct KeyholeShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let circle = CGRect(x: rect.minX, y: rect.minY, width: w, height: w)
        path.addEllipse(in: circle)
        path.move(to: CGPoint(x: rect.minX + w * 0.28, y: rect.minY + w * 0.78))
        path.addLine(to: CGPoint(x: rect.maxX - w * 0.28, y: rect.minY + w * 0.78))
        path.addLine(to: CGPoint(x: rect.maxX - w * 0.1, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.1, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// The seal for an account: its name decides the wax colour and the letters.
struct AccountSeal: View {
    var name: String
    var size: CGFloat = 84

    var body: some View {
        WaxSeal(wax: Seal.look(for: name).wax, mark: .letters(AccountStyle.monogram(for: name)), size: size)
    }
}

/// The countdown pressed into the paper around a seal: faint dashed rings and one
/// ring that drains as the code expires. Turns wax red in the last five seconds.
struct SealCountdownRing: View {
    var period: Int
    var now: Date
    var diameter: CGFloat
    var decorative = true
    var lineWidth: CGFloat = 3

    var body: some View {
        let fraction = CodeTiming.fractionRemaining(at: now, period: period)
        let ending = CodeTiming.secondsRemaining(at: now, period: period) <= 5
        ZStack {
            if decorative {
                ForEach(0..<4) { index in
                    Circle()
                        .stroke(Seal.ink.opacity(0.10 - Double(index) * 0.02),
                                style: StrokeStyle(lineWidth: 2, dash: [CGFloat(6 + index * 3), CGFloat(7 + index * 3)]))
                        .frame(width: diameter + 26 + CGFloat(index) * 32, height: diameter + 26 + CGFloat(index) * 32)
                }
            }
            Circle()
                .stroke(Seal.line, lineWidth: lineWidth)
                .frame(width: diameter, height: diameter)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(ending ? Seal.wax : Seal.ink2, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: diameter, height: diameter)
        }
        .frame(width: diameter, height: diameter)
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
    }
}

/// The small seconds badge on a seal.
struct SecondsBadge: View {
    var period: Int
    var now: Date

    var body: some View {
        let remaining = CodeTiming.secondsRemaining(at: now, period: period)
        Text("\(remaining)")
            .font(.system(size: 11, weight: .bold).monospacedDigit())
            .foregroundStyle(remaining <= 5 ? Seal.wax : Seal.ink)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Seal.paper, in: Capsule())
            .shadow(color: Seal.shadow, radius: 3, y: 2)
            .transaction { $0.animation = nil }
            .accessibilityElement()
            .accessibilityLabel("Time remaining")
            .accessibilityValue("\(remaining) seconds")
    }
}
