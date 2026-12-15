import Foundation
import Testing
@testable import Overlook

/// One area and the mode it must get, written out by hand.
struct FitCase: Sendable, CustomTestStringConvertible {
    let areaWidth: Int
    let areaHeight: Int
    let mode: FitThisMac.Mode
    let width: Int
    let height: Int
    let refreshHz: Int
    let pixelClockKHz: Int

    var testDescription: String { "\(areaWidth)x\(areaHeight) \(mode)" }

    static let all: [FitCase] = [
        // 16-inch MacBook Pro, full screen below the notch: 1728×1080 pt, 3456×2160 px.
        FitCase(areaWidth: 1728, areaHeight: 1080, mode: .points, width: 1728, height: 1072, refreshHz: 60, pixelClockKHz: 124_750),
        FitCase(areaWidth: 3456, areaHeight: 2160, mode: .pixelsSharp, width: 3456, height: 2160, refreshHz: 30, pixelClockKHz: 237_500),
        // Smooth: 50 Hz gives a larger picture than 60 under the 241.5 MHz / 88.8 kHz limits.
        FitCase(areaWidth: 3456, areaHeight: 2160, mode: .pixelsSmooth, width: 2672, height: 1664, refreshHz: 50, pixelClockKHz: 241_250),
        // 16-inch, a maximized window's content area: 1728×958 pt, 3456×1916 px.
        FitCase(areaWidth: 1728, areaHeight: 958, mode: .points, width: 1728, height: 944, refreshHz: 60, pixelClockKHz: 109_750),
        FitCase(areaWidth: 3456, areaHeight: 1916, mode: .pixelsSharp, width: 3456, height: 1904, refreshHz: 30, pixelClockKHz: 209_250),
        FitCase(areaWidth: 3456, areaHeight: 1916, mode: .pixelsSmooth, width: 2848, height: 1568, refreshHz: 50, pixelClockKHz: 241_250),
        // 14-inch MacBook Pro full screen: 1512×945 pt, 3024×1890 px.
        FitCase(areaWidth: 1512, areaHeight: 945, mode: .points, width: 1504, height: 928, refreshHz: 60, pixelClockKHz: 95_250),
        FitCase(areaWidth: 3024, areaHeight: 1890, mode: .pixelsSharp, width: 3024, height: 1888, refreshHz: 30, pixelClockKHz: 182_750),
        FitCase(areaWidth: 3024, areaHeight: 1890, mode: .pixelsSmooth, width: 2672, height: 1664, refreshHz: 50, pixelClockKHz: 241_250),
        // Sharp at 30 Hz: 2880×1792 is over the 50 and 60 Hz limits (278.75 MHz at 50).
        FitCase(areaWidth: 2880, areaHeight: 1800, mode: .pixelsSharp, width: 2880, height: 1792, refreshHz: 30, pixelClockKHz: 165_750),
        // Points on a large display: too big for 60 and 50, so 30 at the full size.
        FitCase(areaWidth: 3200, areaHeight: 1800, mode: .points, width: 3200, height: 1792, refreshHz: 30, pixelClockKHz: 183_250),
        // Larger than 3840×2160 (a 6K display in pixels): capped, aspect kept.
        FitCase(areaWidth: 6016, areaHeight: 3384, mode: .pixelsSharp, width: 3840, height: 2160, refreshHz: 30, pixelClockKHz: 262_750),
        FitCase(areaWidth: 6016, areaHeight: 3384, mode: .pixelsSmooth, width: 2816, height: 1584, refreshHz: 50, pixelClockKHz: 241_250),
        // 13-inch MacBook Air at "More Space" (1710×1112 pt at 2×), on an RM1PE: Smooth used to
        // pick 2688×1680 and 2736×1648 at 60 Hz, which the KVM captured at 10 fps.
        FitCase(areaWidth: 3420, areaHeight: 2149, mode: .pixelsSmooth, width: 2672, height: 1664, refreshHz: 50, pixelClockKHz: 241_250),
        FitCase(areaWidth: 3420, areaHeight: 2068, mode: .pixelsSmooth, width: 2720, height: 1632, refreshHz: 50, pixelClockKHz: 240_500),
        FitCase(areaWidth: 3420, areaHeight: 2149, mode: .pixelsSharp, width: 3408, height: 2128, refreshHz: 30, pixelClockKHz: 230_750),
        // Very wide: the width cap binds and the full size fits at 60.
        FitCase(areaWidth: 4000, areaHeight: 1000, mode: .pixelsSharp, width: 3840, height: 960, refreshHz: 60, pixelClockKHz: 237_000),
    ]
}

@Suite("Fit this Mac")
struct FitThisMacTests {
    @Test func theLimitsAreNamedConstants() {
        #expect(FitThisMac.ceilingMHz == 297.0)
        #expect(FitThisMac.fastCeilingMHz == 241.5)
        #expect(FitThisMac.fastLineRateCeilingKHz == 88.8)
        #expect(FitThisMac.refreshRates == [60, 50, 30])
    }

    /// GL.iNet's 2560×1440 at 59.95 Hz preset is what an RM1PE was seen capturing at 60 fps; the
    /// same mode from the generator must still count as fitting at 60 Hz.
    @Test func theModeSeenWorkingAt60StillFits() {
        #expect(FitThisMac.fits((2560, 1440), at: 60))
    }

    /// The modes an RM1PE captured at 10 fps.
    @Test func theModesSeenFailingAt60NoLongerFit() {
        #expect(!FitThisMac.fits((2688, 1680), at: 60))
        #expect(!FitThisMac.fits((2736, 1648), at: 60))
    }

    @Test func smoothStaysAt60WhenTheFullSizeFitsThere() throws {
        let fit = try #require(FitThisMac.fit(width: 1920, height: 1200, mode: .pixelsSmooth))
        #expect(fit.width == 1920 && fit.height == 1200 && fit.refreshHz == 60)
    }

    @Test(arguments: FitCase.all)
    func eachAreaGetsItsMode(_ expected: FitCase) throws {
        let fit = try #require(FitThisMac.fit(width: expected.areaWidth, height: expected.areaHeight, mode: expected.mode))
        #expect(fit.width == expected.width)
        #expect(fit.height == expected.height)
        #expect(fit.refreshHz == expected.refreshHz)
        #expect(fit.timing.pixelClockKHz == expected.pixelClockKHz)
    }

    @Test(arguments: FitCase.all)
    func everyFitIsWithinTheRules(_ expected: FitCase) throws {
        let fit = try #require(FitThisMac.fit(width: expected.areaWidth, height: expected.areaHeight, mode: expected.mode))
        #expect(fit.width % 16 == 0 && fit.height % 16 == 0)
        #expect(fit.width <= expected.areaWidth && fit.height <= expected.areaHeight)
        #expect(fit.width <= 3840 && fit.height <= 2160)
        #expect(fit.pixelClockMHz <= FitThisMac.ceilingMHz)
        if fit.refreshHz > 30 {
            #expect(fit.pixelClockMHz <= FitThisMac.fastCeilingMHz)
            #expect(fit.timing.hFrequencyKHz <= FitThisMac.fastLineRateCeilingKHz)
        }
        // The border fills the rest of the area.
        let border = fit.border
        #expect(border.left + fit.width + border.right == expected.areaWidth)
        #expect(border.top + fit.height + border.bottom == expected.areaHeight)
        // And the generator takes the result.
        #expect(throws: Never.self) {
            try EDIDGenerator.make(width: fit.width, height: fit.height, refreshHz: fit.refreshHz)
        }
    }

    @Test func smoothIsTheLargestSizeUnderTheLimits() throws {
        // The next width up (with its height) is over the limits at 50 Hz, and so at 60.
        let fit = try #require(FitThisMac.fit(width: 3456, height: 2160, mode: .pixelsSmooth))
        let sizes = FitThisMac.candidateSizes(width: 3456, height: 2160)
        let index = try #require(sizes.firstIndex { $0.width == fit.width })
        let larger = sizes[index - 1]
        #expect(!FitThisMac.fits(larger, at: 50))
        #expect(!FitThisMac.fits(larger, at: 60))
        #expect(FitThisMac.fits((fit.width, fit.height), at: 50))
    }

    @Test func sharpFallsBackToALowerRateBeforeAShorterSize() throws {
        // 3456×2160 needs 482.0 MHz at 60 and 399.5 MHz at 50; 30 fits.
        #expect(CVTReducedBlanking(width: 3456, height: 2160, refreshHz: 60).pixelClockKHz == 482_000)
        #expect(CVTReducedBlanking(width: 3456, height: 2160, refreshHz: 50).pixelClockKHz == 399_500)
        let fit = try #require(FitThisMac.fit(width: 3456, height: 2160, mode: .pixelsSharp))
        #expect(fit.width == 3456 && fit.height == 2160 && fit.refreshHz == 30)
    }

    @Test func theBorderIsSplitEquallyWithTheOddOneRightAndDown() {
        // 16-inch full screen, Points: 1728×1072 in 1728×1080 leaves 8 points, 4 above and 4 below.
        #expect(FitThisMac.border(width: 1728, height: 1072, areaWidth: 1728, areaHeight: 1080)
            == FitThisMac.Border(left: 0, right: 0, top: 4, bottom: 4))
        // 14-inch, Points: 1504×928 in 1512×945 leaves 8 across and 17 down; the odd point goes below.
        #expect(FitThisMac.border(width: 1504, height: 928, areaWidth: 1512, areaHeight: 945)
            == FitThisMac.Border(left: 4, right: 4, top: 8, bottom: 9))
        // An odd leftover across: the extra point goes to the right.
        #expect(FitThisMac.border(width: 1504, height: 928, areaWidth: 1513, areaHeight: 928)
            == FitThisMac.Border(left: 4, right: 5, top: 0, bottom: 0))
        // 16-inch maximized, Smooth: 2880×1584 in 3456×1916.
        #expect(FitThisMac.border(width: 2880, height: 1584, areaWidth: 3456, areaHeight: 1916)
            == FitThisMac.Border(left: 288, right: 288, top: 166, bottom: 166))
    }

    @Test func aFitCarriesItsBorder() throws {
        let fit = try #require(FitThisMac.fit(width: 1512, height: 945, mode: .points))
        #expect(fit.border == FitThisMac.Border(left: 4, right: 4, top: 8, bottom: 9))
    }

    @Test func candidateSizesKeepTheAspectAndShrinkInSteps() {
        let sizes = FitThisMac.candidateSizes(width: 1728, height: 1080)
        #expect(sizes.first?.width == 1728 && sizes.first?.height == 1072)
        #expect(sizes.last?.width == 768 && sizes.last?.height == 480)
        for (larger, smaller) in zip(sizes, sizes.dropFirst()) {
            #expect(larger.width - smaller.width == 16)
            #expect(smaller.height <= larger.height)
        }
    }

    @Test func anAreaTooSmallForAnEDIDModeHasNoFit() {
        #expect(FitThisMac.fit(width: 600, height: 400, mode: .points) == nil)
        #expect(FitThisMac.fit(width: 0, height: 0, mode: .pixelsSmooth) == nil)
        #expect(FitThisMac.fit(width: 2000, height: 300, mode: .pixelsSharp) == nil)
    }
}
