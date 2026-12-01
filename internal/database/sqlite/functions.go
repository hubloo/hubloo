package sqlite

import (
	"fmt"

	"github.com/ncruces/go-sqlite3"
	"google.golang.org/protobuf/encoding/protowire"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// agentField is the number of the field of an encoded item that names its agent.
var agentField = (&hubloov1.Item{}).ProtoReflect().Descriptor().Fields().ByName("agent_id").Number()

// registerFunctions gives a connection the SQL functions the queries call. item_agent(content) is
// the agent of the item that the content column of items encodes: empty for the session's own
// agent, as for a content that does not decode, the identifier of its sub-agent otherwise. The
// agent_id column holds the same once the backfill of the agents has reached the session; a query
// reads this for the sessions it has not reached yet.
func registerFunctions(c *sqlite3.Conn) error {
	if err := c.CreateFunction("item_agent", 1, sqlite3.DETERMINISTIC|sqlite3.INNOCUOUS,
		func(ctx sqlite3.Context, arg ...sqlite3.Value) {
			ctx.ResultText(agentOf(arg[0].RawBlob()))
		}); err != nil {
		return fmt.Errorf("register item_agent: %w", err)
	}
	return nil
}

// agentOf reads the agent of an encoded item without decoding the rest of it, which for the output
// of a tool may weigh hundreds of kilobytes. The last value of the field wins, as when the whole
// item is decoded.
func agentOf(content []byte) string {
	agent := ""
	for len(content) > 0 {
		number, kind, n := protowire.ConsumeTag(content)
		if n < 0 {
			return ""
		}
		content = content[n:]
		if number == agentField && kind == protowire.BytesType {
			value, m := protowire.ConsumeBytes(content)
			if m < 0 {
				return ""
			}
			agent, content = string(value), content[m:]
			continue
		}
		m := protowire.ConsumeFieldValue(number, kind, content)
		if m < 0 {
			return ""
		}
		content = content[m:]
	}
	return agent
}
