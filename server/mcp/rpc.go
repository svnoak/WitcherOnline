package main

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"sync"
)

const instructions = `Test sessions for the Witcher 3 co-op mod. The person plays; you do everything else, without needing them to type during a fight.

Usual setup: the person opens a lobby from the game's Escape menu, then call start_bot. The bot joins the game on this PC, follows the player and joins their party. start_server is only needed when a bot must host and lead the party.
Then: bot_command to spawn monsters and act as the partner, and wait_for_log to follow what the game does. Log lines from the game, the server and all bots share one numbered timeline.
"say <text>" shows a message on the player's screen: announce what you are about to do, and ask what they saw afterwards. Checklists and what to expect in the log: docs/TESTING.md.`

type tool struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	InputSchema any    `json:"inputSchema"`

	run func(ctx context.Context, args json.RawMessage) (string, error)
}

type request struct {
	ID     json.RawMessage `json:"id"`
	Method string          `json:"method"`
	Params json.RawMessage `json:"params"`
}

type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

// serve answers MCP requests, one JSON object per line, until in ends. Tool calls run side
// by side, so a waiting call does not hold up the others.
func serve(ctx context.Context, in io.Reader, out io.Writer, tools []tool) {
	ctx, cancelAll := context.WithCancel(ctx)
	var (
		mu      sync.Mutex // guards out and running
		running = map[string]context.CancelFunc{}
		calls   sync.WaitGroup
	)
	defer calls.Wait()
	defer cancelAll()

	reply := func(id json.RawMessage, result any, fail *rpcError) {
		msg := map[string]any{"jsonrpc": "2.0", "id": id}
		if fail != nil {
			msg["error"] = fail
		} else {
			msg["result"] = result
		}
		data, _ := json.Marshal(msg)
		mu.Lock()
		defer mu.Unlock()
		out.Write(append(data, '\n'))
	}

	lines := make(chan []byte)
	go func() {
		defer close(lines)
		r := bufio.NewReader(in)
		for {
			line, err := r.ReadBytes('\n')
			if err != nil {
				return
			}
			select {
			case lines <- line:
			case <-ctx.Done():
				return
			}
		}
	}()

	for {
		var line []byte
		var ok bool
		select {
		case <-ctx.Done():
			return
		case line, ok = <-lines:
			if !ok {
				return
			}
		}

		var req request
		if json.Unmarshal(line, &req) != nil {
			reply(json.RawMessage("null"), nil, &rpcError{-32700, "not a JSON object"})
			continue
		}
		if req.Method == "notifications/cancelled" {
			var p struct {
				RequestID json.RawMessage `json:"requestId"`
			}
			json.Unmarshal(req.Params, &p)
			mu.Lock()
			if cancel := running[string(p.RequestID)]; cancel != nil {
				cancel()
			}
			mu.Unlock()
			continue
		}
		if req.ID == nil {
			continue // other notifications need nothing
		}

		switch req.Method {
		case "initialize":
			var p struct {
				ProtocolVersion string `json:"protocolVersion"`
			}
			json.Unmarshal(req.Params, &p)
			reply(req.ID, map[string]any{
				"protocolVersion": p.ProtocolVersion, // only the parts all versions share are used
				"capabilities":    map[string]any{"tools": map[string]any{}},
				"serverInfo":      map[string]any{"name": "witcher-online", "version": "1"},
				"instructions":    instructions,
			}, nil)
		case "ping":
			reply(req.ID, map[string]any{}, nil)
		case "tools/list":
			reply(req.ID, map[string]any{"tools": tools}, nil)
		case "tools/call":
			var p struct {
				Name      string          `json:"name"`
				Arguments json.RawMessage `json:"arguments"`
			}
			json.Unmarshal(req.Params, &p)
			t := find(tools, p.Name)
			if t == nil {
				reply(req.ID, nil, &rpcError{-32602, "unknown tool " + p.Name})
				continue
			}
			callCtx, cancel := context.WithCancel(ctx)
			mu.Lock()
			running[string(req.ID)] = cancel
			mu.Unlock()
			calls.Add(1)
			go func() {
				defer calls.Done()
				text, err := t.run(callCtx, p.Arguments)
				if err != nil {
					text = err.Error()
				}
				cancelled := callCtx.Err() != nil
				cancel()
				mu.Lock()
				delete(running, string(req.ID))
				mu.Unlock()
				if !cancelled {
					reply(req.ID, map[string]any{
						"content": []any{map[string]any{"type": "text", "text": text}},
						"isError": err != nil,
					}, nil)
				}
			}()
		default:
			reply(req.ID, nil, &rpcError{-32601, "unknown method " + req.Method})
		}
	}
}

func find(tools []tool, name string) *tool {
	for i := range tools {
		if tools[i].Name == name {
			return &tools[i]
		}
	}
	return nil
}
