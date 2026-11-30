package claudecode

import (
	"net/http"
	"strings"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// notAPIFailure is the error the agent sets on a message the model cut at its limit of output: the
// message holds what the model wrote, not a failure of the API.
const notAPIFailure = "max_output_tokens"

// apiErrorKinds are the kinds of the failures of the API, by the name the agent gives them.
var apiErrorKinds = map[string]hubloov1.ApiErrorKind{
	"authentication_failed":  hubloov1.ApiErrorKind_API_ERROR_KIND_AUTHENTICATION,
	"oauth_org_not_allowed":  hubloov1.ApiErrorKind_API_ERROR_KIND_AUTHENTICATION,
	"account_on_hold":        hubloov1.ApiErrorKind_API_ERROR_KIND_AUTHENTICATION,
	"verification_required":  hubloov1.ApiErrorKind_API_ERROR_KIND_AUTHENTICATION,
	"cloud_credential_error": hubloov1.ApiErrorKind_API_ERROR_KIND_AUTHENTICATION,
	"rate_limit":             hubloov1.ApiErrorKind_API_ERROR_KIND_RATE_LIMIT,
	"overloaded":             hubloov1.ApiErrorKind_API_ERROR_KIND_OVERLOADED,
	"server_error":           hubloov1.ApiErrorKind_API_ERROR_KIND_SERVER,
	"billing_error":          hubloov1.ApiErrorKind_API_ERROR_KIND_BILLING,
	"model_not_found":        hubloov1.ApiErrorKind_API_ERROR_KIND_MODEL_NOT_FOUND,
}

// invalidRequest is the failure of a request the API refused as written, such as a prompt too
// long for the model or a document past its limits.
const invalidRequest = "invalid_request"

// promptTooLong starts the text the agent writes when the conversation no longer fits the model;
// the agent names that failure an invalid request, like many others the app cannot explain.
const promptTooLong = "Prompt is too long"

// apiErrorPrefix starts the text the agent writes for a failure of the API.
const apiErrorPrefix = "API Error: "

// connectionFailures start the texts the agent writes, after apiErrorPrefix, for a call that got
// no response: it names them server errors, like the failures of the API itself.
var connectionFailures = []string{
	"Unable to connect to API",
	"Connection refused",
	"Connection dropped",
	"Connection lost",
	"Connection to the API was lost",
	"Connection error",
	"Can't reach the API server",
	"No internet route",
	"Couldn't connect through your proxy",
	"Request timed out",
}

// failureKind qualifies the failure of the API a turn ends on, by the name the agent gives it and
// the message it writes for it, else by why the calls it retried failed: a server error after
// calls that could not reach the API is the API still out of reach, and so is one whose text says
// the call got no response, which is all there is to go by when the agent retries nothing.
// Unspecified when the app cannot explain it, as an invalid request it does not know.
func failureKind(name string, msg apiMessage, retried hubloov1.ApiErrorKind) hubloov1.ApiErrorKind {
	if name == invalidRequest {
		for _, block := range msg.blocks() {
			if block.Type == "text" && strings.HasPrefix(block.Text, promptTooLong) {
				return hubloov1.ApiErrorKind_API_ERROR_KIND_PROMPT_TOO_LONG
			}
		}
		return hubloov1.ApiErrorKind_API_ERROR_KIND_UNSPECIFIED
	}
	kind, ok := apiErrorKinds[name]
	if !ok || kind == hubloov1.ApiErrorKind_API_ERROR_KIND_SERVER {
		if connectionFailed(msg) {
			return hubloov1.ApiErrorKind_API_ERROR_KIND_NETWORK
		}
		if retried == hubloov1.ApiErrorKind_API_ERROR_KIND_NETWORK {
			return retried
		}
	}
	if ok {
		return kind
	}
	return retried
}

// connectionFailed tells whether the text of a failure says the call got no response.
func connectionFailed(msg apiMessage) bool {
	for _, block := range msg.blocks() {
		if block.Type != "text" {
			continue
		}
		text, ok := strings.CutPrefix(block.Text, apiErrorPrefix)
		if !ok {
			continue
		}
		for _, prefix := range connectionFailures {
			if strings.HasPrefix(text, prefix) {
				return true
			}
		}
	}
	return false
}

// networkCode is the code of a failure that could not reach the API, which the agent names a
// server error or names not at all.
const networkCode = "NETWORK"

// failureCode is the stable code of a failure of the API of the kind given, named name by the
// agent: the code of the name, unless the failure is the network, which no name says.
func failureCode(name string, kind hubloov1.ApiErrorKind) string {
	if kind == hubloov1.ApiErrorKind_API_ERROR_KIND_NETWORK {
		return networkCode
	}
	return apiErrorCode(name)
}

// overloadedStatus is the status the API answers with when it is overloaded.
const overloadedStatus = 529

// apiErrorKind qualifies a failure of the API by the name the agent gives it and the HTTP status of
// the call, nil when no response came: a call that got none could not reach the API.
func apiErrorKind(name string, status *int) hubloov1.ApiErrorKind {
	if kind, ok := apiErrorKinds[name]; ok {
		return kind
	}
	switch {
	case status == nil:
		return hubloov1.ApiErrorKind_API_ERROR_KIND_NETWORK
	case *status == http.StatusUnauthorized || *status == http.StatusForbidden:
		return hubloov1.ApiErrorKind_API_ERROR_KIND_AUTHENTICATION
	case *status == http.StatusTooManyRequests:
		return hubloov1.ApiErrorKind_API_ERROR_KIND_RATE_LIMIT
	case *status == overloadedStatus:
		return hubloov1.ApiErrorKind_API_ERROR_KIND_OVERLOADED
	case *status >= http.StatusInternalServerError:
		return hubloov1.ApiErrorKind_API_ERROR_KIND_SERVER
	}
	return hubloov1.ApiErrorKind_API_ERROR_KIND_UNSPECIFIED
}

// apiErrorCode is the stable code of a failure of the API the agent names, such as RATE_LIMIT;
// empty for a name that is not a short identifier, which says nothing stable.
func apiErrorCode(name string) string {
	if name == "" || len(name) > maxCodeLength || strings.Trim(name, "abcdefghijklmnopqrstuvwxyz_") != "" {
		return ""
	}
	return strings.ToUpper(name)
}

// maxCodeLength bounds the code of a failure of the API.
const maxCodeLength = 40
