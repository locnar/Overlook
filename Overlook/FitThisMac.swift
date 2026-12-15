import Foundation

/// Works out the EDID mode that fills an area of this Mac's screen: the largest size with the
/// area's aspect ratio (both sides multiples of 16, never larger than the area) that the KVM can
/// take, and the black border that centres it in the area.
///
/// The area is in points for `.points` and in pixels for the two pixel modes; the result and its
/// border are in the same unit.
enum FitThisMac {
    enum Mode: String, CaseIterable, Equatable, Sendable {
        /// One target pixel per point. Refresh 60 Hz (or the highest rate that fits).
        case points
        /// One target pixel per screen pixel, at the full area: the highest rate in 60/50/30 Hz
        /// at which the full size fits, or, when it does not fit even at 30 Hz, the largest size
        /// that does.
        case pixelsSharp
        /// One target pixel per screen pixel where possible, at 50 or 60 Hz: the largest size that
        /// fits at either, 60 Hz when both give the same size.
        case pixelsSmooth

        /// The segmented control's label.
        var label: String {
            switch self {
            case .points: return "Points"
            case .pixelsSharp: return "Pixels – Sharp"
            case .pixelsSmooth: return "Pixels – Smooth"
            }
        }

        /// Whether the area is measured in device pixels rather than points.
        var usesPixels: Bool { self != .points }
    }

    /// The highest pixel clock, in MHz, a 30 Hz mode may need (CVT reduced blanking). 297 MHz is
    /// what GL.iNet's own 3840×2160 at 30 Hz preset uses; 3408×2128 at 30 Hz (230.75 MHz) runs for
    /// hours on an RM1PE.
    static let ceilingMHz = 297.0

    /// The limits for a 50 or 60 Hz mode, which the KVM's capture falls behind on well before
    /// 297 MHz. Measured on an RM1PE on 2026-12-08: GL.iNet's 2560×1440 at 59.95 Hz preset
    /// (241.5 MHz, 88.8 kHz) captured at 60 fps; 2688×1680 (295.25 MHz, 103.7 kHz) and 2736×1648
    /// (294.5 MHz, 101.7 kHz) at 60 Hz captured 10 fps and stalled. Both the clock and the line
    /// rate are held to what was seen working, since which one the capture runs out of is not known.
    static let fastCeilingMHz = 241.5
    static let fastLineRateCeilingKHz = 88.8

    /// The rates tried, best first.
    static let refreshRates = [60, 50, 30]

    /// The black space around the mode inside the area. When the leftover is odd, the extra
    /// point or pixel goes to the right and to the bottom.
    struct Border: Equatable {
        let left: Int
        let right: Int
        let top: Int
        let bottom: Int
    }

    struct Fit: Equatable {
        let width: Int
        let height: Int
        /// The refresh asked for (60, 50 or 30); `timing.refreshHz` is the exact rate.
        let refreshHz: Int
        let timing: CVTReducedBlanking
        let border: Border

        var pixelClockMHz: Double { timing.pixelClockMHz }
    }

    /// The mode for an area of `width` × `height`, or nil when the area is smaller than the
    /// smallest EDID mode (640×480) or nothing fits under the ceiling.
    static func fit(width: Int, height: Int, mode: Mode) -> Fit? {
        let sizes = candidateSizes(width: width, height: height)
        guard let full = sizes.first else { return nil }

        switch mode {
        case .points, .pixelsSharp:
            if let rate = refreshRates.first(where: { fits(full, at: $0) }) {
                return make(full, rate: rate, area: (width, height))
            }
            let lowest = refreshRates[refreshRates.count - 1]
            return sizes.first { fits($0, at: lowest) }.map { make($0, rate: lowest, area: (width, height)) }
        case .pixelsSmooth:
            // The larger picture of the two rates; 60 Hz when they come out the same size.
            let at60 = sizes.first { fits($0, at: 60) }
            let at50 = sizes.first { fits($0, at: 50) }
            switch (at60, at50) {
            case let (fast?, slower?) where slower.width > fast.width:
                return make(slower, rate: 50, area: (width, height))
            case let (fast?, _):
                return make(fast, rate: 60, area: (width, height))
            case let (nil, slower?):
                return make(slower, rate: 50, area: (width, height))
            case (nil, nil):
                return nil
            }
        }
    }

    /// The border that centres `width` × `height` in the area; the odd one goes right and down.
    static func border(width: Int, height: Int, areaWidth: Int, areaHeight: Int) -> Border {
        let spareX = areaWidth - width
        let spareY = areaHeight - height
        return Border(left: spareX / 2, right: spareX - spareX / 2, top: spareY / 2, bottom: spareY - spareY / 2)
    }

    /// Sizes with the area's aspect ratio, largest first: each width a multiple of 16 no wider
    /// than the area (or 3840), with the height `width × areaHeight / areaWidth` rounded down to a
    /// multiple of 16, kept when it is within the area and 2160, and at least 640×480.
    static func candidateSizes(width areaWidth: Int, height areaHeight: Int) -> [(width: Int, height: Int)] {
        guard areaWidth > 0, areaHeight > 0 else { return [] }
        let widest = min(areaWidth, EDIDGenerator.maxWidth) / 16 * 16
        return stride(from: widest, through: EDIDGenerator.minWidth, by: -16).compactMap { width in
            let height = width * areaHeight / areaWidth / 16 * 16
            guard height >= EDIDGenerator.minHeight, height <= areaHeight, height <= EDIDGenerator.maxHeight else {
                return nil
            }
            return (width, height)
        }
    }

    /// Whether the KVM can capture `size` at `rate`: under 297 MHz at 30 Hz, and under the
    /// measured clock and line rate at 50 and 60 Hz.
    static func fits(_ size: (width: Int, height: Int), at rate: Int) -> Bool {
        let timing = CVTReducedBlanking(width: size.width, height: size.height, refreshHz: rate)
        if rate > 30 {
            return timing.pixelClockMHz <= fastCeilingMHz && timing.hFrequencyKHz <= fastLineRateCeilingKHz
        }
        return timing.pixelClockMHz <= ceilingMHz
    }

    private static func make(_ size: (width: Int, height: Int), rate: Int, area: (width: Int, height: Int)) -> Fit {
        Fit(
            width: size.width,
            height: size.height,
            refreshHz: rate,
            timing: CVTReducedBlanking(width: size.width, height: size.height, refreshHz: rate),
            border: border(width: size.width, height: size.height, areaWidth: area.width, areaHeight: area.height)
        )
    }
}
