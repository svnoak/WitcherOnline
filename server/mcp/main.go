// Command mcp lets an AI assistant run a test session: it starts the server and test bots,
// sends bot commands (which can spawn monsters in the game), and follows all logs, the
// game's included. It speaks MCP over stdin and stdout; .mcp.json in the repository root
// registers it with Claude Code. See "MCP server" in docs/TESTING.md.
package main

import (
	"context"
	"flag"
	"os"
	"os/signal"
	"path/filepath"
)

func main() {
	game := flag.String("game", "", "The Witcher 3 install folder, for its WitcherOnline.log")
	dir := flag.String("dir", ".", "the repository's server folder")
	flag.Parse()

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()

	s := newSession(*dir, filepath.Join(*game, "bin", "WitcherOnline", "WitcherOnline.log"))
	defer s.stopAll()
	go s.followGameLog(ctx)

	// The client ends the session by closing stdin; the server and bots end with it.
	serve(ctx, os.Stdin, os.Stdout, s.tools())
}
