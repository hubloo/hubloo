#if os(macOS)
    import AppKit
    import Foundation

    /// SummaryCardContent is what the card of a completed session shows: what was done, in the
    /// words of the agent, the changes of the worksite the service counted, and what the agent
    /// added, the tests it ran, its pull request, images of the result and what is left for the user.
    public struct SummaryCardContent: Sendable, Hashable {
        /// Changes counts how the worksite differs from the default branch of its origin: the files
        /// that differ, the lines added and removed, and whether more files differ than were counted,
        /// the counts then the least they are.
        public struct Changes: Sendable, Hashable {
            public var files, added, removed: Int
            public var isTruncated: Bool

            public init(files: Int, added: Int, removed: Int, isTruncated: Bool = false) {
                self.files = files
                self.added = added
                self.removed = removed
                self.isTruncated = isTruncated
            }
        }

        /// Tests counts the tests the agent ran.
        public struct Tests: Sendable, Hashable {
            public var passed, failed, skipped: Int

            public init(passed: Int, failed: Int = 0, skipped: Int = 0) {
                self.passed = passed
                self.failed = failed
                self.skipped = skipped
            }
        }

        /// Link is the pull request of the work: its number or its address, and the address a
        /// click opens.
        public struct Link: Sendable, Hashable {
            /// The text the link shows, as "#431", and the address a click opens when a link of the
            /// agent may open it, the label otherwise shown as plain text.
            public var label: String
            public var url: URL

            public init(label: String, url: URL) {
                self.label = label
                self.url = url
            }
        }

        /// Image is an image of the result, which the card shows as a thumbnail.
        public struct Image: Sendable, Hashable {
            /// The image, nil until it is fetched or when it cannot be, and its width over its height
            /// as the service measured the file, so the thumbnail keeps its size before it comes.
            public var image: RowImage?
            public var aspect: CGFloat?
            /// Whether the image will not come, which the thumbnail then says.
            public var isMissing: Bool
            /// What the image shows, in a few words; nil for nothing.
            public var caption: String?

            public init(
                image: RowImage? = nil, aspect: CGFloat? = nil, isMissing: Bool = false, caption: String? = nil
            ) {
                self.image = image
                self.aspect = aspect
                self.isMissing = isMissing
                self.caption = caption
            }

            public static func == (lhs: Image, rhs: Image) -> Bool {
                lhs.image === rhs.image && lhs.aspect == rhs.aspect && lhs.isMissing == rhs.isMissing
                    && lhs.caption == rhs.caption
            }

            public func hash(into hasher: inout Hasher) {
                hasher.combine(image.map(ObjectIdentifier.init))
                hasher.combine(aspect)
                hasher.combine(isMissing)
                hasher.combine(caption)
            }
        }

        /// What was done, in a sentence.
        public var summary: String
        /// The changes of the worksite; nil when the service counted none.
        public var changes: Changes?
        /// The tests the agent ran; nil when it gave none.
        public var tests: Tests?
        /// The pull request of the work; nil for none.
        public var pullRequest: Link?
        /// The images of the result, in their order.
        public var images: [Image]
        /// What is left for the user to do, in its order.
        public var followUps: [String]

        public init(
            summary: String, changes: Changes? = nil, tests: Tests? = nil, pullRequest: Link? = nil,
            images: [Image] = [], followUps: [String] = []
        ) {
            self.summary = summary
            self.changes = changes
            self.tests = tests
            self.pullRequest = pullRequest
            self.images = images
            self.followUps = followUps
        }
    }

    extension SummaryCardContent {
        /// The command of the fold of a long summary, which shows it whole or cut.
        public static let foldCommand = "card/summary/fold"

        private static let imagePrefix = "card/summary/image/"

        /// The command of a click on the image at index among the images, which shows it in Quick
        /// Look.
        public static func imageCommand(_ index: Int) -> String {
            imagePrefix + String(index)
        }

        /// The index of the image a command of `imageCommand(_:)` names; nil for another command.
        public static func imageIndex(of command: String) -> Int? {
            guard command.hasPrefix(imagePrefix) else { return nil }
            return Int(command.dropFirst(imagePrefix.count))
        }
    }

    extension ConversationLayouts {
        /// The title of the card of a completed session, in the language of locale.
        public static func summaryTitle(locale: Locale) -> String {
            LocalizedStringResource("Session complete", table: "CardSummary", bundle: #bundle).string(in: locale)
        }

        /// The body of the card of a completed session: the summary of the agent, its facts as the
        /// Get Info of the Finder (changes, tests, pull request), the thumbnails of its images, then
        /// what is left to do. Nothing is shown of what the card does not hold, nor a count of zero.
        /// A long summary shows its first lines over a fold (`SummaryCardContent.foldCommand`) until
        /// showsAll; a click on an image runs `SummaryCardContent.imageCommand(_:)` of its index.
        public static func summaryBody(
            _ content: SummaryCardContent, showsAll: Bool = false, width: CGFloat, locale: Locale
        ) -> RowLayout {
            SummaryLayout(content: content, showsAll: showsAll, width: width, locale: locale).layout()
        }
    }

    /// SummaryWords writes what a summary card says in the language of its reader: the labels and
    /// the values of its facts, and the heading of what is left to do. The drawing and VoiceOver
    /// read the same words.
    struct SummaryWords {
        let locale: Locale

        var changesLabel: String { string(LocalizedStringResource("Changes", table: "CardSummary", bundle: #bundle)) }
        var testsLabel: String { string(LocalizedStringResource("Tests", table: "CardSummary", bundle: #bundle)) }
        var pullRequestLabel: String {
            string(LocalizedStringResource("Pull request", table: "CardSummary", bundle: #bundle))
        }
        var followUpsLabel: String {
            string(LocalizedStringResource("Left to do", table: "CardSummary", bundle: #bundle))
        }

        /// The files that changed: "14 files", or "At least 500 files" when more may have.
        func files(_ changes: SummaryCardContent.Changes) -> String {
            let count = changes.files
            return changes.isTruncated
                ? string(LocalizedStringResource("At least \(count) files", table: "CardSummary", bundle: #bundle))
                : string(LocalizedStringResource("\(count) files", table: "CardSummary", bundle: #bundle))
        }

        /// The counts of the tests above zero, each with its own words: passed, failed, skipped.
        func tests(_ tests: SummaryCardContent.Tests) -> [(text: String, failed: Bool)] {
            var counts: [(text: String, failed: Bool)] = []
            if tests.passed > 0 {
                let words = LocalizedStringResource("\(tests.passed) passed", table: "CardSummary", bundle: #bundle)
                counts.append((string(words), false))
            }
            if tests.failed > 0 {
                let words = LocalizedStringResource("\(tests.failed) failed", table: "CardSummary", bundle: #bundle)
                counts.append((string(words), true))
            }
            if tests.skipped > 0 {
                let words = LocalizedStringResource("\(tests.skipped) skipped", table: "CardSummary", bundle: #bundle)
                counts.append((string(words), false))
            }
            return counts
        }

        /// What VoiceOver says of a click on the image at place, counted from 1.
        func openImage(_ place: Int) -> String {
            string(LocalizedStringResource("Open image \(place)", table: "CardSummary", bundle: #bundle))
        }

        /// The texts of a list, joined as the reader of locale writes a list: "1,284 passed and 2
        /// failed".
        func list(_ texts: [String]) -> String {
            texts.formatted(.list(type: .and).locale(locale))
        }

        private func string(_ resource: LocalizedStringResource) -> String {
            resource.string(in: locale)
        }
    }
#endif
