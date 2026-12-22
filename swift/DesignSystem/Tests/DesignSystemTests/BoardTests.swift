import SwiftUI
import Testing

@testable import DesignSystem

@Suite struct BoardTests {
    @Test func theNamesOfTheStagesFollowTheLanguage() {
        let english = Stage.allCases.map { $0.titleResource.string(in: Locale(identifier: "en")) }
        let french = Stage.allCases.map { $0.titleResource.string(in: Locale(identifier: "fr")) }

        #expect(english == ["To do", "In progress", "Blocked", "To review", "Complete"])
        #expect(french == ["À faire", "En cours", "Bloquée", "À valider", "Fini"])
    }

    @Test func aBlockIsAsTallAsItsLongerColumn() {
        #expect(WorkSummary(id: "1", name: "Empty").lineCount == 1)
        #expect(WorkSummary(id: "1", name: "Counted", meta: [MetaLine(.checklist, "1/2")]).lineCount == 2)
        #expect(WorkSummary(id: "1", name: "Started", age: "2m", stage: .running).lineCount == 2)
        #expect(WorkSummary(id: "1", name: "Aged", age: "2m").lineCount == 1)
    }

    @Test func theActionsOfAPageLeaveItsTitleRoom() {
        let gap = Spacing.s
        #expect(PageTitleRow.room(title: 180, actions: 200, in: 400) == 200 - gap)
        #expect(PageTitleRow.room(title: 900, actions: 100, in: 400) == 300 - gap, "a long title goes on under itself")
        #expect(PageTitleRow.room(title: 900, actions: 250, in: 400) == nil, "or over actions as wide as it")
        #expect(PageTitleRow.room(title: 100, actions: 250, in: 400) == 150 - gap, "a short one needs none")
        #expect(PageTitleRow.drops(line: 26, actions: 24) == (0, 1), "the first line is centred on the actions")
    }

    /// The height of a title of a page in a row 400 points wide, read or edited.
    @MainActor private func titleHeight(_ title: String, isEdited: Bool) -> CGFloat {
        NSHostingView(
            rootView: PageTitleRow {
                EditableText(title, placeholder: "", role: .title, startsEditing: isEdited) { _ in }
                Color.clear.frame(width: 100, height: 24)
            }
            .frame(width: 400)
        ).fittingSize.height
    }

    @MainActor @Test(arguments: [false, true])
    func aLongTitleTakesTheLinesItNeeds(isEdited: Bool) {
        let line = titleHeight("Share", isEdited: isEdited)
        #expect(titleHeight(String(repeating: "Share a ride ", count: 9), isEdited: isEdited) > 2 * line)
    }

    @MainActor @Test(arguments: [false, true])
    func aNameOrATitleGivenOneLineKeepsIt(isEdited: Bool) {
        func height(_ text: String, _ role: EditableTextRole) -> CGFloat {
            NSHostingView(
                rootView: EditableText(text, placeholder: "", role: role, startsEditing: isEdited) { _ in }
                    .lineLimit(1).frame(width: 200)
            ).fittingSize.height
        }
        let long = String(repeating: "Share a ride ", count: 9)
        #expect(height(long, .title) == height("Share", .title))
        #expect(height(long, .name) == height("Share", .name))
    }

    @Test func theChipsOfAComposerKeepTheirWidthsWhileTheyFit() {
        let gap = Spacing.xs
        #expect(ComposerBar.length([50, 60]) == 110 + gap)
        #expect(ComposerBar.widths([50, 90], in: 200) == [50, 90])
        #expect(ComposerBar.widths([50, 120], in: 140 + gap) == [50, 90], "the widest gives way alone")
        #expect(ComposerBar.widths([100, 120], in: 100 + gap) == [50, 50])
        #expect(ComposerBar.widths([], in: 100).isEmpty)
    }

    @MainActor @Test func aMenuIsAsWideAsItsNamesWithinBounds() {
        func width(_ name: String) -> CGFloat {
            NSHostingView(rootView: MenuPanel { MenuItem(name, stage: .todo) {} }).fittingSize.width
        }
        #expect(width("api") == Size.menu)
        let named = width("Notifications of the friend")
        #expect(named > Size.menu, "a name that fits is not cut")
        #expect(named < Size.folderMenu)
        #expect(width(String(repeating: "A very long name ", count: 12)) == Size.folderMenu)
    }

    @MainActor @Test func aLongMenuScrollsRatherThanLeaveTheScreen() {
        func menu(_ count: Int) -> NSView {
            let menu = NSHostingView(
                rootView: MenuPanel { ForEach(0..<count, id: \.self) { MenuItem("Task \($0)") {} } })
            menu.frame.size = menu.fittingSize
            menu.layoutSubtreeIfNeeded()
            return menu
        }
        func scrolls(_ view: NSView) -> Bool { view is NSScrollView || view.subviews.contains(where: scrolls) }
        #expect(menu(2).frame.height < menu(3).frame.height, "a short one is as tall as its entries")
        #expect(!scrolls(menu(3)))
        #expect(menu(200).frame.height == Size.menuHeight)
        #expect(scrolls(menu(200)))
    }

    @Test func aTextEditedInPlaceIsKeptWhenItChanged() {
        #expect(EditableText.kept(" Share a ride \n", from: "Share") == "Share a ride")
        #expect(EditableText.kept(" Share ", from: "Share") == nil)
        #expect(EditableText.kept("Share\na ride", from: "", role: .title) == "Share a ride", "a title has no lines")
        #expect(EditableText.kept("Share\na ride", from: "") == "Share\na ride")
        #expect(EditableText.kept("  ", from: "Share")?.isEmpty == true, "an emptied text is the reader's to judge")
    }
}
