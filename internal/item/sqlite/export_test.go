package sqlite

// PageQuery exposes pageQuery to the tests of its query plans.
var PageQuery = pageQuery

// NextAgentsPending exposes nextAgentsPending to the tests of the order of the backfill.
var NextAgentsPending = nextAgentsPending

// NewLogged exposes newLogged to the tests of what the repository logs.
var NewLogged = newLogged
