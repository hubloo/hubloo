package adminctl

import (
	"context"
	"errors"
	"fmt"
	"io"
	"text/tabwriter"
	"time"

	"github.com/spf13/cobra"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// ErrNoSuchPerson is returned when no person goes by the name given.
var ErrNoSuchPerson = errors.New("NO_SUCH_PERSON")

// UsersCommand is `hubloo users`, which lists the people of the service with their keys, and
// `hubloo users remove <name>`, reaching the service through the Client newClient returns for its
// socket.
func UsersCommand(newClient func(socket string) Client) *cobra.Command {
	client := func() (Client, error) {
		cfg, err := config.Load()
		if err != nil {
			return nil, err //nolint:wrapcheck // already says what failed
		}
		return newClient(cfg.SocketPath()), nil
	}
	cmd := &cobra.Command{
		Use:   "users",
		Short: "List the people paired with this machine",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			c, err := client()
			if err != nil {
				return err
			}
			return ListUsers(cmd.Context(), c, cmd.OutOrStdout())
		},
	}
	cmd.AddCommand(&cobra.Command{
		Use:   "remove <name>",
		Short: "Remove a person: their keys, their sessions and their data",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := client()
			if err != nil {
				return err
			}
			return RemoveUser(cmd.Context(), c, args[0], cmd.OutOrStdout())
		},
	})
	return cmd
}

// ListUsers writes the people of the service to w, one line per key: name, key id, when the key
// was added and when it last signed a request.
func ListUsers(ctx context.Context, client Client, w io.Writer) error {
	people, err := client.ListUsers(ctx)
	if err != nil {
		return fmt.Errorf("list the people: %w", err)
	}
	tw := tabwriter.NewWriter(w, 0, 0, 2, ' ', 0)
	_, _ = fmt.Fprintln(tw, "NAME\tKEY\tADDED\tLAST REQUEST")
	for _, person := range people {
		name := person.GetUser().GetName()
		if len(person.GetKeys()) == 0 {
			_, _ = fmt.Fprintf(tw, "%s\t-\t\t\n", name)
		}
		for _, key := range person.GetKeys() {
			_, _ = fmt.Fprintf(tw, "%s\t%s\t%s\t%s\n", name, key.GetKeyId(), when(key.GetCreateTime()), when(key.GetLastUsedTime()))
			name = ""
		}
	}
	if err := tw.Flush(); err != nil {
		return fmt.Errorf("write the people: %w", err)
	}
	return nil
}

// when is a time of the API as the list shows it, in the local time of the machine.
func when(t *timestamppb.Timestamp) string {
	if t == nil {
		return "never"
	}
	return t.AsTime().In(time.Local).Format("2006-01-02 15:04")
}

// RemoveUser removes the person named name and writes what it did to w.
func RemoveUser(ctx context.Context, client Client, name string, w io.Writer) error {
	people, err := client.ListUsers(ctx)
	if err != nil {
		return fmt.Errorf("list the people: %w", err)
	}
	var found *hubloov1.User
	for _, person := range people {
		if person.GetUser().GetName() == name {
			found = person.GetUser()
		}
	}
	if found == nil {
		return fmt.Errorf("nobody is named %q: %w", name, ErrNoSuchPerson)
	}
	if err := client.RemoveUser(ctx, found.GetId()); err != nil {
		return fmt.Errorf("remove %s: %w", name, err)
	}
	if _, err := fmt.Fprintf(w, "Removed %s: their keys, their sessions and their data are gone.\n", name); err != nil {
		return fmt.Errorf("write the removal: %w", err)
	}
	return nil
}
