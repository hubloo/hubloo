// Package adminctl is `hubloo pair` and `hubloo users`: the commands that administer the service of
// this machine through its Unix socket, for whoever has a shell under its account
// (docs/remote.md).
package adminctl

import (
	"context"
	"errors"
	"fmt"
	"io"
	"strings"
	"time"

	"github.com/spf13/cobra"
	"rsc.io/qr"

	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// PollInterval is how often `hubloo pair` reads where its code stands.
const PollInterval = time.Second

// cancelTimeout bounds the cancellation of a code once the command is interrupted.
const cancelTimeout = 5 * time.Second

// ErrNotPaired is returned when a code ends without pairing anyone.
var ErrNotPaired = errors.New("NOT_PAIRED")

// trust reminds the administrator what pairing someone gives them.
const trust = `Everyone paired with this machine runs agents under its account: those agents can read its
files, the data of the other people and reach this command. Pair only people who trust each other.`

// PairCommand is `hubloo pair`, `hubloo pair <name>` and `hubloo pair --user <name>`: it makes a
// code for a new person, named by their app or by <name>, or for an existing one, shows it, and
// waits until it is used, expires, is cancelled or burnt, reaching the service through the Client
// newClient returns for its socket. Interrupted, it cancels the code.
func PairCommand(newClient func(socket string) Client) *cobra.Command {
	var existing string
	cmd := &cobra.Command{
		Use:   "pair [<name> | --user <name>]",
		Short: "Make a code that pairs a person with this machine",
		Long: "Make a code that pairs a new person with this machine. Without a name, the person is named " +
			"after the first name of their app (maxime, maxime-2…), and a key the machine knows already " +
			"pairs its person again; <name> names them instead. --user gives a key to an existing person " +
			"(`--user default` pairs another device of the owner of this Mac).",
		Args: func(cmd *cobra.Command, args []string) error {
			byUser := cmd.Flags().Changed("user")
			if len(args) > 1 || (len(args) == 1 && byUser) {
				return errors.New("name a new person, or an existing one with --user, not both")
			}
			// An empty --user would otherwise ask for a code without a name.
			if byUser && existing == "" {
				return errors.New("--user needs the name of an existing person")
			}
			return nil
		},
		RunE: func(cmd *cobra.Command, args []string) error {
			cfg, err := config.Load()
			if err != nil {
				return err //nolint:wrapcheck // already says what failed
			}
			return Pair(cmd.Context(), newClient(cfg.SocketPath()), pairingRequest(args, existing), cmd.OutOrStdout(), PollInterval)
		},
	}
	cmd.Flags().StringVar(&existing, "user", "", "give a key to this existing person")
	return cmd
}

// pairingRequest is the code `hubloo pair` asks for: for the existing person existing names, for a
// new person named by the one argument, or, with neither, for a new person named by their app.
func pairingRequest(args []string, existing string) *hubloov1.CreatePairingRequest {
	switch {
	case existing != "":
		return &hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_ExistingUserName{ExistingUserName: existing}}
	case len(args) == 1:
		return &hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_NewUserName{NewUserName: args[0]}}
	default:
		return &hubloov1.CreatePairingRequest{}
	}
}

// Pair makes the code req asks for, writes it to w as text and as a QR code, then reads where it
// stands every interval until it ends. It returns nil once someone paired with it, an error
// wrapping ErrNotPaired once it ends otherwise; when ctx is done, it cancels the code.
func Pair(ctx context.Context, client Client, req *hubloov1.CreatePairingRequest, w io.Writer, interval time.Duration) error {
	created, err := client.CreatePairing(ctx, req)
	if err != nil {
		return fmt.Errorf("make the code: %w", err)
	}
	if err := showCode(w, req, created); err != nil {
		return err
	}
	codeID := created.GetPairing().GetCodeId()
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return cancel(ctx, client, codeID, w)
		case <-ticker.C:
		}
		got, err := client.GetPairing(ctx, codeID)
		if ctx.Err() != nil {
			return cancel(ctx, client, codeID, w)
		}
		if err != nil {
			return fmt.Errorf("read the code: %w", err)
		}
		if got.GetState() != hubloov1.PairingState_PAIRING_STATE_PENDING {
			return ended(w, got)
		}
	}
}

// showCode writes the code of created, its QR code and what the administrator should know.
func showCode(w io.Writer, req *hubloov1.CreatePairingRequest, created *hubloov1.CreatePairingResponse) error {
	code, err := qr.Encode(created.GetCode(), qr.L)
	if err != nil {
		return fmt.Errorf("draw the code: %w", err)
	}
	var who string
	switch {
	case req.GetExistingUserName() != "":
		who = "a new key for " + req.GetExistingUserName()
	case req.GetNewUserName() != "":
		who = "a new person named " + req.GetNewUserName()
	default:
		who = "a new person, named by their app"
	}
	expiry := created.GetPairing().GetExpireTime().AsTime().Local().Format("15:04")
	_, err = fmt.Fprintf(w, "%s\n\nPairing code for %s, valid once until %s:\n\n%s\n\n%s\nIn the app: Settings, Machines, Add a machine. Waiting; Ctrl-C cancels the code.\n",
		trust, who, expiry, created.GetCode(), drawQR(code))
	if err != nil {
		return fmt.Errorf("write the code: %w", err)
	}
	return nil
}

// ended writes how a code ended, and returns ErrNotPaired unless someone paired with it.
func ended(w io.Writer, got *hubloov1.Pairing) error {
	var why string
	switch got.GetState() {
	case hubloov1.PairingState_PAIRING_STATE_USED:
		if got.GetUser().GetId() == "" {
			why = "the code was used, but the service refused the key (its logs say why)"
			break
		}
		if _, err := fmt.Fprintf(w, "Paired: %s (%s).\n", got.GetUser().GetName(), got.GetUser().GetId()); err != nil {
			return fmt.Errorf("write the pairing: %w", err)
		}
		return nil
	case hubloov1.PairingState_PAIRING_STATE_EXPIRED:
		why = "the code expired unused"
	case hubloov1.PairingState_PAIRING_STATE_CANCELLED:
		why = "the code was cancelled"
	case hubloov1.PairingState_PAIRING_STATE_BURNT:
		why = "the code was burnt after too many wrong proofs"
	case hubloov1.PairingState_PAIRING_STATE_PENDING, hubloov1.PairingState_PAIRING_STATE_UNSPECIFIED:
		why = "the code ended in a state this command does not know"
	default:
		why = "the code ended in a state this command does not know"
	}
	return fmt.Errorf("%s: %w", why, ErrNotPaired)
}

// cancel cancels the code once the command is interrupted, and tells how it ended when it was no
// longer pending.
func cancel(ctx context.Context, client Client, codeID string, w io.Writer) error {
	cancelCtx, done := context.WithTimeout(context.WithoutCancel(ctx), cancelTimeout)
	defer done()
	err := client.CancelPairing(cancelCtx, codeID)
	var apiErr *APIError
	if errors.As(err, &apiErr) && apiErr.Code == "PAIRING_NOT_PENDING" {
		got, err := client.GetPairing(cancelCtx, codeID)
		if err != nil {
			return fmt.Errorf("read the code: %w", err)
		}
		return ended(w, got)
	}
	if err != nil {
		return fmt.Errorf("cancel the code: %w", err)
	}
	return fmt.Errorf("interrupted, the code is cancelled: %w", ErrNotPaired)
}

// drawQR draws code for a terminal, two rows of modules per line, white on black whatever the
// colors of the terminal, with the quiet zone readers need around it.
func drawQR(code *qr.Code) string {
	const quiet = 2
	black := func(x, y int) bool { return code.Black(x-quiet, y-quiet) }
	var b strings.Builder
	side := code.Size + 2*quiet
	for y := 0; y < side; y += 2 {
		b.WriteString("\x1b[97;40m")
		for x := range side {
			top, bottom := !black(x, y), !black(x, y+1) && y+1 < side
			switch {
			case top && bottom:
				b.WriteString("█")
			case top:
				b.WriteString("▀")
			case bottom:
				b.WriteString("▄")
			default:
				b.WriteString(" ")
			}
		}
		b.WriteString("\x1b[0m\n")
	}
	return b.String()
}
