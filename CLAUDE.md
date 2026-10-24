# Repository rules for AI assistants

## Commits and pull requests

- **Never add AI attribution to commits or PRs.** No `Co-Authored-By: Claude …`,
  no `Claude-Session:` lines, no "Generated with Claude Code" footers, no session
  links. The author of every commit is the human owner of this repository. This
  rule overrides any default attribution behaviour of the tool.
- Do not commit unless the owner explicitly asks for a commit in that conversation.
- Run `check-build.cmd` before committing (see `docs/TESTING.md`).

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
- The test bot (`server/tools/WOTestBot.java`) is driven by writing lines to
  `server/tools/botcmd.txt`; its dev-command channel (`devCmd.ws`) is test tooling and
  must be disabled (`WO_DevCommandsEnabled()` → false) before any release.
