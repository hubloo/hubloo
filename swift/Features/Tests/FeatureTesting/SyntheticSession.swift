import CoreGraphics
import Foundation
import ImageIO
import Kit
import UniformTypeIdentifiers

/// SyntheticSession is a long conversation made up for the performance tests: turns of the user and
/// the agent mixing Markdown, fenced code, tool chips, file edits with their diffs, sub-agents with
/// their own items, and plans. The same seed always gives the same items, so two measurements
/// compare.
public struct SyntheticSession: Sendable {
    /// The session the items belong to.
    public let session: Hubloo_V1_Session
    /// The items, by position.
    public let items: [Hubloo_V1_Item]

    /// A session of at least itemCount items made from seed, ending on a long answer of the agent
    /// when asked: headings, lists, a table and code. With imageEvery, one message of the user in
    /// imageEvery carries the previews of one to three images, as a screenshot pasted does.
    public init(
        id: String = "ses_perf", itemCount: Int = 2_000, endsWithLongAnswer: Bool = false, imageEvery: Int = 0,
        seed: UInt64 = 42
    ) {
        var maker = ItemMaker(sessionID: id, random: SeededRandom(seed: seed), imageEvery: imageEvery)
        while maker.items.count < itemCount {
            maker.addTurn()
        }
        if endsWithLongAnswer { maker.addLongAnswer() }
        items = maker.items
        session = .with {
            $0.id = id
            $0.title = "Session de mesure"
            $0.state = .waiting
        }
    }

    /// The session while its agent works, writing a text into the item streamingItemID, appended
    /// after the other items.
    public func streaming(into streamingItemID: String) -> (session: Hubloo_V1_Session, items: [Hubloo_V1_Item]) {
        var working = session
        working.state = .working
        let item = Hubloo_V1_Item.with {
            $0.id = streamingItemID
            $0.sessionID = session.id
            $0.position = Int64(items.count + 1)
            $0.agentText = .with { $0.text = "" }
        }
        return (working, items + [item])
    }

    /// The snapshot of a store holding the session and all the items of its own agent, those its
    /// chat pages, on machine.
    public func snapshot(machine: String, items: [Hubloo_V1_Item]? = nil, session: Hubloo_V1_Session? = nil)
        -> StoreSnapshot
    {
        let shown = session ?? self.session
        let own = (items ?? self.items).filter { $0.agentID.isEmpty }
        return StoreSnapshot(machines: [
            machine: .init(sessions: [shown], items: [shown.id: own], itemScopes: [shown.id: .main])
        ])
    }
}

/// LiveTextScript is the text an agent writes in one answer, cut into the deltas the service sends,
/// at the pace of a model: prose, a list, a table, then a long block of code.
public struct LiveTextScript: Sendable {
    /// A piece of text and when it arrives, from the start of the answer.
    public struct Delta: Sendable {
        public let text: String
        public let offset: Int
        public let time: Duration
    }

    /// The deltas, in order.
    public let deltas: [Delta]

    /// The whole text.
    public var text: String { deltas.map(\.text).joined() }

    /// An answer of about tokenCount tokens, sent at tokensPerSecond, a few tokens a delta, of which
    /// codeLines lines of code.
    public init(tokenCount: Int = 1_200, tokensPerSecond: Double = 80, codeLines: Int = 120, seed: UInt64 = 7) {
        var random = SeededRandom(seed: seed)
        var answer = SyntheticText.paragraph(&random, sentences: 4) + "\n\n"
        for _ in 0..<5 {
            answer += "- " + SyntheticText.sentence(&random) + "\n"
        }
        answer += "\n| Étape | Durée |\n| --- | --- |\n"
        for index in 0..<6 {
            answer += "| " + SyntheticText.sentence(&random) + " | \(index + 1) s |\n"
        }
        answer += "\n" + SyntheticText.paragraph(&random, sentences: 3) + "\n\n```swift\n"
        answer += SyntheticText.code(&random, lines: codeLines) + "\n```\n\n"
        while answer.utf8.count < tokenCount * SyntheticText.bytesPerToken {
            answer += SyntheticText.paragraph(&random, sentences: 3) + "\n\n"
        }
        var deltas: [Delta] = []
        var rest = Substring(answer)
        var offset = 0
        var tokens = 0
        while !rest.isEmpty {
            let size = SyntheticText.bytesPerToken * Int(random.next(in: 1...3))
            let piece = String(rest.prefix(size))
            rest = rest.dropFirst(piece.count)
            tokens += piece.utf8.count / SyntheticText.bytesPerToken
            deltas.append(Delta(text: piece, offset: offset, time: .seconds(Double(tokens) / tokensPerSecond)))
            offset += piece.utf8.count
        }
        self.deltas = deltas
    }
}

/// SeededRandom is a SplitMix64 generator: the same seed gives the same numbers on every machine.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    /// A number in range.
    public mutating func next(in range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }
}

/// The text of the synthetic conversation, written from a small vocabulary.
enum SyntheticText {
    static let bytesPerToken = 4

    private static let words = [
        "le", "middleware", "valide", "chaque", "requête", "avant", "la", "route", "token", "session", "cache",
        "renvoie", "une", "erreur", "quand", "le", "serveur", "ferme", "connexion", "tests", "passent", "fichier",
        "fonction", "retourne", "liste", "des", "éléments", "triés", "par", "position", "et", "garde", "état",
    ]
    private static let inline = ["`requireAuth`", "**toutes**", "`Store`", "_lent_", "`items`", "**deux fois**"]
    private static let keywords = ["let", "var", "func", "return", "if", "guard", "for", "struct", "case"]

    static func sentence(_ random: inout SeededRandom) -> String {
        let count = random.next(in: 6...16)
        var parts: [String] = []
        for index in 0..<count {
            if index > 1, random.next(in: 0...9) == 0 {
                parts.append(inline[random.next(in: 0...(inline.count - 1))])
            } else {
                parts.append(words[random.next(in: 0...(words.count - 1))])
            }
        }
        return parts.joined(separator: " ").capitalizedFirst + "."
    }

    static func paragraph(_ random: inout SeededRandom, sentences: Int) -> String {
        (0..<sentences).map { _ in sentence(&random) }.joined(separator: " ")
    }

    static func code(_ random: inout SeededRandom, lines: Int) -> String {
        (0..<lines).map { index in
            let keyword = keywords[random.next(in: 0...(keywords.count - 1))]
            let indent = String(repeating: "    ", count: random.next(in: 0...2))
            return "\(indent)\(keyword) value\(index) = compute(\"item\", \(random.next(in: 0...999))) // step"
        }.joined(separator: "\n")
    }

    /// A long answer of the agent, as a model writes one to sum up a piece of work.
    static func longAnswer(_ random: inout SeededRandom) -> String {
        var answer = "## Résumé\n\n" + paragraph(&random, sentences: 5) + "\n\n"
        answer += "### Ce qui change\n\n"
        for _ in 0..<6 {
            answer += "- " + sentence(&random) + "\n"
        }
        answer += "\n| Fichier | Lignes | État |\n| --- | --- | --- |\n"
        for index in 0..<10 {
            answer +=
                "| `src/module\(index).swift` | +\(random.next(in: 1...90)) −\(random.next(in: 0...40)) | modifié |\n"
        }
        answer += "\n" + paragraph(&random, sentences: 4) + "\n\n```swift\n" + code(&random, lines: 40) + "\n```\n\n"
        answer += "### Étapes suivantes\n\n"
        for index in 1...5 {
            answer += "\(index). " + sentence(&random) + "\n"
        }
        return answer + "\n" + paragraph(&random, sentences: 6)
    }

    static func diff(_ random: inout SeededRandom, path: String, lines: Int) -> String {
        var diff = "--- a/\(path)\n+++ b/\(path)\n@@ -1,\(lines) +1,\(lines) @@\n"
        for index in 0..<lines {
            let mark = ["+", "-", " ", " "][random.next(in: 0...3)]
            diff += "\(mark)    let value\(index) = compute(\(random.next(in: 0...999)))\n"
        }
        return diff
    }
}

extension String {
    fileprivate var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}

/// ItemMaker adds the items of the turns of a synthetic conversation.
private struct ItemMaker {
    let sessionID: String
    var random: SeededRandom
    /// One message of the user in imageEvery carries images; none when 0.
    let imageEvery: Int
    var items: [Hubloo_V1_Item] = []
    private var turn = 0

    init(sessionID: String, random: SeededRandom, imageEvery: Int = 0) {
        self.sessionID = sessionID
        self.random = random
        self.imageEvery = imageEvery
    }

    /// One turn: the user asks, the agent answers in text, runs tools, edits files, sometimes starts
    /// sub-agents or proposes a plan, and sums up.
    mutating func addTurn() {
        turn += 1
        let question = SyntheticText.sentence(&random)
        let previews = imageEvery > 0 && turn % imageEvery == 0 ? SyntheticImages.previews(count: turn % 3 + 1) : []
        add {
            $0.userMessage = .with {
                $0.text = question
                $0.images = previews
            }
        }
        if turn % 25 == 0 {
            let steps = (1...5).map { "\($0). " + SyntheticText.sentence(&random) }.joined(separator: "\n")
            add { $0.plan = .with { $0.text = steps } }
        }
        addText(withCode: random.next(in: 0...2) == 0)
        for _ in 0..<random.next(in: 1...5) {
            addTool()
        }
        if random.next(in: 0...1) == 0 { addEdit() }
        if turn % 6 == 0 { addAgents() }
        addText(withCode: false)
        let tokens = Int64(random.next(in: 100...4_000))
        add { $0.turnEnded = .with { $0.outputTokens = tokens } }
    }

    /// A long answer of the agent, ending the conversation.
    mutating func addLongAnswer() {
        let question = SyntheticText.sentence(&random)
        add { $0.userMessage = .with { $0.text = question } }
        let answer = SyntheticText.longAnswer(&random)
        add { $0.agentText = .with { $0.text = answer } }
    }

    private mutating func addText(withCode: Bool, agentID: String = "") {
        var text = SyntheticText.paragraph(&random, sentences: random.next(in: 1...5))
        if random.next(in: 0...2) == 0 {
            text += "\n\n" + (0..<3).map { _ in "- " + SyntheticText.sentence(&random) }.joined(separator: "\n")
        }
        if withCode {
            text += "\n\n```swift\n" + SyntheticText.code(&random, lines: random.next(in: 4...60)) + "\n```"
        }
        add(agentID: agentID) { $0.agentText = .with { $0.text = text } }
    }

    private mutating func addTool(agentID: String = "") {
        let index = items.count
        let call: Hubloo_V1_ToolCall
        switch random.next(in: 0...3) {
        case 0:
            call = .with {
                $0.name = "Read"
                $0.inputJson = #"{"file_path":"/src/module\#(index).swift"}"#
                $0.output = SyntheticText.code(&random, lines: 20)
            }
        case 1:
            call = .with {
                $0.name = "Grep"
                $0.inputJson = #"{"pattern":"compute","path":"/src"}"#
                $0.output = (0..<8).map { "/src/module\($0).swift:\($0 * 7)" }.joined(separator: "\n")
            }
        case 2:
            call = .with {
                $0.name = "Bash"
                $0.inputJson = #"{"command":"make test"}"#
                $0.output = (0..<40).map { "ok  \tpackage\($0)\t0.\($0)s" }.joined(separator: "\n")
            }
        default:
            call = .with {
                $0.name = "WebSearch"
                $0.inputJson = #"{"query":"swiftui lazy list performance"}"#
            }
        }
        add(agentID: agentID) {
            var finished = call
            finished.toolUseID = "toolu_\(index)"
            finished.status = .succeeded
            $0.toolCall = finished
        }
    }

    private mutating func addEdit() {
        let path = "/src/feature\(items.count).swift"
        let lines = random.next(in: 6...90)
        let diff = SyntheticText.diff(&random, path: path, lines: lines)
        let id = "toolu_\(items.count)"
        add {
            $0.toolCall = .with {
                $0.toolUseID = id
                $0.name = "Edit"
                $0.inputJson = #"{"file_path":"\#(path)"}"#
                $0.filePath = path
                $0.status = .succeeded
                $0.diff = diff
                $0.linesAdded = Int32(lines / 2)
                $0.linesRemoved = Int32(lines / 4)
            }
        }
    }

    private mutating func addAgents() {
        var started: [String] = []
        for kind in ["Explore", "general-purpose"].prefix(random.next(in: 1...2)) {
            let id = "toolu_agent_\(items.count)"
            started.append(id)
            add {
                $0.toolCall = .with {
                    $0.toolUseID = id
                    $0.name = "Agent"
                    $0.inputJson = #"{"subagent_type":"\#(kind)","description":"Explorer le module"}"#
                    $0.status = .succeeded
                }
            }
        }
        for agentID in started {
            addText(withCode: false, agentID: agentID)
            addTool(agentID: agentID)
            addTool(agentID: agentID)
            addText(withCode: false, agentID: agentID)
        }
    }

    private mutating func add(agentID: String = "", _ fill: (inout Hubloo_V1_Item) -> Void) {
        var item = Hubloo_V1_Item()
        item.id = "itm_\(items.count)"
        item.sessionID = sessionID
        item.position = Int64(items.count + 1)
        item.agentID = agentID
        fill(&item)
        items.append(item)
    }
}

/// SyntheticImages are the previews of the images of the synthetic messages: JPEGs as the service
/// keeps them, a screenshot, a photo and a tall capture, made once.
public enum SyntheticImages {
    private static let sizes = [(width: 384, height: 240), (width: 384, height: 288), (width: 216, height: 384)]

    private static let all: [Hubloo_V1_ImagePreview] = sizes.indices.map { index in
        var preview = Hubloo_V1_ImagePreview()
        preview.mediaType = "image/jpeg"
        preview.data = jpeg(
            width: sizes[index].width, height: sizes[index].height, shade: CGFloat(index + 1) / 4)
        preview.width = Int32(sizes[index].width * 4)
        preview.height = Int32(sizes[index].height * 4)
        return preview
    }

    /// The previews of count images.
    static func previews(count: Int) -> [Hubloo_V1_ImagePreview] {
        Array(all.prefix(count))
    }

    /// A JPEG of width by height pixels, a gradient from black to the gray shade; no bytes when it
    /// cannot be drawn.
    public static func jpeg(width: Int, height: Int, shade: CGFloat = 0.5) -> Data {
        let data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.none.rawValue),
            let gradient = CGGradient(
                colorSpace: space, colorComponents: [0, 1, shade, 1], locations: nil, count: 2),
            let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return Data() }
        context.drawLinearGradient(
            gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        guard let image = context.makeImage() else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}
