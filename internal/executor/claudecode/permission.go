package claudecode

import (
	"encoding/json"
	"fmt"
	"slices"
	"strings"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// questionTool is the tool through which the agent asks the user questions.
const questionTool = "AskUserQuestion"

// questionInput is the input of AskUserQuestion, as far as the app needs it.
type questionInput struct {
	Questions []struct {
		Question string `json:"question"`
		Header   string `json:"header"`
		Options  []struct {
			Label       string `json:"label"`
			Description string `json:"description"`
		} `json:"options"`
		MultiSelect bool `json:"multiSelect"`
	} `json:"questions"`
}

// permissionRequest is what the app shows of a permission request of the runner: questions with
// their options, a plan, or else a tool to allow.
func permissionRequest(p *runnerv1.PermissionRequest) *hubloov1.PermissionRequest {
	request := &hubloov1.PermissionRequest{
		RequestId: p.GetRequestId(), ToolName: p.GetToolName(), InputJson: p.GetInputJson(),
		Kind: hubloov1.PermissionKind_PERMISSION_KIND_TOOL,
	}
	switch p.GetToolName() {
	case questionTool:
		// Questions the app cannot read are asked as a tool, which the user may still allow or refuse.
		if questions := readQuestions(p.GetInputJson()); len(questions) > 0 {
			request.Kind = hubloov1.PermissionKind_PERMISSION_KIND_QUESTION
			request.Questions = questions
		}
	case planTool:
		request.Kind = hubloov1.PermissionKind_PERMISSION_KIND_PLAN
		request.Plan = planText(json.RawMessage(p.GetInputJson()))
	}
	return request
}

func readQuestions(inputJSON string) []*hubloov1.Question {
	var in questionInput
	if json.Unmarshal([]byte(inputJSON), &in) != nil {
		return nil
	}
	questions := make([]*hubloov1.Question, 0, len(in.Questions))
	for _, q := range in.Questions {
		question := &hubloov1.Question{Question: q.Question, Header: q.Header, MultiSelect: q.MultiSelect}
		for _, o := range q.Options {
			question.Options = append(question.Options, &hubloov1.QuestionOption{Label: o.Label, Description: o.Description})
		}
		questions = append(questions, question)
	}
	return questions
}

// decision is the decision the runner gets for the answer of the user to the pending permission p:
// the answers go into the input of the question, the feedback refuses the tool with what to
// change, and always keeps the permission updates the agent suggested.
func decision(p permission, a executor.Answer) (*runnerv1.PermissionDecision, error) {
	d := &runnerv1.PermissionDecision{RequestId: a.RequestID, Allow: a.Allow, Always: a.Always, Message: a.Message}
	if a.Feedback != "" {
		if a.Allow {
			return nil, fmt.Errorf("%w: feedback refuses the tool", executor.ErrInvalidAnswer)
		}
		d.Message = a.Feedback
	}
	question := p.request.GetKind() == hubloov1.PermissionKind_PERMISSION_KIND_QUESTION
	if len(a.Answers) > 0 && (!a.Allow || !question) {
		return nil, fmt.Errorf("%w: answers only go with an allowed question", executor.ErrInvalidAnswer)
	}
	if a.Allow && question {
		input, err := answeredInput(p.request, a.Answers)
		if err != nil {
			return nil, err
		}
		d.UpdatedInputJson = input
	}
	if a.Allow && a.Always {
		d.UpdatedPermissionsJson = p.suggestionsJSON
	}
	return d, nil
}

// answeredInput is the input of the question request with the answers of the user, as the agent
// reads them: by question, the chosen labels then the text of the user, joined by commas. Each
// question takes exactly one answer.
func answeredInput(request *hubloov1.PermissionRequest, answers []*hubloov1.QuestionAnswer) (string, error) {
	var input map[string]json.RawMessage
	if err := json.Unmarshal([]byte(request.GetInputJson()), &input); err != nil {
		return "", fmt.Errorf("%w: the question cannot be read", executor.ErrInvalidAnswer)
	}
	byQuestion := make(map[string]string, len(answers))
	for _, a := range answers {
		i := slices.IndexFunc(request.GetQuestions(), func(q *hubloov1.Question) bool {
			return q.GetQuestion() == a.GetQuestion()
		})
		if i < 0 {
			return "", fmt.Errorf("%w: no such question", executor.ErrInvalidAnswer)
		}
		if _, ok := byQuestion[a.GetQuestion()]; ok {
			return "", fmt.Errorf("%w: a question is answered twice", executor.ErrInvalidAnswer)
		}
		if err := checkLabels(request.GetQuestions()[i], a.GetLabels()); err != nil {
			return "", err
		}
		parts := slices.Clone(a.GetLabels())
		if text := strings.TrimSpace(a.GetText()); text != "" {
			parts = append(parts, text)
		}
		if len(parts) == 0 {
			return "", fmt.Errorf("%w: an answer is empty", executor.ErrInvalidAnswer)
		}
		byQuestion[a.GetQuestion()] = strings.Join(parts, ", ")
	}
	if len(byQuestion) != len(request.GetQuestions()) {
		return "", fmt.Errorf("%w: every question takes an answer", executor.ErrInvalidAnswer)
	}
	encoded, err := json.Marshal(byQuestion)
	if err != nil {
		return "", fmt.Errorf("encode the answers: %w", err)
	}
	input["answers"] = encoded
	out, err := json.Marshal(input)
	if err != nil {
		return "", fmt.Errorf("encode the answered question: %w", err)
	}
	return string(out), nil
}

// checkLabels refuses labels the question does not propose, and several for a question that
// takes one.
func checkLabels(q *hubloov1.Question, labels []string) error {
	if len(labels) > 1 && !q.GetMultiSelect() {
		return fmt.Errorf("%w: the question takes one option", executor.ErrInvalidAnswer)
	}
	for _, label := range labels {
		if !slices.ContainsFunc(q.GetOptions(), func(o *hubloov1.QuestionOption) bool { return o.GetLabel() == label }) {
			return fmt.Errorf("%w: no such option", executor.ErrInvalidAnswer)
		}
	}
	return nil
}
