import Testing

@testable import DesignSystem

@Suite struct DiffLineTests {
    private let diff = """
        diff --git a/src/auth.ts b/src/auth.ts
        index 3b18e51..a1d4c2f 100644
        --- a/src/auth.ts
        +++ b/src/auth.ts
        @@ -10,4 +10,5 @@ export function setup() {
         import { verify } from "../lib/jwt"
        -const token = req.headers.auth
        +const token = bearer(req)
        +if (!token) return 401
         next()
        \\ No newline at end of file
        """

    @Test func linesAreClassifiedAndHeadersLeftOut() {
        let kinds = DiffLine.parse(diff).map(\.kind)
        #expect(kinds == [.hunk, .context, .removal, .addition, .addition, .context])
    }

    @Test func signsAreRemovedFromTheText() {
        let lines = DiffLine.parse(diff)
        #expect(lines[1].text == "import { verify } from \"../lib/jwt\"")
        #expect(lines[2].text == "const token = req.headers.auth")
        #expect(lines[3].text == "const token = bearer(req)")
    }

    @Test func numbersFollowTheHunk() {
        let lines = DiffLine.parse(diff)
        #expect(lines[1].oldNumber == 10)
        #expect(lines[1].newNumber == 10)
        #expect(lines[2].oldNumber == 11)
        #expect(lines[2].newNumber == nil)
        #expect(lines[3].newNumber == 11)
        #expect(lines[4].number == 12)
        #expect(lines[5].oldNumber == 12)
        #expect(lines[5].newNumber == 13)
    }

    @Test func aRemovedLineThatLooksLikeAHeaderIsStillRemoved() {
        let lines = DiffLine.parse("@@ -1,2 +1,1 @@\n--- a comment\n kept")
        #expect(lines.map(\.kind) == [.hunk, .removal, .context])
        #expect(lines[1].text == "-- a comment")
    }

    @Test func linesWithoutHunkKeepTheirKindWithoutNumbers() {
        let lines = DiffLine.parse("+added\n-removed")
        #expect(lines.map(\.kind) == [.addition, .removal])
        #expect(lines.allSatisfy { $0.number == nil })
    }

    @Test func theFinalNewlineAddsNoLine() {
        #expect(DiffLine.parse("@@ -1 +1 @@\n-a\n+b\n").map(\.kind) == [.hunk, .removal, .addition])
    }

    @Test func theCountsOfAHunkEndItBeforeTheNextFile() {
        let twoFiles = """
            diff --git a/a.ts b/a.ts
            --- a/a.ts
            +++ b/a.ts
            @@ -1,2 +1,2 @@
            -old
            +new
             kept
            --- a/b.ts
            +++ b/b.ts
            @@ -5 +5,2 @@
            -gone
            +first
            +second
            """
        let lines = DiffLine.parse(twoFiles)
        #expect(lines.map(\.kind) == [.hunk, .removal, .addition, .context, .hunk, .removal, .addition, .addition])
        #expect(lines[5].oldNumber == 5)
        #expect(lines[7].newNumber == 6)
    }

    @Test func aNewFileResetsTheHunk() {
        let lines = DiffLine.parse("@@ -1,3 +1,3 @@\n-a\ndiff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +1 @@\n+b")
        #expect(lines.map(\.kind) == [.hunk, .removal, .hunk, .addition])
    }

    @Test func aFileDiffCountsItsLinesOnce() {
        let file = FileDiff(path: "src/auth.ts", unified: diff)
        #expect(file.counts == DiffCounts(file.lines))
        #expect(file.counts.added == 2)
    }

    @Test func countsAreTheAddedAndRemovedLines() {
        let counts = DiffCounts(DiffLine.parse(diff))
        #expect(counts.added == 2)
        #expect(counts.removed == 1)
    }
}
