import CoreGraphics
import XCTest
@testable import Turnip

final class SpinachExportGeometryTests: XCTestCase {
    func testOutputSizeCapsLongEdgeAt1920AndStaysEven() {
        let portrait4K = SpinachExportGeometry.outputSize(
            forReferenceDisplaySize: CGSize(width: 2160, height: 3840)
        )
        XCTAssertEqual(portrait4K, CGSize(width: 1080, height: 1920))

        let landscape4K = SpinachExportGeometry.outputSize(
            forReferenceDisplaySize: CGSize(width: 3840, height: 2160)
        )
        XCTAssertEqual(landscape4K, CGSize(width: 1920, height: 1080))
    }

    func testOutputSizeDoesNotUpscaleSmallerSources() {
        let portraitHD = SpinachExportGeometry.outputSize(
            forReferenceDisplaySize: CGSize(width: 720, height: 1280)
        )
        XCTAssertEqual(portraitHD, CGSize(width: 720, height: 1280))
    }

    func testOutputSizeFallsBackOnDegenerateInput() {
        let fallback = SpinachExportGeometry.outputSize(forReferenceDisplaySize: .zero)
        XCTAssertEqual(fallback, SpinachExportGeometry.fallbackSize)
    }

    func testAspectFitTransformLetterboxesLandscapeIntoPortraitCanvas() {
        let canvas = CGSize(width: 1080, height: 1920)
        let transform = SpinachExportGeometry.aspectFitTransform(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: .identity,
            outputSize: canvas
        )
        let fitted = CGRect(origin: .zero, size: CGSize(width: 1920, height: 1080)).applying(transform)
        XCTAssertEqual(fitted.width, 1080, accuracy: 0.5)
        XCTAssertEqual(fitted.height, 607.5, accuracy: 0.5)
        XCTAssertEqual(fitted.minX, 0, accuracy: 0.5)
        XCTAssertEqual(fitted.midY, canvas.height / 2, accuracy: 0.5)
    }

    func testAspectFitTransformUprightsRotatedPortraitTrack() {
        // Portrait iPhone video: 1920x1080 encoded with 90° clockwise rotation.
        let rotate90 = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let canvas = CGSize(width: 1080, height: 1920)
        let transform = SpinachExportGeometry.aspectFitTransform(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: rotate90,
            outputSize: canvas
        )
        let fitted = CGRect(origin: .zero, size: CGSize(width: 1920, height: 1080)).applying(transform)
        XCTAssertEqual(fitted.minX, 0, accuracy: 0.5)
        XCTAssertEqual(fitted.minY, 0, accuracy: 0.5)
        XCTAssertEqual(fitted.width, 1080, accuracy: 0.5)
        XCTAssertEqual(fitted.height, 1920, accuracy: 0.5)
    }
}
