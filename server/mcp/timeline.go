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

// followGameLog adds what the game writes to its log. The game empties the file each time
// it starts.
func (s *session) followGameLog(ctx context.Context) {
	var offset int64
	var partial []byte
	complaint := ""
	for first := true; ; first = false {
		data, size, err := readFrom(s.gameLog, offset)
		switch {
		case errors.Is(err, fs.ErrNotExist):
			offset, partial = 0, nil
		case err != nil:
			if err.Error() != complaint {
				complaint = err.Error()
				s.log.add("game", "cannot read the log: "+complaint)
			}
		case size < offset:
			s.log.add("game", "--- the game was restarted ---")
			offset, partial = 0, nil
			continue
		default:
			complaint = ""
			offset += int64(len(data))
			partial = append(partial, data...)
			for {
				line, rest, ok := bytes.Cut(partial, []byte("\n"))
				if !ok {
					break
				}
				s.log.add("game", string(line))
				partial = rest
			}
		}
		if first {
			s.log.markRead(s.log.position()) // history from before the session is not news
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(100 * time.Millisecond):
		}
	}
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
