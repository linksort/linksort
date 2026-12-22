import Foundation

/// Deterministic two-color gradient fallback for links without a cover image.
/// Exact port of `hash()` / `COLORS` from `components/CoverImage.jsx`.
public enum CoverGradient {
    /// CSS hex palette in the same order as the web app.
    public static let palette: [UInt32] = [
        0xE53E3E, // red
        0x3182CE, // blue
        0x00B5D8, // cyan
        0x805AD5, // purple
        0xD53F8C, // pink
        0xDD6B20, // orange
        0x38A169, // green
        0xD69E2E, // yellow
    ]

    public struct Spec: Equatable, Sendable {
        /// Index into `palette`.
        public var startIndex: Int
        public var endIndex: Int
        /// CSS `linear-gradient` angle in degrees (0 = bottom→top, 90 = left→right).
        public var angleDegrees: Int
    }

    /// JS: `h = Math.imul(h ^ str.charCodeAt(i), 2654435761); return (h ^ (h >>> 16)) >>> 0`
    /// `charCodeAt` yields UTF-16 code units, which we replicate here.
    public static func hash(_ str: String, seed: UInt32 = 0) -> UInt32 {
        var h = Int32(bitPattern: seed)
        for unit in str.utf16 {
            let x = h ^ Int32(bitPattern: UInt32(unit))
            h = Int32(truncatingIfNeeded: Int64(x) &* 2_654_435_761) // Math.imul (32-bit wrap)
        }
        let u = UInt32(bitPattern: h)
        return u ^ (u >> 16)
    }

    public static func spec(for id: String) -> Spec {
        let h1 = hash(id, seed: 1)
        let h2 = hash(id, seed: 2)
        let h3 = hash(id, seed: 3)
        let n = UInt32(palette.count)
        let c1 = Int(h1 % n)
        var c2 = Int(h2 % n)
        if c2 == c1 { c2 = (c2 + 1) % palette.count }
        let angle = Int(h3 % 360)
        return Spec(startIndex: c1, endIndex: c2, angleDegrees: angle)
    }

    /// Converts a CSS gradient angle to SwiftUI unit points. CSS angles are
    /// clockwise from "to top"; 0deg = bottom→top, 90deg = left→right.
    public static func unitPoints(forCSSAngle degrees: Int) -> (start: (x: Double, y: Double), end: (x: Double, y: Double)) {
        let rad = Double(degrees) * .pi / 180
        // Direction vector of the gradient line (towards end color).
        let dx = sin(rad)
        let dy = -cos(rad)
        let start = (x: 0.5 - dx / 2, y: 0.5 - dy / 2)
        let end = (x: 0.5 + dx / 2, y: 0.5 + dy / 2)
        return (start, end)
    }
}
