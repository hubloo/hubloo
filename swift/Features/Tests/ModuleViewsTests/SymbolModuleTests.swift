import DesignSystem
import Foundation
import Testing

@testable import ModuleViews

@Suite struct SymbolModuleTests {
    @Test(arguments: Symbol.moduleSymbols)
    func drawsEachSymbolOfTheViewLanguage(symbol: Symbol) {
        #expect(Symbol(moduleName: symbol.rawValue) == symbol)
    }

    @Test(arguments: [
        "", "star.fill", "Folder", " folder", "folder.branch", "worktree", "../folder", "paperclip", "xmark",
    ])
    func drawsNothingForAnotherName(name: String) {
        #expect(Symbol(moduleName: name) == nil)
    }

    @Test func acceptsTheSymbolsTheViewLanguageLists() throws {
        // The comment of Row.symbol in view.proto lists one symbol per line: three spaces, the name,
        // then what it draws.
        let proto = URL(filePath: #filePath)
            .deletingLastPathComponent().appending(path: "../../../../proto/hubloo/v1/view.proto")
        let text = try String(contentsOf: proto, encoding: .utf8)
        let row = try #require(text.range(of: "message Row {"))
        let field = try #require(text.range(of: "string symbol = 1;", range: row.upperBound..<text.endIndex))
        let listed = text[row.upperBound..<field.lowerBound].split(separator: "\n").compactMap { line in
            line.firstMatch(of: /^\s*\/\/\s{3}(\S+)\s{2,}\S/).map { String($0.1) }
        }
        #expect(!listed.isEmpty)
        #expect(Set(listed) == Set(Symbol.moduleSymbols.map(\.rawValue)))
    }
}
