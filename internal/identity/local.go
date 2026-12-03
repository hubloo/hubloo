package identity

import "context"

// localKey is the key of the mark of a request that came through the Unix socket.
type localKey struct{}

// WithLocal returns ctx marked as a request of the user of the Unix socket. Only the handler of the
// socket marks its requests: a request without the mark, from the network listener or from code
// that forgot it, is denied what only that user may do.
func WithLocal(ctx context.Context) context.Context {
	return context.WithValue(ctx, localKey{}, true)
}

// IsLocal tells whether WithLocal marked ctx: what only the user of the socket may do, such as
// importing the history of the terminal, is refused unless it does.
func IsLocal(ctx context.Context) bool {
	local, _ := ctx.Value(localKey{}).(bool)
	return local
}
