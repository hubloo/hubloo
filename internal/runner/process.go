package runner

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"sync"
	"syscall"
	"time"

	"github.com/rs/zerolog"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/config"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	"github.com/hubloo/hubloo/internal/userenv"
	"github.com/hubloo/hubloo/pkg/kit/frame"
)

const (
	// stopGrace is how long Stop lets the agent finish what it was given before killing it.
	stopGrace = 10 * time.Second
	// eventBuffer lets the runner write a burst of events while the session catches up.
	eventBuffer = 64
	// maxStderrLine bounds a line of stderr in the logs.
	maxStderrLine = 4096
	// maxStderrBlock bounds the text of a burst of stderr kept in the stderr file when the
	// configuration asks for it: the lines from the first one past it are counted, not kept.
	maxStderrBlock = 8192
	// maxStderrFile is the size past which the stderr file is moved aside.
	maxStderrFile = 1 << 20
	// stderrQuiet is how long stderr stays silent before the lines written until then are logged
	// together.
	stderrQuiet = 100 * time.Millisecond
	// stderrMaxDelay bounds how long a line of stderr waits to be logged when stderr never goes
	// quiet.
	stderrMaxDelay = time.Second
	// scanInterval is how often the processes of the runners are recorded.
	scanInterval = 2 * time.Second
)

// Options tune the launcher; a zero field takes its default.
type Options struct {
	// Grace is how long Stop lets the agent finish what it was given before killing it.
	Grace time.Duration
	// StderrQuiet is how long stderr stays silent before the lines written until then are logged
	// together.
	StderrQuiet time.Duration
	// StderrMaxDelay bounds how long a line of stderr waits to be logged when stderr never goes
	// quiet.
	StderrMaxDelay time.Duration
	// StderrFileMax is the size past which the stderr file is moved aside.
	StderrFileMax int64
	// ScanInterval is how often the processes of the runners are recorded, for those an agent
	// killed before its runner leaves behind.
	ScanInterval time.Duration
}

func (o Options) withDefaults() Options {
	if o.Grace <= 0 {
		o.Grace = stopGrace
	}
	if o.StderrQuiet <= 0 {
		o.StderrQuiet = stderrQuiet
	}
	if o.StderrMaxDelay <= 0 {
		o.StderrMaxDelay = stderrMaxDelay
	}
	if o.StderrFileMax <= 0 {
		o.StderrFileMax = maxStderrFile
	}
	if o.ScanInterval <= 0 {
		o.ScanInterval = scanInterval
	}
	return o
}

type processLauncher struct {
	locator Locator
	env     userenv.Environment
	log     zerolog.Logger
	opts    Options
	// stderrFile keeps the text of stderr; nil, only its size is logged.
	stderrFile *stderrFile
	// watch records the processes of the runners.
	watch *watch
}

// NewLauncher returns the Launcher running the runner the locator finds in the environment of the
// user, which the agent inherits; the configuration tells whether the text the runner writes on
// stderr is kept in the stderr file of its data directory.
func NewLauncher(cfg config.Config, locator Locator, env userenv.Environment, log zerolog.Logger) Launcher {
	return NewLauncherWithOptions(cfg, locator, env, log, Options{})
}

// NewLauncherWithOptions is NewLauncher tuned by opts.
func NewLauncherWithOptions(cfg config.Config, locator Locator, env userenv.Environment, log zerolog.Logger, opts Options) Launcher {
	l := &processLauncher{locator: locator, env: env, log: log, opts: opts.withDefaults()}
	l.watch = &watch{interval: l.opts.ScanInterval, lineages: map[*lineage]bool{}}
	if cfg.DebugRunner {
		l.stderrFile = &stderrFile{path: cfg.RunnerStderrPath(), max: l.opts.StderrFileMax}
	}
	return l
}

func (l *processLauncher) Launch(ctx context.Context, start *runnerv1.Start) (Process, error) {
	path, err := l.locator.Locate(ctx)
	if err != nil {
		return nil, err
	}
	// The environment of the user, under the variables of the session the runner sets on top.
	env := l.env.Environ(ctx)
	first, err := encode(&runnerv1.Command{Command: &runnerv1.Command_Start{Start: start}})
	if err != nil {
		return nil, err
	}
	pipes, err := openPipes()
	if err != nil {
		return nil, err
	}
	defer pipes.closeChildEnds()

	cmd := exec.CommandContext(ctx, path) //nolint:gosec // the runner the locator found
	cmd.Env = env
	cmd.Stdin, cmd.Stdout, cmd.Stderr = pipes.stdinRead, pipes.stdoutWrite, pipes.stderrWrite
	// Its own process group, so that killing the group also kills the agent it spawned.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := cmd.Start(); err != nil {
		pipes.closeParentEnds()
		return nil, fmt.Errorf("start the runner %s: %w", path, err)
	}
	p := &process{
		pid:         cmd.Process.Pid,
		lineage:     newLineage(cmd.Process.Pid, startOf(cmd.Process.Pid)),
		stdin:       pipes.stdinWrite,
		log:         l.log.With().Int("pid", cmd.Process.Pid).Logger(),
		grace:       l.opts.Grace,
		stderrQuiet: l.opts.StderrQuiet,
		stderrDelay: l.opts.StderrMaxDelay,
		stderrFile:  l.stderrFile,
		events:      make(chan *runnerv1.Event, eventBuffer),
		writing:     make(chan struct{}, 1),
		exited:      make(chan struct{}),
		done:        make(chan struct{}),
	}
	l.watch.add(p.lineage)
	// exec.CommandContext only kills the runner itself when ctx is done; its children go too.
	stopKilling := context.AfterFunc(ctx, p.kill)
	var readers sync.WaitGroup
	readers.Go(func() { p.readEvents(pipes.stdoutRead) })
	readers.Go(func() { p.logStderr(pipes.stderrRead) })
	go func() {
		p.waitErr = cmd.Wait()
		stopKilling()
		l.watch.remove(p.lineage)
		// Whatever the runner left behind in its group goes with it, whether it holds the pipes
		// or not. The group ID cannot be reused while one of its members lives; once the group is
		// empty, a new process taking that ID in the instant before the kill is a risk accepted
		// here: waiting for the exit without reaping (waitid with WNOWAIT) is unreliable on macOS.
		// A runner that crashed or was killed takes along what it started that left the group;
		// one that exited leaves it to the cleanup of its agent, as a stop does.
		if p.waitErr != nil {
			p.kill()
		} else {
			p.killGroup()
		}
		close(p.exited)
		p.closeStdin()
		readers.Wait()
		close(p.done)
	}()
	if err := p.write(ctx, first); err != nil {
		p.kill()
		return nil, fmt.Errorf("give the runner its start: %w", err)
	}
	p.log.Debug().Str("path", path).Msg("runner started")
	return p, nil
}

type process struct {
	pid int
	// lineage records the processes the runner started.
	lineage *lineage
	log     zerolog.Logger
	grace   time.Duration
	// stderrQuiet and stderrDelay group the lines of stderr into bursts.
	stderrQuiet time.Duration
	stderrDelay time.Duration
	// stderrFile keeps the text of stderr; nil, it is dropped.
	stderrFile *stderrFile

	// writing holds one token: the writer that took it writes the next frame.
	writing   chan struct{}
	stdin     *os.File
	closeOnce sync.Once

	events  chan *runnerv1.Event
	exited  chan struct{}
	done    chan struct{}
	waitErr error
}

func (p *process) Events() <-chan *runnerv1.Event { return p.events }

func (p *process) Done() <-chan struct{} { return p.done }

func (p *process) Wait() error {
	<-p.done
	if p.waitErr != nil {
		return fmt.Errorf("the runner exited: %w", p.waitErr)
	}
	return nil
}

func (p *process) Send(ctx context.Context, cmd *runnerv1.Command) error {
	data, err := encode(cmd)
	if err != nil {
		return err
	}
	return p.write(ctx, data)
}

func (p *process) Stop(ctx context.Context) error {
	// The deadline is armed before anything that can block, so that a runner that reads nothing
	// more is killed all the same.
	go p.killUnlessExited(ctx)
	sendCtx, cancel := context.WithTimeout(ctx, p.grace)
	err := p.Send(sendCtx, &runnerv1.Command{Command: &runnerv1.Command_Stop{Stop: &runnerv1.Stop{}}})
	cancel()
	if err != nil && !errors.Is(err, ErrExited) {
		p.log.Warn().Err(err).Msg("ask the runner to stop")
	}
	// The runner reads its commands until stdin ends: closing it lets the runner exit once the
	// agent has stopped.
	p.closeStdin()
	<-p.exited
	return nil
}

// killUnlessExited kills the runner when it has not exited after the grace period or once ctx is
// done.
func (p *process) killUnlessExited(ctx context.Context) {
	grace := time.NewTimer(p.grace)
	defer grace.Stop()
	select {
	case <-p.exited:
		return
	case <-grace.C:
		p.log.Warn().Msg("the runner did not stop in time: killing it")
	case <-ctx.Done():
		p.log.Warn().Msg("stopping the runner was cancelled: killing it")
	}
	p.kill()
}

// write writes a whole frame to stdin, or nothing when ctx is done before the runner reads it.
func (p *process) write(ctx context.Context, data []byte) error {
	select {
	case p.writing <- struct{}{}:
	case <-p.exited:
		return ErrExited
	case <-ctx.Done():
		return fmt.Errorf("write a command to the runner: %w", ctx.Err())
	}
	defer func() { <-p.writing }()
	select {
	case <-p.exited:
		return ErrExited
	default:
	}
	if err := ctx.Err(); err != nil {
		return fmt.Errorf("write a command to the runner: %w", err)
	}
	// A deadline in the past wakes up the blocked write when ctx is done.
	expired := make(chan struct{})
	stop := context.AfterFunc(ctx, func() {
		_ = p.stdin.SetWriteDeadline(time.Unix(1, 0))
		close(expired)
	})
	n, err := p.stdin.Write(data)
	if !stop() {
		<-expired
		_ = p.stdin.SetWriteDeadline(time.Time{})
	}
	if err == nil {
		return nil
	}
	if n > 0 {
		// Half a frame leaves the runner unable to find the next one: it cannot be used anymore.
		p.log.Warn().Msg("a command was cut short: killing the runner")
		p.kill()
	}
	if ctx.Err() != nil {
		return fmt.Errorf("write a command to the runner: %w", ctx.Err())
	}
	if errors.Is(err, syscall.EPIPE) || errors.Is(err, os.ErrClosed) {
		return fmt.Errorf("write a command to the runner: %w", ErrExited)
	}
	return fmt.Errorf("write a command to the runner: %w", err)
}

// closeStdin closes stdin without waiting for the writer: closing the file wakes up a write
// blocked on a runner that reads nothing more.
func (p *process) closeStdin() {
	p.closeOnce.Do(func() { _ = p.stdin.Close() })
}

// kill ends a runner that crashed, was killed, or does not end as it is asked to: it kills its
// process group, the runner and the agent it spawned, and what they started that left the group,
// such as the commands Claude Code runs in a session of their own, which it stops as it exits but
// not when it is killed. The processes are recorded once more first, while the agent may still be
// alive to be their parent.
func (p *process) kill() {
	table := p.record()
	p.killGroup()
	p.killLineage(table)
}

// killGroup kills the process group of the runner: the runner and the agent it spawned.
func (p *process) killGroup() {
	if err := syscall.Kill(-p.pid, syscall.SIGKILL); err != nil && !errors.Is(err, syscall.ESRCH) {
		p.log.Warn().Err(err).Msg("kill the runner")
	}
}

// record records the processes of the runner as they stand, and returns the table it read them
// from; nil when the processes cannot be listed.
func (p *process) record() map[int]proc {
	table, err := processes()
	if err != nil {
		p.log.Warn().Err(err).Msg("list the processes of the runner")
		return nil
	}
	p.lineage.observe(table)
	return table
}

// killLineage kills what the runner started and recorded, as table lists it.
func (p *process) killLineage(table map[int]proc) {
	if table == nil {
		return
	}
	if killed := p.lineage.kill(table); killed > 0 {
		p.log.Info().Int("count", killed).Msg("killed what the runner left running")
	}
}

func (p *process) readEvents(stdout *os.File) {
	defer close(p.events)
	defer func() { _ = stdout.Close() }()
	for {
		payload, err := frame.Read(stdout)
		if errors.Is(err, io.EOF) {
			return
		}
		if err != nil {
			p.protocolError(err)
			return
		}
		event := &runnerv1.Event{}
		if err := proto.Unmarshal(payload, event); err != nil {
			p.protocolError(err)
			return
		}
		if event.GetExited().GetAgentKilled() {
			// The agent died without stopping its commands, and its runner exits as it should.
			p.killLineage(p.record())
		}
		p.events <- event
	}
}

// protocolError kills a runner that wrote something the service cannot read: it speaks another
// protocol, and nothing it says next can be trusted.
func (p *process) protocolError(err error) {
	p.log.Error().Err(fmt.Errorf("%w: %w", ErrProtocol, err)).Msg("read the events of the runner")
	select {
	case <-p.exited:
		// The runner is already reaped: its group is the business of the waiter.
	default:
		p.kill()
	}
}

// logStderr logs the lines the runner writes on stderr, each burst as one entry. stderr can hold
// anything, a prompt included, so an entry gives the size of the burst and never its text, which
// goes to the stderr file when the configuration asks for it. The entries are debug, since an SDK warns on stderr about what is
// expected; the last burst is a warning when the runner exits on a failure or a signal, as it then
// tells why, even when it was logged already.
func (p *process) logStderr(stderr *os.File) {
	lines := make(chan string)
	go func() {
		defer close(lines)
		defer func() { _ = stderr.Close() }()
		readLines(stderr, lines)
	}()
	var block, last stderrBlock
	flush := time.NewTimer(p.stderrQuiet)
	flush.Stop()
	for {
		select {
		case line, ok := <-lines:
			if !ok {
				// stderr ends when the runner exits: whether it failed is known once it is reaped.
				<-p.exited
				crash := p.waitErr != nil
				p.keepBlock(block)
				if block.empty() && crash {
					block = last
				}
				p.logBlock(block, crash)
				return
			}
			if block.empty() {
				block.started = time.Now()
			}
			block.add(line, p.stderrFile != nil)
			flush.Reset(min(p.stderrQuiet, time.Until(block.started.Add(p.stderrDelay))))
		case <-flush.C:
			p.keepBlock(block)
			p.logBlock(block, false)
			last, block = block, stderrBlock{}
		}
	}
}

// logBlock logs block as one entry, a warning when crash.
func (p *process) logBlock(block stderrBlock, crash bool) {
	if block.empty() {
		return
	}
	entry := p.log.Debug()
	if crash {
		entry = p.log.Warn()
	}
	entry.Int("lines", block.lines).Int("bytes", block.bytes).Msg("runner stderr")
}

// keepBlock writes the text of block to the stderr file, when there is one.
func (p *process) keepBlock(block stderrBlock) {
	if p.stderrFile == nil || block.empty() {
		return
	}
	if err := p.stderrFile.write(p.pid, block); err != nil {
		p.log.Warn().Err(err).Msg("keep the stderr of the runner")
	}
}

// stderrBlock is a burst of stderr: its size, and its text when it is kept, bounded by
// maxStderrBlock.
type stderrBlock struct {
	lines   int
	bytes   int
	text    []string
	kept    int
	dropped int
	started time.Time
}

func (b *stderrBlock) empty() bool {
	return b.lines == 0
}

// add counts line, and keeps its text when keep, until a line does not fit: the next ones are
// dropped too, so that the text kept never skips a line.
func (b *stderrBlock) add(line string, keep bool) {
	b.lines++
	b.bytes += len(line)
	if !keep {
		return
	}
	if b.dropped > 0 || b.kept+len(line) > maxStderrBlock {
		b.dropped++
		return
	}
	b.text = append(b.text, line)
	b.kept += len(line) + 1
}

// readLines sends the lines of stderr that hold text to lines, each cut to maxStderrLine, until
// stderr ends.
func readLines(stderr io.Reader, lines chan<- string) {
	reader := bufio.NewReaderSize(stderr, maxStderrLine)
	skipping := false
	for {
		line, err := reader.ReadSlice('\n')
		if text := bytes.TrimRight(line, "\r\n"); len(text) > 0 && !skipping {
			lines <- string(text)
		}
		// The rest of a line longer than the buffer is dropped.
		skipping = errors.Is(err, bufio.ErrBufferFull)
		if err != nil && !skipping {
			return
		}
	}
}

func encode(cmd *runnerv1.Command) ([]byte, error) {
	payload, err := proto.Marshal(cmd)
	if err != nil {
		return nil, fmt.Errorf("encode a command for the runner: %w", err)
	}
	return frame.Encode(payload) //nolint:wrapcheck // already says what failed
}

// pipes are the stdin, stdout and stderr of a runner. They are os.Pipe rather than the pipes of
// exec.Cmd so that waiting for the runner never closes a pipe still being read, and so that a
// write to stdin can be given up through a deadline.
type pipes struct {
	stdinRead, stdinWrite   *os.File
	stdoutRead, stdoutWrite *os.File
	stderrRead, stderrWrite *os.File
}

func openPipes() (*pipes, error) {
	var p pipes
	var err error
	if p.stdinRead, p.stdinWrite, err = os.Pipe(); err != nil {
		return nil, fmt.Errorf("open the stdin of the runner: %w", err)
	}
	if p.stdoutRead, p.stdoutWrite, err = os.Pipe(); err != nil {
		p.closeChildEnds()
		p.closeParentEnds()
		return nil, fmt.Errorf("open the stdout of the runner: %w", err)
	}
	if p.stderrRead, p.stderrWrite, err = os.Pipe(); err != nil {
		p.closeChildEnds()
		p.closeParentEnds()
		return nil, fmt.Errorf("open the stderr of the runner: %w", err)
	}
	return &p, nil
}

// closeChildEnds closes the ends the runner holds; the service keeps none open, so that it sees
// the end of stdout and stderr when the runner exits.
func (p *pipes) closeChildEnds() {
	closeAll(p.stdinRead, p.stdoutWrite, p.stderrWrite)
}

func (p *pipes) closeParentEnds() {
	closeAll(p.stdinWrite, p.stdoutRead, p.stderrRead)
}

func closeAll(files ...*os.File) {
	for _, f := range files {
		if f != nil {
			_ = f.Close()
		}
	}
}
