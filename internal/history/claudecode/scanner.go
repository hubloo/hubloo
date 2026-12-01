package claudecode

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// scanner keeps what the watcher last saw of the projects folder, so that a look reads again only
// what may have changed. The modification time of a folder moves when an entry is added to it or
// removed, never when a file in it grows: a look stats every folder and lists again only those
// that moved, which finds the new conversations and sub-agents, and stats the files of the
// conversations written within the recent window, which finds them growing. A conversation left
// alone longer that grows again, resumed, is found by the next sweep, which scans everything.
type scanner struct {
	dir    string
	recent time.Duration
	now    func() time.Time

	// listed is the modification time of the projects folder when it was last listed; zero
	// until it is.
	listed   time.Time
	projects map[string]*projectScan
	// at is when the last look started, and latest when the conversations it saw were last
	// written.
	at     time.Time
	latest time.Time
}

// projectScan is what the scanner saw of a project folder.
type projectScan struct {
	// listed is the modification time of the folder when it was last listed; zero until it is.
	listed time.Time
	convs  map[string]*convScan
}

// convScan is what the scanner saw of a conversation.
type convScan struct {
	files convFiles
	// session tells whether the conversation had a session folder when its sub-agents were
	// listed, and folders holds that folder and those of its sub-agents, by their modification
	// time then.
	session bool
	folders map[string]time.Time
	// at is when its sub-agents were last listed.
	at time.Time
}

// found is what a look found, by the paths of the main files of the conversations, in order.
type found struct {
	created  []string
	appended []string
}

func newScanner(opts Options) *scanner {
	return &scanner{dir: opts.Dir, recent: opts.RecentWindow, now: opts.Now, projects: map[string]*projectScan{}}
}

// look reads again what may have changed since the last look, and the conversations of force
// whatever their age, and returns what changed. A missing projects folder holds no conversation; a
// folder that cannot be read is left as it was last seen.
func (s *scanner) look(force map[string]bool) (found, error) {
	var f found
	s.at, s.latest = s.now(), time.Time{}
	info, err := os.Stat(s.dir)
	if errors.Is(err, fs.ErrNotExist) {
		s.listed, s.projects = time.Time{}, map[string]*projectScan{}
		return f, nil
	}
	if err != nil {
		return f, fmt.Errorf("inspect the projects folder: %w", err)
	}
	if !info.ModTime().Equal(s.listed) {
		if err := s.listRoot(info.ModTime()); err != nil {
			return f, err
		}
	}
	for dir, p := range s.projects {
		s.lookProject(dir, p, force, &f)
	}
	sort.Strings(f.created)
	sort.Strings(f.appended)
	return f, nil
}

// listRoot lists the projects folder again: the projects gone are forgotten, the new ones are
// listed by the look.
func (s *scanner) listRoot(at time.Time) error {
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		return fmt.Errorf("read the projects folder: %w", err)
	}
	s.listed = settled(s.at, at)
	present := make(map[string]bool, len(entries))
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		dir := filepath.Join(s.dir, entry.Name())
		present[dir] = true
		if s.projects[dir] == nil {
			s.projects[dir] = &projectScan{convs: map[string]*convScan{}}
		}
	}
	for dir := range s.projects {
		if !present[dir] {
			delete(s.projects, dir)
		}
	}
	return nil
}

// lookProject looks at a project folder, listed again when it moved, and at each of its
// conversations, read again when one of its folders moved, when it is recent or forced.
func (s *scanner) lookProject(dir string, p *projectScan, force map[string]bool, f *found) {
	info, err := os.Stat(dir)
	if errors.Is(err, fs.ErrNotExist) {
		delete(s.projects, dir)
		return
	}
	var fresh map[string]bool
	if err == nil && !info.ModTime().Equal(p.listed) {
		fresh = s.listProject(dir, p, info.ModTime(), f)
	}
	for path, c := range p.convs {
		switch {
		case fresh[path]:
		case c.moved():
			s.refresh(p, path, c, true, f)
		case force[path] || s.at.Sub(c.files.writtenAt()) < s.recent:
			s.refresh(p, path, c, false, f)
		default:
			s.note(c)
		}
	}
}

// listProject lists a project folder again and returns the conversations it read: the new ones,
// found created, and those whose session folder appeared or vanished, their sub-agents listed
// again. The conversations gone are forgotten. A folder that cannot be listed is left as it was.
func (s *scanner) listProject(dir string, p *projectScan, at time.Time, f *found) map[string]bool {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	p.listed = settled(s.at, at)
	folders := map[string]bool{}
	for _, entry := range entries {
		if entry.IsDir() {
			folders[entry.Name()] = true
		}
	}
	present := map[string]bool{}
	fresh := map[string]bool{}
	for _, entry := range entries {
		if !entry.Type().IsRegular() || !strings.HasSuffix(entry.Name(), extension) {
			continue
		}
		path := filepath.Join(dir, entry.Name())
		present[path] = true
		if c, ok := p.convs[path]; ok {
			if folders[conversationID(path)] != c.session {
				s.refresh(p, path, c, true, f)
				fresh[path] = true
			}
			continue
		}
		info, err := entry.Info()
		if err != nil {
			continue
		}
		c := &convScan{files: convFiles{main: stateOf(info)}}
		if folders[conversationID(path)] {
			c.listAgents(path, &c.files, s.at)
		}
		p.convs[path] = c
		fresh[path] = true
		f.created = append(f.created, path)
		s.note(c)
	}
	for path := range p.convs {
		if !present[path] {
			delete(p.convs, path)
		}
	}
	return fresh
}

// refresh stats the files of a conversation again, its sub-agents listed again when relist is
// set or a file of theirs is gone, and finds it appended when it changed. A conversation whose
// main file is gone is forgotten.
func (s *scanner) refresh(p *projectScan, path string, c *convScan, relist bool, f *found) {
	info, err := os.Lstat(path)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			delete(p.convs, path)
		}
		return
	}
	files := convFiles{main: stateOf(info)}
	if relist || !c.statAgents(&files) {
		files.agents, files.paths = nil, nil
		c.listAgents(path, &files, s.at)
	}
	if files.differs(c.files) {
		f.appended = append(f.appended, path)
	}
	c.files = files
	s.note(c)
}

// note counts the conversation among those the look saw.
func (s *scanner) note(c *convScan) {
	if at := c.files.writtenAt(); at.After(s.latest) {
		s.latest = at
	}
}

// has tells whether the last look saw the conversation in path.
func (s *scanner) has(path string) bool {
	p := s.projects[filepath.Dir(path)]
	return p != nil && p.convs[path] != nil
}

// sweep scans the whole projects folder again, whatever moved, and returns what changed since
// the last look: the safety net of the looks, which trust the modification times of the folders.
func (s *scanner) sweep() (found, error) {
	fresh := &scanner{dir: s.dir, recent: s.recent, now: s.now, projects: map[string]*projectScan{}}
	if _, err := fresh.look(nil); err != nil {
		return found{}, err
	}
	var f found
	for dir, p := range fresh.projects {
		before := s.projects[dir]
		for path, c := range p.convs {
			switch previous := before.conv(path); {
			case previous == nil:
				f.created = append(f.created, path)
			case c.files.differs(previous.files):
				f.appended = append(f.appended, path)
			}
		}
	}
	sort.Strings(f.created)
	sort.Strings(f.appended)
	*s = *fresh
	return f, nil
}

// conv returns the conversation in path of the project, nil when it holds none.
func (p *projectScan) conv(path string) *convScan {
	if p == nil {
		return nil
	}
	return p.convs[path]
}

// listAgents lists the sub-agents of the conversation in path into files at now, and notes the
// session folder and the folders of the sub-agents with their modification times.
func (c *convScan) listAgents(path string, files *convFiles, now time.Time) {
	c.session, c.folders, c.at = false, map[string]time.Time{}, now
	session := strings.TrimSuffix(path, extension)
	info, err := os.Stat(session)
	if err != nil || !info.IsDir() {
		return
	}
	c.session = true
	c.folders[session] = settled(c.at, info.ModTime())
	scanAgents(path, files, c.list)
}

// list lists a folder of sub-agents, its modification time taken before, so that an entry added
// while it is listed moves it past the time noted.
func (c *convScan) list(dir string) ([]os.DirEntry, error) {
	info, err := os.Stat(dir)
	if err != nil {
		return nil, fmt.Errorf("inspect %s: %w", dir, err)
	}
	c.folders[dir] = settled(c.at, info.ModTime())
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, fmt.Errorf("read %s: %w", dir, err)
	}
	return entries, nil
}

// moved tells whether a folder of the conversation moved, or vanished, since it was listed.
func (c *convScan) moved() bool {
	for dir, at := range c.folders {
		info, err := os.Stat(dir)
		if err != nil || !info.ModTime().Equal(at) {
			return true
		}
	}
	return false
}

// statAgents stats the files of the sub-agents of the conversation into files, and tells whether
// they are all still there.
func (c *convScan) statAgents(files *convFiles) bool {
	if len(c.files.paths) == 0 {
		return true
	}
	files.agents, files.paths = make(map[string]fileState, len(c.files.paths)), c.files.paths
	for key, path := range c.files.paths {
		info, err := os.Lstat(path)
		if err != nil {
			return false
		}
		files.agents[key] = stateOf(info)
	}
	return true
}

// settleTime is how long the modification time of a folder may lag an entry added to it, on a
// file system that keeps it in whole seconds.
const settleTime = time.Second

// settled is the modification time of a folder to note when listed at now: none while it is
// within settleTime of now, so that the folder is listed again by the next look, an entry added
// in the same second as the listing leaving that time as it was.
func settled(now, modTime time.Time) time.Time {
	if now.Sub(modTime) < settleTime {
		return time.Time{}
	}
	return modTime
}

// stateOf is what a stat tells of a file.
func stateOf(info fs.FileInfo) fileState {
	return fileState{size: info.Size(), modTime: info.ModTime()}
}
