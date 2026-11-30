package claudecode

import (
	"testing"

	"github.com/stretchr/testify/assert"

	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
)

func TestModelsTellTheirProviderFamilyAndVersion(t *testing.T) {
	cases := []struct {
		info                      *runnerv1.ModelInfo
		provider, family, version string
	}{
		{&runnerv1.ModelInfo{Value: "claude-opus-5-5"}, "anthropic", "opus", "5.5"},
		{&runnerv1.ModelInfo{Value: "claude-opus-5-5[1m]"}, "anthropic", "opus", "5.5"},
		{&runnerv1.ModelInfo{Value: "claude-opus-4-20250514"}, "anthropic", "opus", "4"},
		{&runnerv1.ModelInfo{Value: "claude-fable-1"}, "anthropic", "fable", "1"},
		{&runnerv1.ModelInfo{Value: "claude-3-5-sonnet-20241022"}, "anthropic", "sonnet", "3.5"},
		{&runnerv1.ModelInfo{Value: "claude-3-haiku-20240307"}, "anthropic", "haiku", "3"},
		{&runnerv1.ModelInfo{Value: "us.anthropic.claude-opus-4-1-20250805-v1:0"}, "bedrock", "opus", "4.1"},
		{&runnerv1.ModelInfo{Value: "arn:aws:bedrock:us-east-1:1:inference-profile/x"}, "bedrock", "", ""},
		{&runnerv1.ModelInfo{Value: "claude-sonnet-4-5@20250929"}, "vertex", "sonnet", "4.5"},
		{&runnerv1.ModelInfo{Value: "opus", ResolvedModel: "claude-opus-5-5"}, "anthropic", "opus", "5.5"},
		{&runnerv1.ModelInfo{Value: "opus", DisplayName: "Opus"}, "anthropic", "opus", ""},
		{&runnerv1.ModelInfo{Value: "custom", DisplayName: "Opus 4.1 (custom)"}, "anthropic", "opus", "4.1"},
		{&runnerv1.ModelInfo{Value: "default", DisplayName: "Default (recommended)"}, "anthropic", "", ""},
	}
	for _, c := range cases {
		model := menuModels([]*runnerv1.ModelInfo{c.info}, "")[0]
		assert.Equal(t, c.provider, model.GetProvider(), c.info.GetValue())
		assert.Equal(t, c.family, model.GetFamily(), c.info.GetValue())
		assert.Equal(t, c.version, model.GetVersion(), c.info.GetValue())
	}
}

func TestModelsSortByProviderFamilyThenNewestVersion(t *testing.T) {
	infos := []*runnerv1.ModelInfo{
		{Value: "default"},
		{Value: "claude-haiku-4-5"},
		{Value: "us.anthropic.claude-opus-4-1-v1:0"},
		{Value: "claude-opus-4-1"},
		{Value: "claude-opus-4-10"},
		{Value: "claude-opus-5"},
		{Value: "opus", DisplayName: "Opus"},
		{Value: "claude-fable-1"},
		{Value: "claude-sonnet-5"},
		{Value: "claude-opus-4"},
		{Value: "claude-opus-4-1-20250805"},
	}

	var order []string
	for i, model := range menuModels(infos, "") {
		assert.Equal(t, int32(i), model.GetOrder())
		order = append(order, model.GetId())
	}

	assert.Equal(t, []string{
		"claude-fable-1",
		"opus",
		"claude-opus-5",
		"claude-opus-4-10",
		"claude-opus-4-1",
		"claude-opus-4-1-20250805",
		"claude-opus-4",
		"claude-sonnet-5",
		"claude-haiku-4-5",
		"default",
		"us.anthropic.claude-opus-4-1-v1:0",
	}, order)
}

func TestTheEnvironmentSwitchesTheProvider(t *testing.T) {
	assert.Empty(t, providerOf(nil))
	assert.Empty(t, providerOf(map[string]string{"CLAUDE_CODE_USE_BEDROCK": "0", "CLAUDE_CODE_USE_VERTEX": "false"}))
	assert.Equal(t, "bedrock", providerOf(map[string]string{"CLAUDE_CODE_USE_BEDROCK": "1"}))
	assert.Equal(t, "vertex", providerOf(map[string]string{"CLAUDE_CODE_USE_VERTEX": "true"}))
	assert.Equal(t, "foundry", providerOf(map[string]string{"CLAUDE_CODE_USE_FOUNDRY": "1"}))
}
