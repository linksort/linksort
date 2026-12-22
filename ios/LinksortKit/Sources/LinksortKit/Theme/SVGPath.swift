import SwiftUI

/// A minimal SVG path-data parser (M/L/H/V/C/S/Q/T/A/Z, absolute and relative)
/// so the web app's vector logo and custom icons can be drawn natively.
public struct SVGPath {
    public static func parse(_ d: String) -> Path {
        var path = Path()
        var tokens = Tokenizer(d)
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint?
        var lastCommand: Character = "M"

        func num() -> CGFloat? { tokens.nextNumber() }
        func point(relative: Bool) -> CGPoint? {
            guard let x = num(), let y = num() else { return nil }
            return relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
        }

        while let cmd = tokens.nextCommand() {
            let rel = cmd.isLowercase
            let upper = Character(cmd.uppercased())
            switch upper {
            case "M":
                guard let p = point(relative: rel) else { return path }
                path.move(to: p); current = p; start = p; lastControl = nil
                while tokens.peekIsNumber(), let p2 = point(relative: rel) {
                    path.addLine(to: p2); current = p2
                }
            case "L":
                while let p = point(relative: rel) { path.addLine(to: p); current = p }
                lastControl = nil
            case "H":
                while let x = num() {
                    current = CGPoint(x: rel ? current.x + x : x, y: current.y)
                    path.addLine(to: current)
                }
                lastControl = nil
            case "V":
                while let y = num() {
                    current = CGPoint(x: current.x, y: rel ? current.y + y : y)
                    path.addLine(to: current)
                }
                lastControl = nil
            case "C":
                while let c1 = point(relative: rel), let c2 = point(relative: rel), let p = point(relative: rel) {
                    path.addCurve(to: p, control1: c1, control2: c2)
                    lastControl = c2; current = p
                }
            case "S":
                while let c2 = point(relative: rel), let p = point(relative: rel) {
                    let c1: CGPoint
                    if let lc = lastControl, "CS".contains(Character(lastCommand.uppercased())) {
                        c1 = CGPoint(x: 2 * current.x - lc.x, y: 2 * current.y - lc.y)
                    } else { c1 = current }
                    path.addCurve(to: p, control1: c1, control2: c2)
                    lastControl = c2; current = p
                    lastCommand = cmd
                }
            case "Q":
                while let c = point(relative: rel), let p = point(relative: rel) {
                    path.addQuadCurve(to: p, control: c)
                    lastControl = c; current = p
                }
            case "T":
                while let p = point(relative: rel) {
                    let c: CGPoint
                    if let lc = lastControl, "QT".contains(Character(lastCommand.uppercased())) {
                        c = CGPoint(x: 2 * current.x - lc.x, y: 2 * current.y - lc.y)
                    } else { c = current }
                    path.addQuadCurve(to: p, control: c)
                    lastControl = c; current = p
                    lastCommand = cmd
                }
            case "A":
                while let rx = num(), let ry = num(), let rotation = num(), let largeArc = num(), let sweep = num(), let p = point(relative: rel) {
                    addArc(to: &path, from: current, to: p, rx: rx, ry: ry, rotationDegrees: rotation, largeArc: largeArc != 0, sweep: sweep != 0)
                    current = p
                }
                lastControl = nil
            case "Z":
                path.closeSubpath(); current = start; lastControl = nil
            default:
                break
            }
            lastCommand = cmd
        }
        return path
    }

    /// SVG elliptical arc → center parameterization (SVG spec appendix B.2.4),
    /// drawn as cubic Béziers so it survives the affine `SVGShape` transform.
    private static func addArc(to path: inout Path, from p0: CGPoint, to p1: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat, rotationDegrees: CGFloat, largeArc: Bool, sweep: Bool) {
        if p0 == p1 { return }
        var rx = abs(rxIn), ry = abs(ryIn)
        if rx == 0 || ry == 0 { path.addLine(to: p1); return }
        let phi = rotationDegrees * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1p = cosPhi * dx + sinPhi * dy
        let y1p = -sinPhi * dx + cosPhi * dy
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
        let num = max(0, rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p)
        let den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
        var coef = den == 0 ? 0 : sqrt(num / den)
        if largeArc == sweep { coef = -coef }
        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * -(ry * x1p / rx)
        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt(ux * ux + uy * uy) * sqrt(vx * vx + vy * vy)
            var a = acos(max(-1, min(1, dot / len)))
            if ux * vy - uy * vx < 0 { a = -a }
            return a
        }
        let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }
        // Split into segments of at most 90° and approximate each with a cubic.
        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        var t = theta1
        let k = 4 / 3 * tan(step / 4)
        func pointAt(_ a: CGFloat) -> CGPoint {
            let x = rx * cos(a), y = ry * sin(a)
            return CGPoint(x: cosPhi * x - sinPhi * y + cx, y: sinPhi * x + cosPhi * y + cy)
        }
        func derivAt(_ a: CGFloat) -> CGPoint {
            let x = -rx * sin(a), y = ry * cos(a)
            return CGPoint(x: cosPhi * x - sinPhi * y, y: sinPhi * x + cosPhi * y)
        }
        for _ in 0..<segments {
            let t2 = t + step
            let a = pointAt(t), b = pointAt(t2)
            let da = derivAt(t), db = derivAt(t2)
            path.addCurve(to: b, control1: CGPoint(x: a.x + k * da.x, y: a.y + k * da.y), control2: CGPoint(x: b.x - k * db.x, y: b.y - k * db.y))
            t = t2
        }
    }

    private struct Tokenizer {
        let chars: [Character]
        var index = 0
        init(_ s: String) { chars = Array(s) }

        private mutating func skipSeparators() {
            while index < chars.count, chars[index] == " " || chars[index] == "," || chars[index] == "\n" || chars[index] == "\t" || chars[index] == "\r" {
                index += 1
            }
        }

        mutating func nextCommand() -> Character? {
            skipSeparators()
            guard index < chars.count else { return nil }
            let c = chars[index]
            if c.isLetter {
                index += 1
                return c
            }
            // Implicit repeat of the previous command is handled by callers looping on numbers.
            return nil
        }

        mutating func peekIsNumber() -> Bool {
            skipSeparators()
            guard index < chars.count else { return false }
            let c = chars[index]
            return c.isNumber || c == "-" || c == "+" || c == "."
        }

        mutating func nextNumber() -> CGFloat? {
            skipSeparators()
            guard index < chars.count else { return nil }
            var s = ""
            var seenDot = false
            var seenExp = false
            var i = index
            if chars[i] == "-" || chars[i] == "+" { s.append(chars[i]); i += 1 }
            while i < chars.count {
                let c = chars[i]
                if c.isNumber { s.append(c); i += 1 }
                else if c == "." && !seenDot && !seenExp { seenDot = true; s.append(c); i += 1 }
                else if (c == "e" || c == "E") && !seenExp { seenExp = true; s.append(c); i += 1; if i < chars.count, chars[i] == "-" || chars[i] == "+" { s.append(chars[i]); i += 1 } }
                else { break }
            }
            guard let v = Double(s) else { return nil }
            index = i
            return CGFloat(v)
        }
    }
}

/// A shape drawn from SVG path data in a given viewBox.
public struct SVGShape: Shape {
    public let path: Path
    public let viewBox: CGRect

    public init(d: String, viewBox: CGRect = CGRect(x: 0, y: 0, width: 24, height: 24)) {
        self.path = SVGPath.parse(d)
        self.viewBox = viewBox
    }

    public func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / viewBox.width, rect.height / viewBox.height)
        let w = viewBox.width * scale
        let h = viewBox.height * scale
        let tx = rect.minX + (rect.width - w) / 2 - viewBox.minX * scale
        let ty = rect.minY + (rect.height - h) / 2 - viewBox.minY * scale
        let transform = CGAffineTransform(translationX: tx, y: ty).scaledBy(x: scale, y: scale)
        return path.applying(transform)
    }
}

/// Custom icons ported from `components/CustomIcons.jsx`.
public enum CustomIcon {
    public static let folder = "M10 4H4c-1.1 0-1.99.9-1.99 2L2 18c0 1.1.9 2 2 2h16c1.1 0 2-.9 2-2V8c0-1.1-.9-2-2-2h-8l-2-2z"
    public static let dotsVertical = "M12 8c1.1 0 2-.9 2-2s-.9-2-2-2-2 .9-2 2 .9 2 2 2zm0 2c-1.1 0-2 .9-2 2s.9 2 2 2 2-.9 2-2-.9-2-2-2zm0 6c-1.1 0-2 .9-2 2s.9 2 2 2 2-.9 2-2-.9-2-2-2z"
    public static let condensedList = "M4 15h16v-2H4v2zm0 4h16v-2H4v2zm0-8h16V9H4v2zm0-6v2h16V5H4z"
    public static let menu = "M3 18h18v-2H3v2zm0-5h18v-2H3v2zm0-7v2h18V6H3z"
    public static let tiles = "M3,3v8h8V3H3z M9,9H5V5h4V9z M3,13v8h8v-8H3z M9,19H5v-4h4V19z M13,3v8h8V3H13z M19,9h-4V5h4V9z M13,13v8h8v-8H13z M19,19h-4v-4h4V19z"
    public static let starBorder = "M22 9.24l-7.19-.62L12 2 9.19 8.63 2 9.24l5.46 4.73L5.82 21 12 17.27 18.18 21l-1.63-7.03L22 9.24zM12 15.4l-3.76 2.27 1-4.28-3.32-2.88 4.38-.38L12 6.1l1.71 4.04 4.38.38-3.32 2.88 1 4.28L12 15.4z"
    public static let starBorderViewBox = CGRect(x: 2, y: 2, width: 20, height: 20)
    public static let tag = "M21.41 11.58l-9-9C12.05 2.22 11.55 2 11 2H4c-1.1 0-2 .9-2 2v7c0 .55.22 1.05.59 1.42l9 9c.36.36.86.58 1.41.58s1.05-.22 1.41-.59l7-7c.37-.36.59-.86.59-1.41s-.23-1.06-.59-1.42zM13 20.01L4 11V4h7v-.01l9 9-7 7.02z"
    public static let maximize = "M21 11L21 3L13 3L16.29 6.29L6.29 16.29L3 13L3 21L11 21L7.71 17.71L17.71 7.71Z"
    public static let minimize = "M22,3.41l-5.29,5.29L20,12h-8V4l3.29,3.29L20.59,2L22,3.41z M3.41,22l5.29-5.29L12,20v-8H4l3.29,3.29L2,20.59L3.41,22z"
    public static let graph = "M8.4,18.2C8.78,18.7,9,19.32,9,20c0,1.66-1.34,3-3,3s-3-1.34-3-3s1.34-3,3-3c0.44,0,0.85,0.09,1.23,0.26l1.41-1.77 c-0.92-1.03-1.29-2.39-1.09-3.69l-2.03-0.68C4.98,11.95,4.06,12.5,3,12.5c-1.66,0-3-1.34-3-3s1.34-3,3-3s3,1.34,3,3 c0,0.07,0,0.14-0.01,0.21l2.03,0.68c0.64-1.21,1.82-2.09,3.22-2.32l0-2.16C9.96,5.57,9,4.4,9,3c0-1.66,1.34-3,3-3s3,1.34,3,3 c0,1.4-0.96,2.57-2.25,2.91v2.16c1.4,0.23,2.58,1.11,3.22,2.32l2.03-0.68C18,9.64,18,9.57,18,9.5c0-1.66,1.34-3,3-3s3,1.34,3,3 s-1.34,3-3,3c-1.06,0-1.98-0.55-2.52-1.37l-2.03,0.68c0.2,1.29-0.16,2.65-1.09,3.69l1.41,1.77C17.15,17.09,17.56,17,18,17 c1.66,0,3,1.34,3,3s-1.34,3-3,3s-3-1.34-3-3c0-0.68,0.22-1.3,0.6-1.8l-1.41-1.77c-1.35,0.75-3.01,0.76-4.37,0L8.4,18.2z"
    public static let logo = "M54.048 103H0.48V2.19999H18.624V86.296H54.048V103ZM62.6633 31H79.7993V103H62.6633V31ZM60.6473 10.696C60.6473 7.816 61.5593 5.464 63.3833 3.63999C65.2073 1.71999 67.7993 0.759995 71.1593 0.759995C74.5193 0.759995 77.2073 1.67199 79.2233 3.49599C81.2393 5.31999 82.2473 7.71999 82.2473 10.696C82.2473 13.672 81.2393 16.024 79.2233 17.752C77.2073 19.48 74.5193 20.344 71.1593 20.344C67.7993 20.344 65.2073 19.48 63.3833 17.752C61.5593 15.928 60.6473 13.576 60.6473 10.696ZM129.279 103V59.224C129.279 53.944 128.655 50.248 127.407 48.136C126.159 46.024 124.047 44.968 121.071 44.968C118.575 44.968 116.415 45.736 114.591 47.272C112.767 48.808 111.471 50.728 110.703 53.032V103H93.567V31H107.247L109.263 39.352H109.695C111.423 36.568 113.775 34.216 116.751 32.296C119.727 30.28 123.615 29.272 128.415 29.272C131.295 29.272 133.839 29.704 136.047 30.568C138.351 31.432 140.271 32.872 141.807 34.888C143.343 36.808 144.495 39.448 145.263 42.808C146.031 46.072 146.415 50.152 146.415 55.048V103H129.279ZM179.423 73.192H175.391V103H158.255V2.19999H175.391V61.672L178.847 59.656L190.799 31H209.375L196.127 59.512L189.935 64.408L196.703 69.304L211.391 103H192.095L179.423 73.192ZM241.79 83.848C241.79 81.832 241.118 80.152 239.774 78.808C238.526 77.368 236.894 76.072 234.878 74.92C232.862 73.672 230.702 72.424 228.398 71.176C226.19 69.928 224.078 68.392 222.062 66.568C220.046 64.744 218.366 62.536 217.022 59.944C215.774 57.352 215.15 54.088 215.15 50.152C215.15 43.432 216.974 38.248 220.622 34.6C224.27 30.952 229.646 29.128 236.75 29.128C240.974 29.128 244.958 29.608 248.702 30.568C252.446 31.432 255.422 32.536 257.63 33.88L253.598 47.128C251.774 46.36 249.566 45.64 246.974 44.968C244.382 44.2 241.838 43.816 239.342 43.816C234.638 43.816 232.286 45.784 232.286 49.72C232.286 51.544 232.91 53.08 234.158 54.328C235.502 55.48 237.182 56.632 239.198 57.784C241.214 58.936 243.326 60.136 245.534 61.384C247.838 62.632 249.998 64.216 252.014 66.136C254.03 67.96 255.662 70.216 256.91 72.904C258.254 75.592 258.926 78.904 258.926 82.84C258.926 89.464 256.91 94.792 252.878 98.824C248.846 102.856 242.846 104.872 234.878 104.872C230.942 104.872 227.054 104.392 223.214 103.432C219.47 102.472 216.446 101.224 214.142 99.688L218.894 85.864C220.91 87.016 223.214 88.024 225.806 88.888C228.494 89.752 231.278 90.184 234.158 90.184C236.366 90.184 238.19 89.704 239.63 88.744C241.07 87.688 241.79 86.056 241.79 83.848ZM265.35 67C265.35 54.232 267.846 44.728 272.838 38.488C277.83 32.248 284.79 29.128 293.718 29.128C303.318 29.128 310.47 32.296 315.174 38.632C319.878 44.968 322.23 54.424 322.23 67C322.23 79.864 319.734 89.416 314.742 95.656C309.75 101.8 302.742 104.872 293.718 104.872C274.806 104.872 265.35 92.248 265.35 67ZM283.062 67C283.062 74.2 283.878 79.768 285.51 83.704C287.142 87.64 289.878 89.608 293.718 89.608C297.366 89.608 300.054 87.928 301.782 84.568C303.606 81.112 304.518 75.256 304.518 67C304.518 59.608 303.702 53.992 302.07 50.152C300.438 46.312 297.654 44.392 293.718 44.392C290.358 44.392 287.718 46.12 285.798 49.576C283.974 52.936 283.062 58.744 283.062 67ZM366.051 47.992C363.747 47.128 361.635 46.696 359.715 46.696C357.123 46.696 354.867 47.416 352.947 48.856C351.123 50.296 349.875 52.312 349.203 54.904V103H332.067V31H345.171L347.187 39.64H347.763C349.011 36.472 350.787 34.024 353.091 32.296C355.491 30.472 358.227 29.56 361.299 29.56C363.603 29.56 365.859 30.04 368.067 31L366.051 47.992ZM372.295 31H380.215V17.464L397.351 12.136V31H411.319V46.264H397.351V77.656C397.351 81.784 397.735 84.712 398.503 86.44C399.367 88.168 400.855 89.032 402.967 89.032C404.407 89.032 405.703 88.888 406.855 88.6C408.007 88.312 409.255 87.88 410.599 87.304L412.759 100.984C410.647 102.04 408.199 102.904 405.415 103.576C402.631 104.344 399.703 104.728 396.631 104.728C391.159 104.728 387.031 103.144 384.247 99.976C381.559 96.808 380.215 91.48 380.215 83.992V46.264H372.295V31Z"
    public static let logoViewBox = CGRect(x: 0, y: 0, width: 413, height: 105)
}

/// A square custom icon rendered from SVG path data, sized like an SF Symbol.
public struct CustomIconView: View {
    public let d: String
    public var viewBox: CGRect = CGRect(x: 0, y: 0, width: 24, height: 24)
    public var size: CGFloat = 16

    public init(d: String, viewBox: CGRect = CGRect(x: 0, y: 0, width: 24, height: 24), size: CGFloat = 16) {
        self.d = d
        self.viewBox = viewBox
        self.size = size
    }

    public var body: some View {
        SVGShape(d: d, viewBox: viewBox)
            .fill(style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
    }
}

/// The Linksort wordmark (`components/Logo.jsx`).
public struct LogoView: View {
    public var width: CGFloat = 96
    public var height: CGFloat = 48
    public var color: Color = Theme.Colors.brand500

    public init(width: CGFloat = 96, height: CGFloat = 48, color: Color = Theme.Colors.brand500) {
        self.width = width
        self.height = height
        self.color = color
    }

    public var body: some View {
        SVGShape(d: CustomIcon.logo, viewBox: CustomIcon.logoViewBox)
            .fill(color, style: FillStyle(eoFill: true))
            .frame(width: width, height: height)
            .accessibilityLabel("Linksort")
    }
}
