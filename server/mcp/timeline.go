package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"regexp"
	"strings"
	"sync"
	"time"
)

const (
	maxLines    = 20000 // kept in memory
	maxLineSize = 600
)

type logLine struct {
	seq    int
	at     time.Time
	source string // "game", "server" or a bot's name
	text   string
}

func (l logLine) String() string {
	return fmt.Sprintf("%d %s [%s] %s", l.seq, l.at.Format("15:04:05.000"), l.source, l.text)
}

// timeline merges all logs in order of arrival.
type timeline struct {
	mu    sync.Mutex
	lines []logLine
	last  int           // seq of the newest line
	read  int           // seq up to which the assistant has seen it
	grown chan struct{} // closed and replaced when a line arrives
}

func newTimeline() *timeline { return &timeline{grown: make(chan struct{})} }

func (t *timeline) add(source, text string) {
	text = strings.TrimRight(text, "\r\n")
	if text == "" {
		return
	}
	if len(text) > maxLineSize {
		text = strings.ToValidUTF8(text[:maxLineSize], "") + "..."
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	t.last++
	t.lines = append(t.lines, logLine{t.last, time.Now(), source, text})
	if len(t.lines) > maxLines+maxLines/10 {
		t.lines = append([]logLine(nil), t.lines[len(t.lines)-maxLines:]...)
	}
	close(t.grown)
	t.grown = make(chan struct{})
}

// after returns the matching lines past seq, the newest seq, and a channel that closes
// when more arrives. An empty source or a nil pattern matches everything.
func (t *timeline) after(seq int, source string, pattern *regexp.Regexp) ([]logLine, int, <-chan struct{}) {
	t.mu.Lock()
	defer t.mu.Unlock()
	var out []logLine
	for _, l := range t.lines {
		if l.seq > seq && (source == "" || l.source == source) && (pattern == nil || pattern.MatchString(l.text)) {
			out = append(out, l)
		}
	}
	return out, t.last, t.grown
}

func (t *timeline) position() int {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.last
}

func (t *timeline) unread() int {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.read
}

func (t *timeline) markRead(seq int) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.read = max(t.read, seq)
}

// gameTail adds what the game writes to its log. The game empties the file each time it
// starts.
type gameTail struct {
	path      string
	log       *timeline
	offset    int64
	partial   []byte
	complaint string
}

func (g *gameTail) poll() {
	data, size, err := readFrom(g.path, g.offset)
	if errors.Is(err, fs.ErrNotExist) {
		g.offset, g.partial = 0, nil
		return
	}
	if err != nil {
		if err.Error() != g.complaint {
			g.complaint = err.Error()
			g.log.add("game", "cannot read the log: "+g.complaint)
		}
		return
	}
	g.complaint = ""
	if size < g.offset {
		g.log.add("game", "--- the game was restarted ---")
		g.offset, g.partial = 0, nil
		return
	}
	g.offset += int64(len(data))
	g.partial = append(g.partial, data...)
	for {
		line, rest, ok := bytes.Cut(g.partial, []byte("\n"))
		if !ok {
			return
		}
		g.log.add("game", string(line))
		g.partial = rest
	}
}

// followGameLog reads what is there now, which is not news, and then keeps following.
func (s *session) followGameLog(ctx context.Context) {
	tail := &gameTail{path: s.gameLog, log: s.log}
	tail.poll()
	s.log.markRead(s.log.position())
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case <-time.After(100 * time.Millisecond):
				tail.poll()
			}
		}
	}()
}

func readFrom(path string, offset int64) (data []byte, size int64, err error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, 0, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || info.Size() <= offset {
		return nil, info.Size(), err
	}
	data, err = io.ReadAll(io.NewSectionReader(f, offset, info.Size()-offset))
	return data, info.Size(), err
}
