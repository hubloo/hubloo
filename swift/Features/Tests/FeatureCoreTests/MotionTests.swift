import Kit
import Testing

@testable import FeatureCore

@Suite struct MotionTests {
    @Test func reducedMotionStopsTheAnimationsAsTheSettingDoes() {
        var appearance = Appearance()
        #expect(appearance.animates(reduceMotion: false))
        #expect(!appearance.animates(reduceMotion: true))
        appearance.animations = false
        #expect(!appearance.animates(reduceMotion: false))
        #expect(!appearance.animates(reduceMotion: true))
    }
}
