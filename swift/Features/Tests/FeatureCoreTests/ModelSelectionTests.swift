import DesignSystem
import Kit
import Testing

@testable import FeatureCore

/// The models of a machine as Claude Code lists them, in the order of the service: aliases, and
/// Fable with the suffix of its window.
private let served: [ModelChoice] = [
    ("claude-fable-5-2[1m]", "claude-fable-5-2", "fable", "5.2"),
    ("opus", "claude-opus-5-5", "opus", "5.5"),
    ("sonnet", "claude-sonnet-5-5", "sonnet", "5.5"),
    ("haiku", "claude-haiku-5-5", "haiku", "5.5"),
].enumerated().map { index, model in
    ModelNaming.choice(
        for: Hubloo_V1_Model.with {
            $0.id = model.0
            $0.resolvedID = model.1
            $0.family = model.2
            $0.version = model.3
            $0.provider = "anthropic"
            $0.order = Int32(index)
            $0.effortLevels = ["low", "medium", "high", "xhigh", "max"]
        })
}

/// The config of Claude Code of the owner: opus[1m] with a medium effort.
private let config = ModelDefaults(model: "claude-opus-5-5[1m]", effort: "medium")

private func selection(
    _ model: String = "", effort: String = "", models: [ModelChoice] = served, defaults: ModelDefaults? = config,
    current: Bool = true, running: String? = nil, window: Int64? = nil
) -> ModelSelection {
    ModelSelection(
        setting: ModelSetting(model: model, effort: effort), models: models, defaults: defaults,
        defaultsAreCurrent: current, runningEffort: running, reportedWindow: window)
}

@Suite struct ContextWindowTests {
    @Test func theSuffixOfAWindowIsReadOffTheName() {
        #expect(ContextWindow.base(of: "opus[1m]") == "opus")
        #expect(ContextWindow.suffix(of: "opus[1m]") == "[1m]")
        #expect(ContextWindow.base(of: "claude-fable-5-2[1m]") == "claude-fable-5-2")
        #expect(ContextWindow.base(of: "opus") == "opus")
        #expect(ContextWindow.suffix(of: "opus").isEmpty)
        #expect(ContextWindow.base(of: "[1m]") == "[1m]", "a name made of its suffix keeps it")
    }

    @Test func aWindowReadsInMillionsOrThousandsOfTokens() {
        #expect(ContextWindow.title(of: 1_000_000) == "1M")
        #expect(ContextWindow.title(of: 2_000_000) == "2M")
        #expect(ContextWindow.title(of: 200_000) == "200K")
        #expect(ContextWindow.title(of: 1_500_000) == "1500K")
    }
}

@Suite struct ModelSelectionTests {
    @Test func theEntriesOfOneModelMakeOneRow() {
        #expect(selection().rows.map(\.id) == ["claude-fable-5-2[1m]", "opus", "sonnet", "haiku"])
        let listed = ["claude-sonnet-5-5[1m]", "claude-sonnet-5-5"].enumerated().map { index, id in
            ModelChoice(id: id, provider: "Anthropic", family: "Sonnet", version: "5.5", order: index)
        }
        #expect(
            selection(models: listed, defaults: nil).rows.map(\.id) == ["claude-sonnet-5-5"],
            "the entry without a window names the model")
        #expect(selection("opus[1m]").content.model == "opus", "a window aside, the model is the same")
    }

    @Test func theWindowShownIsTheOneTheAgentReports() {
        #expect(selection().summary == .known("Opus 5.5 · Medium"), "the name of the config tells no window")
        #expect(selection(window: 1_000_000).summary == .known("Opus 5.5 · 1M · Medium"))
        #expect(selection("claude-opus-4-6", window: 200_000).summary == .known("Opus 4.6 · 200K"))
        #expect(selection(window: 0).summary == .known("Opus 5.5 · Medium"), "nothing reported")
    }

    @Test func theConfigOfClaudeCodeTagsTheValuesItResolvesTo() {
        let content = selection(running: "medium").content
        #expect(content.models.map(\.subtitle) == [nil, "config", nil, nil])
        #expect(content.efforts.map(\.subtitle) == [nil, "config", nil, nil, nil])
        #expect(content.model == "opus")
        #expect(content.effort == "medium")
        #expect(content.heading == "Opus 5.5")

        let sonnet = selection("sonnet", effort: "high").content
        #expect(sonnet.models.map(\.subtitle) == [nil, "config", nil, nil], "the model of the config keeps its tag")
        #expect(sonnet.efforts.allSatisfy { $0.subtitle == nil }, "the config tells no effort for another model")
        #expect(sonnet.effort == "high")

        let running = selection("sonnet", running: "xhigh").content
        #expect(running.efforts.first { $0.id == "xhigh" }?.subtitle == "config", "what its agent runs with")
        #expect(running.effort == "xhigh")
        #expect(selection(defaults: nil).content.models.allSatisfy { $0.subtitle == nil }, "nothing known")
    }

    @Test func theEffortOfTheConfigIsCheckedWhereItIsTagged() {
        for model in ["", "opus", "claude-opus-5-5"] {
            let content = selection(model).content
            let tagged = content.efforts.first { $0.subtitle != nil }?.id
            #expect(tagged == "medium", "\(model)")
            #expect(content.effort == tagged, "the model of the config runs its effort: \(model)")
        }
        let haiku = selection("haiku").content
        #expect(haiku.effort == nil, "another model may run another effort, not told yet")
        #expect(haiku.efforts.allSatisfy { $0.subtitle == nil })
    }

    @Test func theSwitchIsOnWhileTheSettingNamesNothing() {
        #expect(selection().content.follows)
        #expect(!selection("opus").content.follows)
        #expect(!selection(effort: "high").content.follows)
        #expect(selection().content.canSwitchFollow)
        #expect(!selection(defaults: nil).content.canSwitchFollow, "off needs a model to name")
        #expect(!selection(current: false).content.canSwitchFollow, "nor a default the machine no longer confirms")
        #expect(selection("opus", defaults: nil).content.canSwitchFollow, "on is always possible")
        #expect(selection("opus", current: false).content.canSwitchFollow)
    }

    @Test func pickingAValueTurnsFollowingOff() {
        let following = selection()
        for choice: ModelPickerChoice in [.model("sonnet"), .effort("high"), .model("opus")] {
            #expect(!following.applying(choice).followsConfig, "\(choice) names a value")
        }
        #expect(following.applying(.effort("high")) == ModelSetting(effort: "high"), "the model still follows")
        #expect(following.applying(.model("sonnet")) == ModelSetting(model: "sonnet"))
    }

    @Test func theModelOfTheConfigKeepsTheWindowItsConfigAsksFor() {
        #expect(selection().applying(.model("opus")) == ModelSetting(model: "opus[1m]"))
        #expect(selection().applying(.follow(false)) == ModelSetting(model: "opus[1m]"), "names what the config runs")
        let plain = ModelDefaults(model: "claude-opus-5-5", effort: "medium")
        #expect(selection(defaults: plain).applying(.follow(false)) == ModelSetting(model: "opus"))
        #expect(selection("sonnet").applying(.model("opus")) == ModelSetting(model: "opus[1m]"))
        #expect(selection("opus").applying(.model("haiku")) == ModelSetting(model: "haiku"), "no window of its own")
        #expect(
            selection().applying(.model("claude-fable-5-2[1m]")) == ModelSetting(model: "claude-fable-5-2[1m]"),
            "a model the menu lists with a window keeps its name")
    }

    @Test func turningFollowingOnClearsTheChoices() {
        #expect(selection("sonnet", effort: "max").applying(.follow(true)) == ModelSetting())
        #expect(selection(defaults: nil).applying(.follow(false)) == ModelSetting(), "nothing known to name")
        #expect(selection(current: false).applying(.follow(false)) == ModelSetting(), "nor unconfirmed")
        #expect(
            selection("sonnet").applying(.follow(false)) == ModelSetting(model: "sonnet"),
            "a setting that names a model already keeps it")
    }

    @Test func pickingTheModelNamedChangesNothing() {
        #expect(selection("claude-opus-5-5").applying(.model("opus")) == ModelSetting(model: "claude-opus-5-5"))
        #expect(selection("opus").applying(.model("unknown")) == ModelSetting(model: "opus"))
    }

    @Test func theEffortsAreThoseTheModelTakes() {
        #expect(ModelSelection.offered(levels: ["low", "high"], current: "").map(\.rawValue) == ["low", "high"])
        #expect(
            ModelSelection.offered(levels: ["low", "high"], current: "max").map(\.rawValue) == ["low", "high", "max"])
        #expect(ModelSelection.offered(levels: nil, current: "").count == Kit.Effort.allCases.count)
        #expect(ModelSelection.offered(levels: [], current: "").count == Kit.Effort.allCases.count)
        #expect(ModelSelection.title(ofEffort: "turbo") == "turbo", "an effort the app does not know keeps its name")
    }

    @Test func theSummaryReadsAsAListForVoiceOver() {
        let content = selection(running: "high", window: 1_000_000).content
        #expect(content.summary == .known("Opus 5.5 · 1M · High"))
        #expect(content.spokenSummary == "Opus 5.5, 1M, High")
        #expect(selection(defaults: nil).content.spokenSummary == "not known yet")
        #expect(content.titles.models == "Models")
        #expect(content.titles.options == "Options of the model")
    }
}

@Suite struct ModelOrderTests {
    @Test func otherComesLastWhateverItsNameInTheLanguageOfTheApp() {
        for other in ["Other", "Autres"] {
            let models = ["xAI", other, "Google Vertex AI", "Anthropic", "Amazon Bedrock"].map {
                ModelChoice(id: $0, provider: $0, family: $0, version: "")
            }
            #expect(
                ModelNaming.ordered(models, other: other).map(\.provider) == [
                    "Anthropic", "Amazon Bedrock", "Google Vertex AI", "xAI", other,
                ])
        }
    }

    @Test func aModelOfNoKnownProviderIsListedLast() {
        let bedrock = ModelChoice(
            id: "anthropic.claude-sonnet", provider: "Amazon Bedrock", family: "Sonnet", version: "5")
        let models = ModelNaming.ordered(ModelNaming.choices(ids: ["gpt", "claude-opus-5"]) + [bedrock])
        #expect(models.map(\.id) == ["claude-opus-5", "anthropic.claude-sonnet", "gpt"])
        #expect(models.last?.provider == ModelNaming.other)
    }
}
