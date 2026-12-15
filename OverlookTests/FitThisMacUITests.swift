import AppKit
import Foundation
import MetalKit
import SwiftUI
import Testing
#if canImport(WebRTC)
import WebRTC
#endif
@testable import Overlook

/// Screens written out by hand. The 16-inch MacBook Pro's built-in display at its default
/// "looks like 1728 × 1117", with a 37-point notch strip; a 52-point title bar and toolbar.
private enum Screens {
    static let chrome = CGSize(width: 0, height: 52)

    /// Notched 16-inch, Dock at the bottom (70 points) under a 37-point menu bar.
    static let notchedDockBottom = FitThisMacScreen(
        size: CGSize(width: 1728, height: 1117),
        visibleSize: CGSize(width: 1728, height: 1010),
        notchHeight: 37,
        backingScale: 2
    )

    /// Notched 16-inch, Dock on the left (70 points wide).
    static let notchedDockSide = FitThisMacScreen(
        size: CGSize(width: 1728, height: 1117),
        visibleSize: CGSize(width: 1658, height: 1080),
        notchHeight: 37,
        backingScale: 2
    )

    /// A 27-inch 5K display at "looks like 2560 × 1440": no notch, a 25-point menu bar, Dock at
    /// the bottom.
    static let external5K = FitThisMacScreen(
        size: CGSize(width: 2560, height: 1440),
        visibleSize: CGSize(width: 2560, height: 1345),
        notchHeight: 0,
        backingScale: 2
    )
}

@MainActor
@Suite("Fit this Mac: measuring the screen")
struct FitThisMacMeasurementTests {
    @Test func aNotchedScreenLosesTheNotchStripInFullScreen() {
        let areas = FitThisMacAreas(screen: Screens.notchedDockBottom, windowChrome: Screens.chrome)
        #expect(areas.fullScreen == CGSize(width: 1728, height: 1080))
        #expect(areas.measuredArea(.fullScreen, mode: .points).width == 1728 && areas.measuredArea(.fullScreen, mode: .points).height == 1080)
        #expect(areas.measuredArea(.fullScreen, mode: .pixelsSharp).width == 3456 && areas.measuredArea(.fullScreen, mode: .pixelsSharp).height == 2160)
    }

    @Test func maximizedIsTheVisibleFrameLessTheWindowsChrome() {
        let areas = FitThisMacAreas(screen: Screens.notchedDockBottom, windowChrome: Screens.chrome)
        #expect(areas.maximized == CGSize(width: 1728, height: 958))
        #expect(areas.measuredArea(.maximized, mode: .pixelsSmooth).width == 3456 && areas.measuredArea(.maximized, mode: .pixelsSmooth).height == 1916)
    }

    @Test func aDockOnTheSideNarrowsOnlyTheMaximizedArea() {
        let areas = FitThisMacAreas(screen: Screens.notchedDockSide, windowChrome: Screens.chrome)
        #expect(areas.fullScreen == CGSize(width: 1728, height: 1080))
        #expect(areas.maximized == CGSize(width: 1658, height: 1028))
        let fit = areas.fit(.maximized, mode: .points)
        #expect(fit?.width == 1648 && fit?.height == 1008 && fit?.refreshHz == 60)
    }

    @Test func aScreenWithoutANotchIsUsedWhole() {
        let areas = FitThisMacAreas(screen: Screens.external5K, windowChrome: Screens.chrome)
        #expect(areas.fullScreen == CGSize(width: 2560, height: 1440))
        #expect(areas.maximized == CGSize(width: 2560, height: 1293))
        // Points: 2560×1440 at 60 Hz is 241.5 MHz, under the ceiling.
        let points = areas.fit(.fullScreen, mode: .points)
        #expect(points?.width == 2560 && points?.height == 1440 && points?.refreshHz == 60)
        // Pixels: 5120×2880 is capped at 3840×2160, which fits at 30 Hz.
        let sharp = areas.fit(.fullScreen, mode: .pixelsSharp)
        #expect(sharp?.width == 3840 && sharp?.height == 2160 && sharp?.refreshHz == 30)
    }

    @Test func the16InchEntriesMatchTheSizingTable() {
        let areas = FitThisMacAreas(screen: Screens.notchedDockBottom, windowChrome: Screens.chrome)
        #expect(areas.fit(.fullScreen, mode: .points)?.detail == "1728×1072 · 60 Hz")
        #expect(areas.fit(.maximized, mode: .points)?.detail == "1728×944 · 60 Hz")
        #expect(areas.fit(.fullScreen, mode: .pixelsSharp)?.detail == "3456×2160 · 30 Hz")
        #expect(areas.fit(.maximized, mode: .pixelsSharp)?.detail == "3456×1904 · 30 Hz")
        #expect(areas.fit(.fullScreen, mode: .pixelsSmooth)?.detail == "2672×1664 · 50 Hz")
        #expect(areas.fit(.maximized, mode: .pixelsSmooth)?.detail == "2848×1568 · 50 Hz")
    }

    @Test func theChromeIsTheFrameLessTheContentLayoutRect() {
        let chrome = FitThisMacWindowChrome.chrome(
            frameSize: CGSize(width: 1200, height: 800),
            contentLayoutSize: CGSize(width: 1200, height: 748)
        )
        #expect(chrome == CGSize(width: 0, height: 52))
        // A window seen only in full screen falls back to its title bar.
        let titleBar = FitThisMacWindowChrome.titleBarOnly(styleMask: [.titled, .closable, .resizable, .fullScreen, .fullSizeContentView])
        #expect(titleBar.width == 0)
        #expect(titleBar.height > 20 && titleBar.height < 40)
    }
}

@MainActor
@Suite("Fit this Mac: the mode")
struct FitThisMacModeTests {
    @Test func theModeDefaultsToPointsAndIsKeptOnThisMac() {
        let scratch = ScratchDefaults()
        let model = FitThisMacModel(defaults: scratch.defaults)
        #expect(model.mode == .points)

        model.mode = .pixelsSharp
        #expect(scratch.defaults.string(forKey: FitThisMacModel.modeKey) == "pixelsSharp")
        #expect(FitThisMacModel(defaults: scratch.defaults).mode == .pixelsSharp)
    }

    @Test func anotherWindowsModelFollowsTheChange() async {
        let scratch = ScratchDefaults()
        let first = FitThisMacModel(defaults: scratch.defaults)
        let second = FitThisMacModel(defaults: scratch.defaults)
        first.mode = .pixelsSmooth
        #expect(await waitUntil { second.mode == .pixelsSmooth })
    }

    @Test func anUnknownStoredValueReadsAsPoints() {
        let scratch = ScratchDefaults()
        scratch.defaults.set("sideways", forKey: FitThisMacModel.modeKey)
        #expect(FitThisMacModel(defaults: scratch.defaults).mode == .points)
    }
}

@Suite("Fit this Mac: our own EDIDs read back")
struct FittedEDIDTests {
    @Test func anOverlookEDIDGivesBackItsSizeAndNominalRate() throws {
        for (width, height, refresh) in [(1728, 1072, 60), (3456, 2160, 30), (640, 480, 50), (2816, 1760, 60)] {
            let hex = try EDIDGenerator.make(width: width, height: height, refreshHz: refresh).hex
            #expect(FittedEDID(hex: hex) == FittedEDID(width: width, height: height, refreshHz: refresh))
        }
    }

    @Test func anyOtherEDIDIsNotOurs() throws {
        for option in EDIDCatalog.options {
            guard let edid = option.edid else { continue }
            #expect(FittedEDID(hex: edid) == nil, "\(option.id)")
        }
        #expect(FittedEDID(hex: "") == nil)
        #expect(FittedEDID(hex: "00 ff ff") == nil)
    }
}

// MARK: - The picker

private let fitAreas = FitThisMacAreas(screen: Screens.notchedDockBottom, windowChrome: Screens.chrome)

private func hex(_ width: Int, _ height: Int, _ refresh: Int) -> String {
    (try? EDIDGenerator.make(width: width, height: height, refreshHz: refresh).hex) ?? ""
}

/// A device whose EDID is whatever was last set, and which records every set.
private func edidDevice(initial: String) -> (StubDevice, () -> String) {
    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var edid: String
        init(_ edid: String) { self.edid = edid }
    }
    let box = Box(initial)
    let device = StubDevice { request in
        switch request.path {
        case "/api/upgrade/get_edid":
            return .ok(.object(["edid": .string(box.lock.withLock { box.edid })]))
        case "/api/upgrade/edid":
            // The multipart body's one field.
            let text = request.bodyText
            if let start = text.range(of: "name=\"edid\"\r\n\r\n"), let end = text.range(of: "\r\n--", range: start.upperBound..<text.endIndex) {
                let value = String(text[start.upperBound..<end.lowerBound])
                box.lock.withLock { box.edid = value }
            }
            return .ok(.object(["status": .string("success")]))
        default:
            return .ok()
        }
    }
    return (device, { box.lock.withLock { box.edid } })
}

@MainActor
@Suite("Fit this Mac: the EDID picker")
struct FitThisMacPickerTests {
    private func makeActions(edid: String = "", mode: FitThisMac.Mode = .points) throws -> (SettingsPanelFixture, WebUISettingsActions, FitThisMacModel) {
        let (device, _) = edidDevice(initial: edid)
        let fixture = try SettingsPanelFixture(device: device, config: [:])
        let fit = FitThisMacModel(defaults: fixture.scratch.defaults)
        fit.mode = mode
        fit.setAreas(fitAreas)
        var actions = fixture.actions
        actions.fitThisMac = fit
        return (fixture, actions, fit)
    }

    @Test func anOverlookEDIDThatFitsShowsItsEntry() throws {
        let (fixture, actions, _) = try makeActions()
        fixture.model.currentEdid = hex(1728, 1072, 60)
        actions.syncEdidSelectionFromCurrent()
        #expect(fixture.model.selectedEdidOption == FitThisMacTarget.fullScreen.optionID)
        #expect(fixture.model.fittedElsewhere == nil)

        fixture.model.currentEdid = hex(1728, 944, 60)
        actions.syncEdidSelectionFromCurrent()
        #expect(fixture.model.selectedEdidOption == FitThisMacTarget.maximized.optionID)
    }

    @Test func anOverlookEDIDForAnotherSizeShowsTheDisabledRowNotCustom() throws {
        let (fixture, actions, fit) = try makeActions()
        fixture.model.currentEdid = hex(2672, 1664, 50)
        actions.syncEdidSelectionFromCurrent()
        #expect(fixture.model.selectedEdidOption == FitThisMacTarget.otherScreenOptionID)
        #expect(fixture.model.fittedElsewhere == FittedEDID(width: 2672, height: 1664, refreshHz: 50))

        let rows = EDIDPicker.rows(fullScreen: fit.fit(.fullScreen), maximized: fit.fit(.maximized), fittedElsewhere: fixture.model.fittedElsewhere)
        #expect(rows.contains(.entry(
            id: FitThisMacTarget.otherScreenOptionID,
            title: DeviceMenuTitle(name: "Fitted for another screen", address: "2672×1664 · 50 Hz"),
            isEnabled: false
        )))

        // The same EDID is Pixels – Smooth's full-screen entry: switching the mode shows it.
        fit.mode = .pixelsSmooth
        actions.resyncFitSelection()
        #expect(fixture.model.selectedEdidOption == FitThisMacTarget.fullScreen.optionID)
        #expect(fixture.model.fittedElsewhere == nil)
    }

    @Test func aGLiNetPresetShowsThePreset() throws {
        let (fixture, actions, _) = try makeActions()
        fixture.model.currentEdid = try #require(EDIDCatalog.resolvedEdid(forID: "E2560x1440"))
        actions.syncEdidSelectionFromCurrent()
        #expect(fixture.model.selectedEdidOption == "E2560x1440")
        #expect(fixture.model.fittedElsewhere == nil)
    }

    @Test func anyOtherEDIDShowsCustom() throws {
        let (fixture, actions, _) = try makeActions()
        let edited = hex(1728, 1072, 60).replacingOccurrences(of: "3e cc", with: "10 ac") // another vendor
        fixture.model.currentEdid = edited
        actions.syncEdidSelectionFromCurrent()
        #expect(fixture.model.selectedEdidOption == EDIDCatalog.customOptionID)
        #expect(fixture.model.customEdidDraft == edited)
    }

    @Test func aResyncLeavesACustomDraftAlone() throws {
        let (fixture, actions, fit) = try makeActions()
        fixture.model.currentEdid = "00 ff ff ff"
        fixture.model.selectedEdidOption = EDIDCatalog.customOptionID
        fixture.model.customEdidDraft = "typing…"
        fit.mode = .pixelsSharp
        actions.resyncFitSelection()
        #expect(fixture.model.customEdidDraft == "typing…")
    }

    @Test func fullScreenWinsWhenBothEntriesAreTheSameSize() {
        let fit = FitThisMac.fit(width: 1728, height: 1080, mode: .points)
        #expect(WebUISettingsActions.fitSelection(for: FittedEDID(width: 1728, height: 1072, refreshHz: 60), fullScreen: fit, maximized: fit)
            == FitThisMacTarget.fullScreen.optionID)
        // The refresh counts too.
        #expect(WebUISettingsActions.fitSelection(for: FittedEDID(width: 1728, height: 1072, refreshHz: 30), fullScreen: fit, maximized: fit)
            == FitThisMacTarget.otherScreenOptionID)
    }

    @Test func applyingAnEntrySendsExactlyTheGeneratedHex() async throws {
        let (device, current) = edidDevice(initial: "")
        let fixture = try SettingsPanelFixture(device: device, config: [:])
        let fit = FitThisMacModel(defaults: fixture.scratch.defaults)
        fit.setAreas(fitAreas)
        var actions = fixture.actions
        actions.fitThisMac = fit

        await actions.applyFit(.maximized)

        let sets = device.requests(to: "/api/upgrade/edid")
        #expect(sets.count == 1)
        let expected = hex(1728, 944, 60)
        #expect(sets.first?.bodyText.contains("name=\"edid\"\r\n\r\n\(expected)\r\n") == true)
        #expect(current() == expected)
        // Read back as Custom does, and shown as the entry.
        #expect(device.requests(to: "/api/upgrade/get_edid").count == 1)
        #expect(fixture.model.currentEdid == expected)
        #expect(fixture.model.selectedEdidOption == FitThisMacTarget.maximized.optionID)
        #expect(fixture.model.errorHistory.isEmpty)
    }

    @Test func eachModeAppliesItsOwnSize() async throws {
        for (mode, expected) in [(FitThisMac.Mode.pixelsSharp, hex(3456, 2160, 30)), (.pixelsSmooth, hex(2672, 1664, 50))] {
            let (device, current) = edidDevice(initial: "")
            let fixture = try SettingsPanelFixture(device: device, config: [:])
            let fit = FitThisMacModel(defaults: fixture.scratch.defaults)
            fit.mode = mode
            fit.setAreas(fitAreas)
            var actions = fixture.actions
            actions.fitThisMac = fit
            await actions.applyFit(.fullScreen)
            #expect(current() == expected, "\(mode)")
            #expect(fixture.model.selectedEdidOption == FitThisMacTarget.fullScreen.optionID, "\(mode)")
        }
    }

    @Test func withoutAScreenNothingIsSent() async throws {
        let (device, _) = edidDevice(initial: "")
        let fixture = try SettingsPanelFixture(device: device, config: [:])
        var actions = fixture.actions
        actions.fitThisMac = FitThisMacModel(defaults: fixture.scratch.defaults)
        await actions.applyFit(.fullScreen)
        #expect(device.requests(to: "/api/upgrade/edid").isEmpty)
        #expect(!fixture.model.errorHistory.isEmpty)
    }

    @Test func theMenuListsFitThisMacThenThePresetsThenCustom() {
        let rows = EDIDPicker.rows(fullScreen: fitAreas.fit(.fullScreen, mode: .points), maximized: fitAreas.fit(.maximized, mode: .points), fittedElsewhere: nil)
        #expect(rows.first == .header("Fit this Mac"))
        #expect(rows[1] == .entry(id: "FIT_FULLSCREEN", title: DeviceMenuTitle(name: "Full screen", address: "1728×1072 · 60 Hz"), isEnabled: true))
        #expect(rows[2] == .entry(id: "FIT_MAXIMIZED", title: DeviceMenuTitle(name: "Maximized window", address: "1728×944 · 60 Hz"), isEnabled: true))
        #expect(rows[3] == .separator)
        let ids = rows.dropFirst(4).compactMap { row -> String? in
            if case let .entry(id, _, _) = row { return id }
            return nil
        }
        #expect(ids == EDIDCatalog.options.map(\.id))
        #expect(ids.last == EDIDCatalog.customOptionID)
    }

    @Test func anUnknownScreenDisablesTheEntries() {
        let rows = EDIDPicker.rows(fullScreen: nil, maximized: nil, fittedElsewhere: nil)
        #expect(rows[1] == .entry(id: "FIT_FULLSCREEN", title: DeviceMenuTitle(name: "Full screen", address: "—"), isEnabled: false))
    }

    @Test func thePopUpButtonHoldsTheRowsAndShowsTheSelection() {
        let rows = EDIDPicker.rows(
            fullScreen: fitAreas.fit(.fullScreen, mode: .points),
            maximized: fitAreas.fit(.maximized, mode: .points),
            fittedElsewhere: FittedEDID(width: 2672, height: 1664, refreshHz: 50)
        )
        let button = EDIDPopUpNSButton(frame: NSRect(x: 0, y: 0, width: 320, height: 24), pullsDown: false)
        EDIDPopUpButton.build(rows, into: button)
        let items = button.menu?.items ?? []
        #expect(items.count == rows.count)
        #expect(items[0].isSectionHeader)
        // An attributed title replaces the plain one: the row reads name, tab, size.
        #expect(items[3].representedObject as? String == FitThisMacTarget.otherScreenOptionID)
        #expect(items[3].attributedTitle?.string == "Fitted for another screen\t2672×1664 · 50 Hz")
        #expect(!items[3].isEnabled)
        #expect(items[4].isSeparatorItem)
        #expect(EDIDPopUpButton.itemIndex(of: FitThisMacTarget.maximized.optionID, in: items) == 2)
        #expect(EDIDPopUpButton.itemIndex(of: "nothing", in: items) == -1)
        // The size sits after a tab, right-aligned, in the attributed title.
        #expect(items[1].attributedTitle?.string == "Full screen\t1728×1072 · 60 Hz")
        #expect(button.rowTitles.keys.sorted() == [1, 2, 3])
    }
}

// MARK: - Drawing and the mouse

@MainActor
@Suite("Fit this Mac: exact-scale video")
struct FitThisMacPlacementTests {
    private let fits = [
        fitAreas.fit(.fullScreen, mode: .points),
        fitAreas.fit(.maximized, mode: .points),
    ].compactMap { $0 }
    private let sharpFits = [
        fitAreas.fit(.fullScreen, mode: .pixelsSharp),
        fitAreas.fit(.maximized, mode: .pixelsSharp),
    ].compactMap { $0 }

    @Test func pointsDrawsOneVideoPixelPerPoint() {
        let view = CGSize(width: 1728, height: 1080)
        let video = CGSize(width: 1728, height: 1072)
        let placement = FitThisMac.placement(videoSize: video, viewSize: view, mode: .points, fits: fits, backingScale: 2)
        #expect(placement == .exact(pointsPerPixel: 1, backingScale: 2))
        #expect(VideoSelectionGeometry.contentRect(viewSize: view, videoSize: video, placement: placement)
            == CGRect(x: 0, y: 4, width: 1728, height: 1072))
    }

    @Test func sharpDrawsOneVideoPixelPerDevicePixel() {
        let view = CGSize(width: 1728, height: 1080)
        let video = CGSize(width: 3456, height: 2160)
        let placement = FitThisMac.placement(videoSize: video, viewSize: view, mode: .pixelsSharp, fits: sharpFits, backingScale: 2)
        #expect(placement == .exact(pointsPerPixel: 0.5, backingScale: 2))
        #expect(VideoSelectionGeometry.contentRect(viewSize: view, videoSize: video, placement: placement)
            == CGRect(x: 0, y: 0, width: 1728, height: 1080))

        // Maximized: 3456×1904 in a 1728×958 window is 1728×952 points, 3 points of black above
        // and below.
        let maximized = CGSize(width: 1728, height: 958)
        let small = CGSize(width: 3456, height: 1904)
        let rect = VideoSelectionGeometry.contentRect(
            viewSize: maximized,
            videoSize: small,
            placement: FitThisMac.placement(videoSize: small, viewSize: maximized, mode: .pixelsSharp, fits: sharpFits, backingScale: 2)
        )
        #expect(rect == CGRect(x: 0, y: 3, width: 1728, height: 952))
    }

    @Test func smoothIsAlwaysScaledToFit() {
        let smoothFits = [fitAreas.fit(.fullScreen, mode: .pixelsSmooth)].compactMap { $0 }
        let placement = FitThisMac.placement(
            videoSize: CGSize(width: 2704, height: 1680),
            viewSize: CGSize(width: 1728, height: 1080),
            mode: .pixelsSmooth,
            fits: smoothFits,
            backingScale: 2
        )
        #expect(placement == .fit)
    }

    @Test func anotherSizeOrTooSmallAViewIsScaledToFit() {
        // Not a Fit this Mac size.
        #expect(FitThisMac.placement(
            videoSize: CGSize(width: 1920, height: 1080), viewSize: CGSize(width: 1728, height: 1080),
            mode: .points, fits: fits, backingScale: 2
        ) == .fit)
        // The right size, but the window is smaller than it.
        #expect(FitThisMac.placement(
            videoSize: CGSize(width: 1728, height: 1072), viewSize: CGSize(width: 1200, height: 745),
            mode: .points, fits: fits, backingScale: 2
        ) == .fit)
        // No stream yet.
        #expect(FitThisMac.placement(videoSize: nil, viewSize: CGSize(width: 1728, height: 1080), mode: .points, fits: fits, backingScale: 2) == .fit)
    }

    @Test func aWindowAFractionShortStillGetsExactScale() {
        // Held to the video's aspect, the window's content can come out half a point short.
        let placement = FitThisMac.placement(
            videoSize: CGSize(width: 1728, height: 944), viewSize: CGSize(width: 1728, height: 943.5),
            mode: .points, fits: fits, backingScale: 2
        )
        #expect(placement == .exact(pointsPerPixel: 1, backingScale: 2))
    }

    @Test func theOddPixelOfBlackGoesRightAndDown() {
        let rect = VideoSelectionGeometry.exactRect(
            viewSize: CGSize(width: 1513, height: 945), videoSize: CGSize(width: 1504, height: 928),
            pointsPerPixel: 1, backingScale: 1
        )
        #expect(rect == CGRect(x: 4, y: 8, width: 1504, height: 928))
    }

    @Test func theMouseMapsThroughTheExactRect() {
        let scratch = ScratchDefaults()
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        let view = CGSize(width: 2000, height: 1200)
        let video = CGSize(width: 1728, height: 1072)
        input.videoPlacement = .exact(pointsPerPixel: 1, backingScale: 2)
        let rect = input.videoContentRect(viewSize: view, videoSize: video)
        #expect(rect == CGRect(x: 136, y: 64, width: 1728, height: 1072))

        // The picture's corners and centre.
        #expect(input.normalizePointInViewToVideo(pointInView: CGPoint(x: 136, y: 64), viewSize: view, videoSize: video) == .zero)
        #expect(input.normalizePointInViewToVideo(pointInView: CGPoint(x: 1000, y: 600), viewSize: view, videoSize: video) == CGPoint(x: 0.5, y: 0.5))
        // The black border clamps to the edge.
        #expect(input.normalizePointInViewToVideo(pointInView: CGPoint(x: 10, y: 10), viewSize: view, videoSize: video) == .zero)
        // One point moved is one video pixel moved, in relative mode too.
        #expect(input.computeRelativeDeltaScale(viewSize: view, videoSize: video) == 1)

        // Scaled to fit, the same view maps differently.
        input.videoPlacement = .fit
        #expect(input.computeRelativeDeltaScale(viewSize: view, videoSize: video) != 1)
    }

    @Test func theCaptureRegionAndOCRUseTheSameRect() {
        let view = CGSize(width: 2000, height: 1200)
        let video = CGSize(width: 1728, height: 1072)
        let placement = VideoPlacement.exact(pointsPerPixel: 1, backingScale: 2)
        // A box over the picture's top-left quarter.
        let box = CGRect(x: 136, y: 64, width: 864, height: 536)
        let region = VideoSelectionGeometry.normalizedRegion(forViewRect: box, viewSize: view, videoSize: video, placement: placement)
        #expect(region == CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        let pixels = VideoSelectionGeometry.videoPixelRect(forViewRect: box, viewSize: view, videoSize: video, placement: placement)
        #expect(pixels == CGRect(x: 0, y: 0, width: 864, height: 536))
        // A drag that starts in the black border starts at the picture's edge.
        let band = VideoSelectionGeometry.selectionRect(
            from: CGPoint(x: 0, y: 0), to: CGPoint(x: 500, y: 300), viewSize: view, videoSize: video, placement: placement
        )
        #expect(band == CGRect(x: 136, y: 64, width: 364, height: 236))
    }

    @Test func theVideoViewIsLaidOutInTheExactRect() {
        let bounds = CGRect(x: 0, y: 0, width: 2000, height: 1200)
        // Top-left coordinates in, the container's bottom-left ones out.
        #expect(TrackingContainerView.videoFrame(for: CGRect(x: 136, y: 64, width: 1728, height: 1072), in: bounds)
            == CGRect(x: 136, y: 64, width: 1728, height: 1072))
        #expect(TrackingContainerView.videoFrame(for: CGRect(x: 10, y: 20, width: 100, height: 50), in: CGRect(x: 0, y: 0, width: 200, height: 100))
            == CGRect(x: 10, y: 30, width: 100, height: 50))
        #expect(TrackingContainerView.videoFrame(for: nil, in: bounds) == bounds)
    }

    @Test func theModelPlacesOnlyItsOwnSizes() {
        let scratch = ScratchDefaults()
        let model = FitThisMacModel(defaults: scratch.defaults)
        let view = CGSize(width: 1728, height: 1080)
        // No screen yet: scaled to fit.
        #expect(model.placement(videoSize: CGSize(width: 1728, height: 1072), viewSize: view) == .fit)
        model.setAreas(fitAreas)
        #expect(model.placement(videoSize: CGSize(width: 1728, height: 1072), viewSize: view) == .exact(pointsPerPixel: 1, backingScale: 2))
        model.mode = .pixelsSharp
        #expect(model.placement(videoSize: CGSize(width: 1728, height: 1072), viewSize: view) == .fit)
        #expect(model.placement(videoSize: CGSize(width: 3456, height: 2160), viewSize: view) == .exact(pointsPerPixel: 0.5, backingScale: 2))
    }
}

// MARK: - The console window, as the app builds it

/// Runs the main run loop until `condition` holds or `timeout` passes; SwiftUI mounts views,
/// runs `onAppear` and hands windows over on later passes of it.
@MainActor
private func settle(timeout: TimeInterval = 3, until condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
private func edidPopUps(in view: NSView) -> [EDIDPopUpNSButton] {
    var found: [EDIDPopUpNSButton] = []
    if let button = view as? EDIDPopUpNSButton { found.append(button) }
    for subview in view.subviews { found += edidPopUps(in: subview) }
    return found
}

@MainActor
@Suite("Fit this Mac: the console window")
struct FitThisMacConsoleWindowTests {
    /// The window as `ConsoleWindowRoot` builds it, on a session connected to a stub device, in a
    /// window of its own that is never shown.
    private func makeWindow(_ scratch: ScratchDefaults) throws -> (NSWindow, NSHostingView<AnyView>, ConsoleSession) {
        let catalog = Fixtures.catalog(scratch)
        let session = ConsoleSession(
            catalog: catalog,
            defaults: scratch.defaults,
            link: RecordingSessionLink(catalog: catalog),
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            connectionLog: .inMemory()
        )
        session.connection.glkvmClient = try StubDevice { _ in .ok() }.makeClient()
        session.connection.connectedDevice = Fixtures.device()

        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 1200, height: 800),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(ContentView().consoleSession(session).environmentObject(catalog)))
        window.contentView = host
        return (window, host, session)
    }

    private func close(_ window: NSWindow) {
        window.contentView = nil
        window.close()
    }

    /// The bug: the Fit this Mac model only learnt its window from a hook that read
    /// `nsView.window` in `updateNSView`, which ran once before the view was in the window and
    /// not again, so both entries showed "—" and were disabled. Built here the way the app
    /// builds it, the pop-up's entries are enabled with a size as soon as the panel opens.
    @Test func theFitEntriesAreEnabledWithSizesWhenTheSettingsPanelOpens() async throws {
        let scratch = ScratchDefaults()
        let (window, host, session) = try makeWindow(scratch)
        defer { close(window) }

        // ContentView opens Connections on first appearance; Settings is opened after that,
        // as the toolbar's button would.
        try await settle { session.panels.openPanel != nil }
        session.panels.show(.settings)

        var items: [NSMenuItem] = []
        func fitItems() -> [NSMenuItem] {
            host.layoutSubtreeIfNeeded()
            guard let menu = edidPopUps(in: host).first?.menu else { return [] }
            return FitThisMacTarget.allCases.compactMap { target in
                menu.items.first { ($0.representedObject as? String) == target.optionID }
            }
        }
        // The pop-up itself waits for the panel's load from the device.
        try await settle {
            items = fitItems()
            return items.count == 2 && items.allSatisfy(\.isEnabled) && edidPopUps(in: host).first?.isEnabled == true
        }

        let button = try #require(edidPopUps(in: host).first)
        #expect(button.isEnabled)
        #expect(button.target != nil && button.action != nil)
        #expect(items.count == 2)
        for (item, target) in zip(items, FitThisMacTarget.allCases) {
            #expect(item.isEnabled, "\(target.label)")
            // Chosen through the pop-up: the item has the cell's action, and the button its own.
            #expect(item.action != nil && item.target != nil, "\(target.label)")
            let title = item.attributedTitle?.string ?? item.title
            #expect(title.hasPrefix(target.label + "\t"), "\(title)")
            #expect(!title.hasSuffix(EDIDPicker.unavailableDetail), "\(title)")
            #expect(title.contains("×") && title.hasSuffix("Hz"), "\(title)")
        }
    }

    @Test func theHookHandsTheWindowToTheModel() async throws {
        let scratch = ScratchDefaults()
        let model = FitThisMacModel(defaults: scratch.defaults)
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 800, height: 500),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { close(window) }
        #expect(!model.hasWindow)
        #expect(model.fit(.fullScreen) == nil)

        window.contentView = NSHostingView(rootView: Color.clear.background(FitThisMacWindowHook(model: model)))
        try await settle { model.areas != nil }

        #expect(model.hasWindow)
        #expect(model.areas != nil)
        #expect(model.fit(.fullScreen) != nil)
        #expect(model.fit(.maximized) != nil)
    }
}

// MARK: - Nearest-neighbour filtering at exact scale

@MainActor
@Suite("Fit this Mac: scaling filter")
struct FitThisMacScalingFilterTests {
    @Test func exactScaleIsNearestAndScaledToFitIsLinear() {
        #expect(VideoPlacement.fit.scalingFilter == .linear)
        #expect(VideoPlacement.exact(pointsPerPixel: 1, backingScale: 2).scalingFilter == .nearest)
        #expect(VideoPlacement.exact(pointsPerPixel: 0.5, backingScale: 2).scalingFilter == .nearest)
    }

    /// The filter follows the mode and the window: Points and Sharp at exact scale are
    /// nearest; Smooth, a stream of another size, or a window too small are linear.
    @Test func theFilterSwitchesWithTheModeAndTheWindow() {
        let scratch = ScratchDefaults()
        let model = FitThisMacModel(defaults: scratch.defaults)
        model.setAreas(fitAreas)
        let roomy = CGSize(width: 1728, height: 1080)
        let points = CGSize(width: 1728, height: 1072)
        let sharp = CGSize(width: 3456, height: 2160)

        #expect(model.placement(videoSize: points, viewSize: roomy).scalingFilter == .nearest)
        #expect(model.placement(videoSize: points, viewSize: CGSize(width: 1200, height: 750)).scalingFilter == .linear)
        #expect(model.placement(videoSize: CGSize(width: 1920, height: 1080), viewSize: roomy).scalingFilter == .linear)

        model.mode = .pixelsSharp
        #expect(model.placement(videoSize: sharp, viewSize: roomy).scalingFilter == .nearest)
        #expect(model.placement(videoSize: points, viewSize: roomy).scalingFilter == .linear)

        model.mode = .pixelsSmooth
        #expect(model.placement(videoSize: CGSize(width: 2704, height: 1680), viewSize: roomy).scalingFilter == .linear)
    }

#if canImport(WebRTC)
    /// On the real video view: the filter lands on its `CAMetalLayer`, which is what scales the
    /// frame to the view, and switches back.
    @Test func theVideoViewsDrawingLayerFollowsTheFilter() async throws {
        try #require(VideoFrameView.isMetalAvailable)
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 800, height: 500),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        let container = TrackingContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        window.contentView = container
        let videoView = VideoFrameView(frame: .zero)
        container.embedVideoViewIfNeeded(videoView)
        container.layoutSubtreeIfNeeded()

        let layer = try #require(TrackingContainerView.drawingLayer(in: videoView))
        #expect(layer is CAMetalLayer)
        #expect(layer.magnificationFilter == .linear)

        container.scalingFilter = .nearest
        #expect(layer.magnificationFilter == .nearest)
        #expect(layer.minificationFilter == .nearest)

        container.scalingFilter = .linear
        #expect(layer.magnificationFilter == .linear)
        #expect(layer.minificationFilter == .linear)
    }
#endif
}
