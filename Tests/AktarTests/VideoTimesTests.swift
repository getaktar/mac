import AVFoundation
import CryptoKit
import XCTest

/// The clock an export writes into a cleaned video.
final class VideoTimesTests: XCTestCase {
    private func temp(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("times-\(UUID().uuidString)-\(name)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func big(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    private func atom(_ type: String, _ content: Data) -> Data { big(UInt32(content.count + 8)) + Data(type.utf8) + content }
    private func header(_ type: String, wide: Bool, _ created: UInt32, _ modified: UInt32) -> Data {
        let pad = wide ? big(0) : Data()
        return atom(type, Data([wide ? 1 : 0, 0, 0, 7]) + pad + big(created) + pad + big(modified) + Data("rest".utf8))
    }

    func testOnlyTheTimesChange() throws {
        func movie(_ a: UInt32, _ b: UInt32) -> Data {
            atom("ftyp", Data("qt  ".utf8)) + atom("mdat", Data(repeating: 9, count: 50)) + atom("moov",
                header("mvhd", wide: false, a, b)
                    + atom("trak", header("tkhd", wide: true, a, b) + atom("mdia", header("mdhd", wide: false, a, b) + atom("minf", Data("mvhd".utf8)))))
        }
        let url = temp("a.mov")
        try movie(5, 6).write(to: url)
        let read = try XCTUnwrap(VideoTimes.read(url))
        XCTAssertEqual(read.created, 5)
        XCTAssertEqual(read.modified, 6)
        XCTAssertTrue(VideoTimes.write((created: 1000, modified: 2000), to: url))
        XCTAssertEqual(try Data(contentsOf: url), movie(1000, 2000))
    }

    func testAFileThatCantBeFollowedStaysAsItIs() throws {
        for data in [Data(), Data("not a movie at all".utf8), atom("moov", header("mvhd", wide: false, 1, 2) + big(400) + Data("trak".utf8))] {
            let url = temp("b.mp4")
            try data.write(to: url)
            XCTAssertFalse(VideoTimes.write((created: 0, modified: 0), to: url))
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
    }

    /// Without this it was never found as already uploaded.
    func testAVideoCleanedTwiceIsTheSameFile() async throws {
        let url = temp("clip.mov")
        try await makeClip(at: url)
        for policy in [ImageMetadataPolicy.removeLocation, .removeAll] {
            var hashes: [SHA256.Digest] = []
            for round in 0..<2 {
                if round > 0 { try await Task.sleep(for: .milliseconds(1100)) }
                let made = try await VideoMetadataStripper.strippedCopy(of: url, policy: policy)
                let copy = try XCTUnwrap(made)
                defer { ImageMetadataStripper.removeCopy(copy) }
                hashes.append(SHA256.hash(data: try Data(contentsOf: copy)))
                let asset = AVURLAsset(url: copy)
                let isPlayable = try await asset.load(.isPlayable)
                XCTAssertTrue(isPlayable)
            }
            XCTAssertEqual(hashes[0], hashes[1], "\(policy)")
        }
    }

    /// Five frames, with where they were recorded.
    private func makeClip(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let place = AVMutableMetadataItem()
        place.identifier = .quickTimeMetadataLocationISO6709
        place.value = "+41.0082+028.9784/" as NSString
        place.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [place]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<5 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(adaptor.append(try XCTUnwrap(buffer), withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }
}
