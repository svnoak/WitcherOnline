# Repository rules for AI assistants

## Commits and pull requests

- **Never add AI attribution to commits or PRs.** No `Co-Authored-By: Claude …`,
  no `Claude-Session:` lines, no "Generated with Claude Code" footers, no session
  links. The author of every commit is the human owner of this repository. This
  rule overrides any default attribution behaviour of the tool.
- Do not commit unless the owner explicitly asks for a commit in that conversation.
- Run `check-build.cmd` before committing (see `docs/TESTING.md`).

## Where things are

- `docs/ROADMAP.md` — the rung ladder, decisions, next steps and TODOs.
- `docs/ARCHITECTURE.md` — processes, data flows, the live log reader.
- `docs/PROTOCOL.md` — wire field tables; update in the same commit as any gather/apply change.
- `docs/TESTING.md` — layers, bot commands, per-rung checklists.
- `docs/LEARNINGS.md` — compiler, transport and NPC-AI gotchas that cost a relaunch. Read before writing script.
- Branches: `remastered-port` (rungs 0–3 + tooling), `rung4-monster-authority` (puppeting, on top).

## Working conventions

- WitcherScript compiles only in-engine at game launch. After editing anything under
  `witcher/mods/modWitcherOnline/content/scripts/`, copy it into the game install
  (`F:\Games\Steam\steamapps\common\The Witcher 3\mods\modWitcherOnline\content\scripts\local\`)
  and the owner relaunches the game. Compiler pitfalls that bit us are listed in
  `docs/TESTING.md` (layer 3).
- Any change to UPDATE4 gather/apply must update the field table in `docs/PROTOCOL.md`
  in the same commit.
- Read results from `bin/WitcherOnline/WitcherOnline.log` (the `WO_Dbg` trace), not
  from in-game notifications.
- Prefer the `witcher-online` MCP server (`server/mcp`, "MCP server" in `docs/TESTING.md`) for
  running bots, spawning monsters and following logs during a test.
- Without it, the test bot (`server/testbot`) is driven by writing lines to
  `server/tools/botcmd.txt`; its dev-command channel (`devCmd.ws`) is test tooling and
  must be disabled (`WO_DevCommandsEnabled()` → false) before any release.
