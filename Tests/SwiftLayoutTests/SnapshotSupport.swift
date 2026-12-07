import Foundation
import XCTest

#if os(macOS)
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#endif

/// Helpers for checked-in, reviewable snapshots.
///
/// Snapshots live in `Tests/Snapshots/` rather than inside the test target so
/// SwiftPM does not need a resource bundle for them. Run the test suite with
/// `UPDATE_SNAPSHOTS=1` to deliberately rewrite a snapshot after reviewing a
/// change.
enum SnapshotStore {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Snapshots", isDirectory: true)

    static var isUpdating: Bool {
        ProcessInfo.processInfo.environment["UPDATE_SNAPSHOTS"] == "1"
    }

    static func url(named name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    static func read(_ name: String) throws -> Data {
        try Data(contentsOf: url(named: name))
    }

    static func write(_ data: Data, named name: String) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try data.write(to: url(named: name), options: .atomic)
    }

    static func encodeJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(value)
            return String(decoding: data, as: UTF8.self) + "\n"
        } catch {
            fatalError("failed to encode snapshot JSON: \(error)")
        }
    }

    static func rounded(_ value: Double) -> Double {
        let rounded = (value * 1_000).rounded() / 1_000
        return rounded == 0 ? 0 : rounded
    }

    static func rounded(_ value: CGFloat) -> Double {
        rounded(Double(value))
    }

    static func rounded(_ value: Float) -> Double {
        rounded(Double(value))
    }

    #if os(macOS)
    @available(macOS 13.0, *)
    @MainActor
    static func render<V: View>(_ view: V, size: CGSize) -> CGImage? {
        let renderer = ImageRenderer(
            content: view.frame(width: size.width, height: size.height)
        )
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        renderer.scale = 1
        renderer.isOpaque = true
        return renderer.cgImage
    }

    static func pngData(for image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func image(fromPNG data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Decodes an image into 8-bit sRGB RGBA so comparisons are independent of
    /// the producer's bitmap layout.
    static func rgbaBytes(for image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let succeeded = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return succeeded ? bytes : nil
    }
    #endif
}

extension XCTestCase {
    /// Compares a stable text artifact with its checked-in snapshot.
    func assertTextSnapshot(
        _ actual: String,
        named name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let actualData = Data(actual.utf8)

        if SnapshotStore.isUpdating {
            do {
                try SnapshotStore.write(actualData, named: name)
                return
            } catch {
                return XCTFail(
                    "failed to write snapshot \(name): \(error)",
                    file: file,
                    line: line
                )
            }
        }

        let expectedData: Data
        do {
            expectedData = try SnapshotStore.read(name)
        } catch {
            return XCTFail(
                "missing snapshot \(name) at \(SnapshotStore.url(named: name).path); " +
                "run with UPDATE_SNAPSHOTS=1 to create it",
                file: file,
                line: line
            )
        }

        let expected = String(decoding: expectedData, as: UTF8.self)
        guard expected != actual else { return }

        let expectedAttachment = XCTAttachment(data: expectedData)
        expectedAttachment.name = "\(name)-expected"
        expectedAttachment.lifetime = .keepAlways
        add(expectedAttachment)

        let actualAttachment = XCTAttachment(data: actualData)
        actualAttachment.name = "\(name)-actual"
        actualAttachment.lifetime = .keepAlways
        add(actualAttachment)

        XCTFail(
            "snapshot mismatch for \(name) at \(SnapshotStore.url(named: name).path)\n" +
            firstDifference(expected: expected, actual: actual),
            file: file,
            line: line
        )
    }

    #if os(macOS)
    /// Compares a rendered image with its checked-in PNG.
    ///
    /// A small per-channel tolerance absorbs rasterizer differences between
    /// architectures and OS updates; structural changes still exceed the
    /// mismatched-pixel budget by a wide margin.
    @available(macOS 13.0, *)
    @MainActor
    func assertImageSnapshot(
        _ actual: CGImage,
        named name: String,
        channelTolerance: Int = 8,
        maxMismatchedPixelFraction: Double = 0.01,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let actualPNG = SnapshotStore.pngData(for: actual) else {
            return XCTFail("failed to encode rendered image \(name)", file: file, line: line)
        }

        if SnapshotStore.isUpdating {
            do {
                try SnapshotStore.write(actualPNG, named: name)
                return
            } catch {
                return XCTFail(
                    "failed to write image snapshot \(name): \(error)",
                    file: file,
                    line: line
                )
            }
        }

        let expectedData: Data
        do {
            expectedData = try SnapshotStore.read(name)
        } catch {
            return XCTFail(
                "missing image snapshot \(name) at \(SnapshotStore.url(named: name).path); " +
                "run with UPDATE_SNAPSHOTS=1 to create it",
                file: file,
                line: line
            )
        }

        guard
            let expected = SnapshotStore.image(fromPNG: expectedData),
            let expectedBytes = SnapshotStore.rgbaBytes(for: expected),
            let actualBytes = SnapshotStore.rgbaBytes(for: actual)
        else {
            return XCTFail("failed to decode image snapshot \(name)", file: file, line: line)
        }

        guard expected.width == actual.width, expected.height == actual.height else {
            return XCTFail(
                "image snapshot \(name) size changed from " +
                "\(expected.width)x\(expected.height) to \(actual.width)x\(actual.height)",
                file: file,
                line: line
            )
        }

        var mismatchedPixels = 0
        for index in stride(from: 0, to: expectedBytes.count, by: 4) {
            let delta = max(
                abs(Int(expectedBytes[index]) - Int(actualBytes[index])),
                abs(Int(expectedBytes[index + 1]) - Int(actualBytes[index + 1])),
                abs(Int(expectedBytes[index + 2]) - Int(actualBytes[index + 2])),
                abs(Int(expectedBytes[index + 3]) - Int(actualBytes[index + 3]))
            )
            if delta > channelTolerance {
                mismatchedPixels += 1
            }
        }

        let totalPixels = actual.width * actual.height
        let fraction = totalPixels == 0
            ? 0
            : Double(mismatchedPixels) / Double(totalPixels)

        guard fraction > maxMismatchedPixelFraction else { return }

        let expectedAttachment = XCTAttachment(data: expectedData)
        expectedAttachment.name = "\(name)-expected"
        expectedAttachment.lifetime = .keepAlways
        add(expectedAttachment)

        let actualAttachment = XCTAttachment(data: actualPNG)
        actualAttachment.name = "\(name)-actual"
        actualAttachment.lifetime = .keepAlways
        add(actualAttachment)

        XCTFail(
            "image snapshot mismatch for \(name): \(mismatchedPixels)/\(totalPixels) " +
            "pixels (\(String(format: "%.2f%%", fraction * 100))) differ by more than " +
            "\(channelTolerance) channels (allowed " +
            "\(String(format: "%.2f%%", maxMismatchedPixelFraction * 100)))",
            file: file,
            line: line
        )
    }
    #endif

    private func firstDifference(expected: String, actual: String) -> String {
        let expectedLines = expected.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        let actualLines = actual.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        let count = max(expectedLines.count, actualLines.count)
        var differences: [String] = []

        for index in 0..<count {
            let expectedLine = index < expectedLines.count ? expectedLines[index] : "<missing>"
            let actualLine = index < actualLines.count ? actualLines[index] : "<missing>"
            guard expectedLine != actualLine else { continue }
            differences.append("line \(index + 1): expected \(expectedLine), actual \(actualLine)")
            if differences.count == 5 { break }
        }

        return differences.joined(separator: "\n")
    }
}
