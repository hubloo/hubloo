// Package tail is `hubloo events`: it follows the stream of the service of this machine and prints
// each frame in clear, for a developer, with the secrets of the settings redacted.
package tail

import (
	"context"
	"errors"
	"fmt"
	"io"

	"github.com/spf13/cobra"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
)

// FromNow subscribes from the cursor the service says hello with: only the events to come.
const FromNow = -1

// Source follows the stream of a service.
type Source interface {
	// Watch opens the stream, subscribes after the sequence after (FromNow for the events to
	// come), and gives fn every frame, the Hello first, until ctx is done, the stream ends or fn
	// fails.
	Watch(ctx context.Context, after int64, fn func(*hubloov1.ServerFrame) error) error
	// Address names where the stream is read, for the messages.
	Address() string
}

var printOptions = protojson.MarshalOptions{UseProtoNames: true}

// Format returns a frame as one line of JSON, the settings of a session redacted.
func Format(frame *hubloov1.ServerFrame) (string, error) {
	if s := frame.GetEvent().GetSession(); s != nil {
		frame = proto.CloneOf(frame)
		frame.GetEvent().GetSession().Settings = session.RedactSettings(s.GetSettings())
	}
	line, err := printOptions.Marshal(frame)
	if err != nil {
		return "", fmt.Errorf("encode a frame: %w", err)
	}
	return string(line), nil
}

// Print writes every frame source gives to w, one per line.
func Print(ctx context.Context, source Source, after int64, w io.Writer) error {
	err := source.Watch(ctx, after, func(frame *hubloov1.ServerFrame) error {
		line, err := Format(frame)
		if err != nil {
			return err
		}
		if _, err := fmt.Fprintln(w, line); err != nil {
			return fmt.Errorf("write a frame: %w", err)
		}
		return nil
	})
	if errors.Is(err, context.Canceled) && ctx.Err() != nil {
		// Interrupted by the developer: the end of a session of the command, not a failure.
		return nil //nolint:nilerr // the cancellation the caller asked for
	}
	return err
}

// Command is `hubloo events`: it prints the frames of the stream of the service of this machine,
// reached by the Source newSource returns for its socket.
func Command(newSource func(socket string) Source) *cobra.Command {
	var after int64
	cmd := &cobra.Command{
		Use:   "events",
		Short: "Print the events of the service as they happen (for development)",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			cfg, err := config.Load()
			if err != nil {
				return err //nolint:wrapcheck // already says what failed
			}
			return Print(cmd.Context(), newSource(cfg.SocketPath()), after, cmd.OutOrStdout())
		},
	}
	cmd.Flags().Int64Var(&after, "after", FromNow, "replay the events after this sequence; 0 replays them all")
	return cmd
}
