package main

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"time"
)

// process is a server or bot we started. It ends when its stdin closes (-attached).
type process struct {
	about string
	stdin io.WriteCloser
	done  chan struct{} // closed when it has ended
	kill  func() error
}

func (p *process) running() bool {
	select {
	case <-p.done:
		return false
	default:
		return true
	}
}

func (p *process) stop() {
	p.stdin.Close()
	select {
	case <-p.done:
	case <-time.After(3 * time.Second):
		p.kill()
		<-p.done
	}
}

type session struct {
	dir     string // the repository's server folder
	gameLog string
	log     *timeline

	mu      sync.Mutex
	server  *process
	bots    map[string]*process
	botPath string // the built test bot
}

func newSession(dir, gameLog string) *session {
	return &session{dir: dir, gameLog: gameLog, log: newTimeline(), bots: map[string]*process{}}
}

// build compiles a program into server/bin. The path stays the same so that Windows
// Firewall asks about it once, not over the game in every session.
func (s *session) build(pkg, name string) (string, error) {
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	path, err := filepath.Abs(filepath.Join(s.dir, "bin", name))
	if err != nil {
		return "", err
	}
	cmd := exec.Command("go", "build", "-o", path, pkg)
	cmd.Dir = s.dir
	if out, err := cmd.CombinedOutput(); err != nil {
		return "", fmt.Errorf("building %s failed: %v\n%s(if the file is in use, stop the copy that runs in another window)", name, err, out)
	}
	return path, nil
}

// start runs a program whose output goes to the timeline as source. It fails if the
// program ends within a moment, as the server does when its port is taken.
func (s *session) start(source, path string, args ...string) (*process, error) {
	cmd := exec.Command(path, args...)
	cmd.Dir = s.dir
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	out, in, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	cmd.Stdout, cmd.Stderr = in, in
	from := s.log.position()
	err = cmd.Start()
	in.Close()
	if err != nil {
		out.Close()
		return nil, err
	}

	p := &process{about: strings.Join(args, " "), stdin: stdin, done: make(chan struct{}), kill: cmd.Process.Kill}
	go func() {
		defer close(p.done)
		defer out.Close()
		lines := bufio.NewScanner(out)
		for lines.Scan() {
			s.log.add(source, lines.Text())
		}
		s.log.add(source, fmt.Sprintf("--- ended: %v ---", endOf(cmd.Wait())))
	}()

	select {
	case <-p.done:
		lines, _, _ := s.log.after(from, source, nil)
		return nil, fmt.Errorf("%s did not start:\n%s", source, format(lines))
	case <-time.After(400 * time.Millisecond):
		return p, nil
	}
}

func endOf(err error) string {
	if err == nil {
		return "stopped"
	}
	return err.Error()
}

func (s *session) startServer(port int, lobby, host string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.server != nil && s.server.running() {
		return errors.New("a server is already running (" + s.server.about + "); stop_server first")
	}
	path, err := s.build(".", "server")
	if err != nil {
		return err
	}
	args := []string{"-attached", "-dir", ".", "-port", fmt.Sprint(port)}
	if lobby != "" {
		args = append(args, "-lobby", lobby)
	}
	if host != "" {
		args = append(args, "-host", host)
	}
	s.server, err = s.start("server", path, args...)
	return err
}

func (s *session) stopServer() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.server == nil || !s.server.running() {
		return errors.New("no server started here is running")
	}
	s.server.stop()
	return nil
}

func (s *session) startBot(name, host string, port int) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if name == "" || strings.ContainsAny(name, " \t\r\n|#") || name[0] == '-' || name == "game" || name == "server" {
		return fmt.Errorf("%q cannot be a bot name", name)
	}
	running := s.runningBots()
	if slices.Contains(running, name) {
		return errors.New("bot " + name + " is already running")
	}
	// Windows cannot overwrite a program that runs, so later bots share the first build.
	if len(running) == 0 {
		path, err := s.build("./testbot", "testbot")
		if err != nil {
			return err
		}
		s.botPath = path
	}
	p, err := s.start(name, s.botPath, "-attached", host, fmt.Sprint(port), name)
	if err != nil {
		return err
	}
	s.bots[name] = p
	return nil
}

func (s *session) stopBot(name string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	name, p, err := s.bot(name)
	if err != nil {
		return err
	}
	p.stop()
	delete(s.bots, name)
	return nil
}

// tell sends commands to a bot. An empty name means the only one running.
func (s *session) tell(name string, commands []string) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	name, p, err := s.bot(name)
	if err != nil {
		return name, err
	}
	for _, c := range commands {
		if c = strings.TrimSpace(c); c == "quit" || c == "exit" || strings.ContainsAny(c, "\r\n") {
			return name, fmt.Errorf("%q: one command per item, and stop_bot instead of quit", c)
		}
	}
	for _, c := range commands {
		if _, err := io.WriteString(p.stdin, strings.TrimSpace(c)+"\n"); err != nil {
			return name, err
		}
	}
	return name, nil
}

func (s *session) bot(name string) (string, *process, error) {
	running := s.runningBots()
	if name == "" && len(running) == 1 {
		name = running[0]
	}
	if !slices.Contains(running, name) {
		return name, nil, fmt.Errorf("no such bot %q; running: %v", name, running)
	}
	return name, s.bots[name], nil
}

func (s *session) runningBots() []string {
	names := []string{}
	for name, p := range s.bots {
		if p.running() {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	return names
}

func (s *session) stopAll() {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, p := range s.bots {
		p.stop()
	}
	if s.server != nil {
		s.server.stop()
	}
}
