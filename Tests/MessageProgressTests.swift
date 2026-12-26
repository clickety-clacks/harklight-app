import XCTest
import AttentionDomain

final class MessageProgressTests: XCTestCase {
    private func message(_ member: String, type: String = "fyi") throws -> JSONValue {
        try JSONValue.parse(Data(("{\"message_type\":\"" + type + "\",\"progress\":" + member + "}").utf8))
    }

    func testMarkerIncludesNullAndMalformedButNotRequestsOrOrdinaryFYI() throws {
        XCTAssertEqual(MessageProgress.read(from: try message("null")), .unavailable)
        XCTAssertEqual(MessageProgress.read(from: try message("\"bad\"")), .unavailable)
        XCTAssertEqual(MessageProgress.read(from: try message("null", type: "request")), .unavailable)
        XCTAssertNil(MessageProgress.read(from: try JSONValue.parse(Data(#"{"message_type":"fyi"}"#.utf8))))
    }

    func testLoweredWidthsPreserveOriginalVisitMetadataAndVisiblePhaseLegend() throws {
        let raw = #"""
        {"updated_at":"2026-11-09T10:00:00.000Z","percent":45,"stage":"testing","note":" correction ",
         "segments":[
          {"stage":"spec_writing","width":10,"note":"scope","visit_at":"2026-11-09T09:00:00Z","reported_percent":10,"delta":10},
          {"stage":"coding","width":30,"note":null,"reported_percent":40,"delta":30},
          {"stage":"review","width":0,"note":"review"},
          {"stage":"coding","width":5,"note":"built","reported_percent":60,"delta":20},
          {"stage":"testing","width":0,"note":" correction ","reported_percent":45,"delta":-15}]}
        """#
        let snapshot = try XCTUnwrap(MessageProgress.read(from: message(raw))?.snapshot)
        XCTAssertEqual(snapshot.percent, 45)
        XCTAssertEqual(snapshot.legend, ["spec_writing", "coding"])
        XCTAssertEqual(snapshot.visits.map(\.width), [10, 30, 0, 5, 0])
        XCTAssertEqual(snapshot.visits[3].reportedPercent, 60)
        XCTAssertEqual(snapshot.visits[4].delta, -15)
        XCTAssertEqual(snapshot.visits[4].note, " correction ")
        XCTAssertNil(snapshot.visits[2].reportedPercent)
        XCTAssertNil(snapshot.visits[2].delta)
        XCTAssertNil(snapshot.visits[2].visitAt)
        XCTAssertNotNil(snapshot.visits[0].visitAt)
        XCTAssertNotNil(snapshot.updatedAt)
    }

    func testInvalidBarDoesNotInventHistory() throws {
        for raw in [
            #"{"percent":101,"stage":"coding","segments":[]}"#,
            #"{"percent":20,"stage":"coding","segments":[{"stage":"coding","width":19}]}"#,
            #"{"percent":0,"stage":"coding","segments":[{"stage":"coding","width":-1}]}"#,
            #"{"percent":0,"stage":"coding","segments":[null]}"#
        ] {
            XCTAssertEqual(MessageProgress.read(from: try message(raw.replacingOccurrences(of: "{\"percent\":", with: "{\"updated_at\":\"2026-11-09T10:00:00Z\",\"percent\":"))), .unavailable)
        }
    }

    func testMalformedNotesAndUpdateTimesShowUnavailable() throws {
        let valid = #"{"updated_at":"2026-11-09T10:00:00Z","percent":20,"stage":"coding","note":null,"segments":[{"stage":"coding","width":20,"note":"kept"}]}"#
        XCTAssertNotNil(MessageProgress.read(from: try message(valid))?.snapshot)
        for malformed in [
            valid.replacingOccurrences(of: "\"note\":null", with: "\"note\":42"),
            valid.replacingOccurrences(of: "\"note\":null", with: "\"note\":false"),
            valid.replacingOccurrences(of: "\"note\":\"kept\"", with: "\"note\":{}"),
            valid.replacingOccurrences(of: "\"note\":\"kept\"", with: "\"note\":[]"),
            valid.replacingOccurrences(of: "\"updated_at\":\"2026-11-09T10:00:00Z\",", with: ""),
            valid.replacingOccurrences(of: "2026-11-09T10:00:00Z", with: "not a time")
        ] {
            XCTAssertEqual(MessageProgress.read(from: try message(malformed)), .unavailable)
        }
    }
}
