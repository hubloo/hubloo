import Testing

@testable import DesignSystem

@Suite struct AvatarTests {
    @Test(arguments: AvatarColor.allCases)
    func theLetterReadsOnEveryColor(color: AvatarColor) {
        #expect(RGBA(rgb: color.letterRGB).contrast(with: RGBA(rgb: color.rgb)) >= 4.5)
    }

    @Test func theLetterIsTheFirstOfTheName() {
        #expect(Avatar.initial(of: "Maxime") == "M")
        #expect(Avatar.initial(of: "Marie-Charlotte") == "M")
        #expect(Avatar.initial(of: "  élodie ") == "É")
    }

    @Test func aBlankNameHasNoLetter() {
        #expect(Avatar.initial(of: "") == nil)
        #expect(Avatar.initial(of: " \n ") == nil)
    }
}
