import Foundation

/// One answer of a Jev SystemOne response: a choice with its confidence, or a Noul probability.
enum JevAnswer: Equatable, Decodable {
    case choice(String, confidence: Double)
    case noul(Double)

    private enum Key: String, CodingKey { case type, choice, confidence, noul }

    var noul: Double? {
        guard case .noul(let probability) = self else { return nil }
        return probability
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        // A choice answer can also carry a numeric noul; its type says it is the choice (as PaneRoute.cs reads it).
        if try fields.decodeIfPresent(String.self, forKey: .type) == "choice" {
            self = .choice(try fields.decode(String.self, forKey: .choice),
                           confidence: try fields.decode(Double.self, forKey: .confidence))
        } else {
            self = .noul(try fields.decode(Double.self, forKey: .noul))
        }
    }
}

/// The typed entry for a Jev response body: answers by question id. Each id is read on its own, so an answer that is
/// neither a choice nor a Noul probability drops only its id; a body that is not JSON with an answers object carries none.
/// Callers treat a missing answer as no answer: the pane and body picks log it, the triage read fails.
/// strict (triage): one unreadable answer, even under an id nobody asked, drops every answer, as triage read the whole
/// reply before #109; otherwise the answers left after the drop could still send on their own.
/// Same shape as tests/parity/fixtures/jev_contract.json.
func parseJevAnswers(_ data: Data, strict: Bool = false) -> [String: JevAnswer] {
    struct Readable: Decodable {
        let answer: JevAnswer?
        init(from decoder: Decoder) { answer = try? JevAnswer(from: decoder) }
    }
    struct Response: Decodable { let answers: [String: Readable] }
    guard let answers = (try? JSONDecoder().decode(Response.self, from: data))?.answers else { return [:] }
    let readable = answers.compactMapValues(\.answer)
    return strict && readable.count != answers.count ? [:] : readable
}
