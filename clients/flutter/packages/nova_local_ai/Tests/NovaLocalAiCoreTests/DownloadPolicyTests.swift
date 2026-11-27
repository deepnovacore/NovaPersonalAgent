import Foundation
import XCTest
@testable import NovaLocalAiCore

final class DownloadPolicyTests: XCTestCase {
    private let url = "https://a.example/m.onnx"

    func testJobsStoredBeforeThePolicyMayUseExpensiveNetworks() throws {
        let legacy = #"{"key":"k","url":"https://a.example/m.onnx","partPath":"/tmp/m.part","expectedBytes":42}"#
        XCTAssertEqual(DownloadJob.decode(legacy)?.allowsExpensive, true)
        let waiting = DownloadJob(key: "k", url: url, partPath: "/tmp/m.part", expectedBytes: 42, allowsExpensive: false)
        XCTAssertEqual(DownloadJob.decode(waiting.encoded), waiting)
        XCTAssertTrue(waiting.isSameDownload(as: DownloadJob(key: "k", url: url, partPath: "/tmp/m.part", expectedBytes: 42)))
    }

    func testFreshRequestsCarryThePolicy() {
        XCTAssertEqual(DownloadJob(key: "k", url: url, partPath: "/p", expectedBytes: 1, allowsExpensive: false).request?.allowsExpensiveNetworkAccess, false)
        XCTAssertEqual(DownloadJob(key: "k", url: url, partPath: "/p", expectedBytes: 1).request?.allowsExpensiveNetworkAccess, true)
    }

    private func archived(_ request: URLRequest) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: request as NSURLRequest, requiringSecureCoding: true)
    }

    private func policies(in data: Data, keyed: Bool) throws -> [Bool] {
        let dictionary: [String: Any]
        if keyed {
            let unarchiver = try NSKeyedUnarchiver(forReadingFrom: data)
            unarchiver.requiresSecureCoding = false
            dictionary = try XCTUnwrap(unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? [String: Any])
        } else {
            dictionary = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        XCTAssertEqual(dictionary["NSURLSessionResumeBytesReceived"] as? Int, 7)
        return try ["NSURLSessionResumeCurrentRequest", "NSURLSessionResumeOriginalRequest"].map { key in
            let blob = try XCTUnwrap(dictionary[key] as? Data)
            return try XCTUnwrap(NSKeyedUnarchiver.unarchivedObject(ofClass: NSURLRequest.self, from: blob)).allowsExpensiveNetworkAccess
        }
    }

    func testResumeDataTakesTheNewPolicyInBothFormats() throws {
        let request = URLRequest(url: URL(string: url)!)
        let entries: [String: Any] = [
            "NSURLSessionResumeCurrentRequest": try archived(request),
            "NSURLSessionResumeOriginalRequest": try archived(request),
            "NSURLSessionResumeBytesReceived": 7,
        ]
        let plain = try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0)
        let keyed = try NSKeyedArchiver.archivedData(withRootObject: entries as NSDictionary, requiringSecureCoding: false)
        for (data, isKeyed) in [(plain, false), (keyed, true)] {
            let waiting = try XCTUnwrap(ResumeDataPolicy.applying(allowsExpensive: false, to: data))
            XCTAssertEqual(try policies(in: waiting, keyed: isKeyed), [false, false])
            let allowed = try XCTUnwrap(ResumeDataPolicy.applying(allowsExpensive: true, to: waiting))
            XCTAssertEqual(try policies(in: allowed, keyed: isKeyed), [true, true])
        }
    }

    func testUnknownResumeDataIsLeftAlone() {
        XCTAssertNil(ResumeDataPolicy.applying(allowsExpensive: false, to: Data("not a plist".utf8)))
        let empty = try! PropertyListSerialization.data(fromPropertyList: ["x": 1], format: .binary, options: 0)
        XCTAssertNil(ResumeDataPolicy.applying(allowsExpensive: false, to: empty))
    }

    func testResumeUnderTheOtherPolicyIsRewrittenOrStartsOver() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("nova-policy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let part = work.appendingPathComponent("m.part").path
        let sidecars = DownloadSidecars(partPath: part)
        let waiting = DownloadJob(key: "k", url: url, partPath: part, expectedBytes: 42, allowsExpensive: false)
        let cellular = DownloadJob(key: "k", url: url, partPath: part, expectedBytes: 42, allowsExpensive: true)
        let opaque = Data("opaque".utf8)

        // Same policy: the data as it is, whatever its format.
        sidecars.save(ResumeRecord(url: url, expectedBytes: 42, receivedBytes: 7, data: opaque, allowsExpensive: false))
        XCTAssertEqual(sidecars.resumeData(for: waiting), opaque)
        // Records from before policies were all allowed expensive networks.
        sidecars.save(ResumeRecord(url: url, expectedBytes: 42, receivedBytes: 7, data: opaque))
        XCTAssertEqual(sidecars.resumeData(for: cellular), opaque)
        // The other policy and data that cannot be rewritten: start over, never resume under the old policy.
        XCTAssertNil(sidecars.resumeData(for: waiting))

        let request = URLRequest(url: URL(string: url)!)
        let entries: [String: Any] = ["NSURLSessionResumeCurrentRequest": try archived(request),
                                      "NSURLSessionResumeOriginalRequest": try archived(request),
                                      "NSURLSessionResumeBytesReceived": 7]
        let plain = try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0)
        sidecars.save(ResumeRecord(url: url, expectedBytes: 42, receivedBytes: 7, data: plain, allowsExpensive: true))
        XCTAssertEqual(try policies(in: XCTUnwrap(sidecars.resumeData(for: waiting)), keyed: false), [false, false])
    }
}
