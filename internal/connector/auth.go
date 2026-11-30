package connector

// AuthKind names a way to authenticate to a connector.
type AuthKind string

// The ways to authenticate.
const (
	// AuthDeviceFlow is the OAuth 2.0 device authorization grant (RFC 8628).
	AuthDeviceFlow AuthKind = "device_flow"
)

// AuthMethod describes how the app obtains a credential for a connector. The app drives the login,
// keeps the credential with the secrets of the user and sends it in the credentials of the settings
// snapshot of each session, under CredentialKey; the service never logs in itself, and never passes
// a credential to the runner or the agent.
type AuthMethod interface {
	// Kind is the way to authenticate; the concrete type of the method matches it.
	Kind() AuthKind
	// CredentialKey is the key of the credentials of the settings snapshot holding the credential.
	CredentialKey() string
}

// DeviceFlow describes a device authorization grant: the app asks DeviceCodeURL for a code with
// ClientID and Scopes, shows the code to the user, then polls TokenURL until the user approved.
type DeviceFlow struct {
	// ClientID is the public identifier of the application the user authorizes.
	ClientID string
	// DeviceCodeURL hands out the device and user codes.
	DeviceCodeURL string
	// TokenURL exchanges the device code for a token once the user approved.
	TokenURL string
	// Scopes are the OAuth scopes to ask for; empty when the application declares its permissions
	// itself.
	Scopes []string
	// Permissions are those the application is granted, in the words of the service, for the app to
	// show what the user authorizes.
	Permissions []string
	// Key is the key of the credentials of the settings snapshot holding the token.
	Key string
}

// Kind is AuthDeviceFlow.
func (d DeviceFlow) Kind() AuthKind { return AuthDeviceFlow }

// CredentialKey is Key.
func (d DeviceFlow) CredentialKey() string { return d.Key }

// Credential is the secret a connector authenticates with. Only a connector reads it; it prints as
// a placeholder so that it never reaches a log.
type Credential struct {
	secret string
}

// NewCredential wraps secret.
func NewCredential(secret string) Credential {
	return Credential{secret: secret}
}

// CredentialFrom returns the credential of auth found in credentials, those of a settings
// snapshot; a zero Credential when there is none.
func CredentialFrom(credentials map[string]string, auth AuthMethod) Credential {
	return Credential{secret: credentials[auth.CredentialKey()]}
}

// Secret reveals the secret, for the connector sending it to its service.
func (c Credential) Secret() string { return c.secret }

// IsZero reports whether the credential holds no secret.
func (c Credential) IsZero() bool { return c.secret == "" }

// String hides the secret.
func (c Credential) String() string { return "[credential]" }

// GoString hides the secret from %#v.
func (c Credential) GoString() string { return c.String() }

// MarshalText hides the secret from encoders and loggers.
func (c Credential) MarshalText() ([]byte, error) { return []byte(c.String()), nil }
