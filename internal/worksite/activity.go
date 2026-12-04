package worksite

import "time"

// Activity tells what runs in the sites of one provider, such as the commands Colony runs for its
// environments through the queue of the machine. It follows only the sites watched: while none is,
// it reaches nothing, and starts no service.
type Activity interface {
	// Name names the provider whose sites it follows, as its Provider.Name does.
	Name() string
	// Watch starts following what runs in the site name. Each Watch is undone by one Unwatch: a
	// site watched twice is followed until both let it go.
	Watch(name string)
	// Unwatch undoes one Watch of the site name.
	Unwatch(name string)
	// Of returns what runs in the site name as far as the activity knows now: nothing for a site
	// not watched, nor before the activity learned it.
	Of(name string) SiteActivity
	// Subscribe calls fn with the name of each watched site whose activity changed, on a goroutine
	// of the activity, one call at a time; unsubscribe stops the calls.
	Subscribe(fn func(name string)) (unsubscribe func())
}

// SiteActivity is what runs in a site.
type SiteActivity struct {
	// Runs are the runs of the site: those that run, in the order they started, then those that
	// wait, in the order they will start.
	Runs []Run
}

// Run is a command a site runs, or waits to run, through what its provider shares between the
// sites of the machine, such as the queue of Colony.
type Run struct {
	// ID identifies the run with its provider.
	ID string
	// Command is the command, as the provider names it, such as test or lint.
	Command string
	// Waiting tells that the run waits for its turn.
	Waiting bool
	// Place is the place of a waiting run among every run that waits on the machine, from 1; zero
	// for a run that runs.
	Place int
	// Since is when the run started running; zero while it waits, or when unknown.
	Since time.Time
}
