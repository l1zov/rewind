@testable import Rewind
import XCTest

final class CaptureResolutionTests: XCTestCase {
	func testAlignedSizeRoundsDownToEvenDimensions() {
		let resolution = CaptureResolution(id: "test", label: "Test", width: 1919, height: 1079, isNative: false)
		let aligned = resolution.alignedSize
		XCTAssertEqual(Int(aligned.width), 1918)
		XCTAssertEqual(Int(aligned.height), 1078)
	}

	func testAlignedSizeMinimum2() {
		let resolution = CaptureResolution(id: "tiny", label: "Tiny", width: 1, height: 2, isNative: false)
		let aligned = resolution.alignedSize
		XCTAssertEqual(Int(aligned.width), 2)
		XCTAssertEqual(Int(aligned.height), 2)
	}

	func testNativeFactorySetsFields() {
		let resolution = CaptureResolution.native(width: 2560, height: 1440)
		XCTAssertEqual(resolution.id, "native")
		XCTAssertTrue(resolution.isNative)
		XCTAssertEqual(resolution.width, 2560)
		XCTAssertEqual(resolution.height, 1440)
	}

	func testNotchCropRemovesTopInset() {
		let rect = NotchCrop.sourceRect(contentSize: CGSize(width: 1512, height: 982), topInset: 38)
		XCTAssertEqual(rect, CGRect(x: 0, y: 38, width: 1512, height: 944))
	}

	func testNotchCropIgnoresZeroNegativeAndNonFiniteInset() {
		let size = CGSize(width: 1512, height: 982)
		XCTAssertNil(NotchCrop.sourceRect(contentSize: size, topInset: 0))
		XCTAssertNil(NotchCrop.sourceRect(contentSize: size, topInset: -4))
		XCTAssertNil(NotchCrop.sourceRect(contentSize: size, topInset: .nan))
	}

	func testNotchCropIgnoresInsetAtOrAboveHeight() {
		let size = CGSize(width: 1512, height: 982)
		XCTAssertNil(NotchCrop.sourceRect(contentSize: size, topInset: 982))
		XCTAssertNil(NotchCrop.sourceRect(contentSize: size, topInset: 1000))
	}
}
