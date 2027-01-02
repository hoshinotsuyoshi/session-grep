# session-grep

A CLI that searches past Claude Code, codex and Antigravity CLI (`agy`) session logs for words. For each matching session it prints the cwd, branch, title, first prompt, matching messages, and the command to resume it (`claude --resume <id>` / `codex resume <id>` / `agy --resume <id>`).

It answers "which session was that conversation in?". It also works as a Claude Code skill.

## Features

- Multiple words are ANDed (all of them must appear somewhere in the same session, not necessarily on the same line). The few matching lines shown per session include every word, as long as `--hits` is at least the number of words. Words that a fork matched only in lines copied from the original are shown in the original's lines when slots are left over, without that guarantee
- By default it looks only at human input, agent replies, and messages between agents. Tool input/output and thinking are only counted (`--all` shows them too)
- Narrow with `--repo` (substring of the cwd), `--since` / `--until`, and `--tool claude|codex|agy`
- `--json` prints JSON Lines, one session per line (for agents)
- `--show <id>` prints one session's messages in time order (it takes no word; pipe `--show <id> --full` to `grep` to filter)
- `--list` prints the sessions in a directory or period without a word (`hits` is empty)
- Subagent logs are merged into their parent session (a codex subagent's into the root thread of its conversation, so `codex resume` gets the id it accepts). Lines a fork (`/branch`, `/fork`) copies into a new session keep their `uuid`: they count toward the AND in the fork, but are shown and counted in one session only, with `(also in <id>)` naming the other
- The session doing the search (`$CLAUDE_CODE_SESSION_ID`, or codex's `$CODEX_THREAD_ID` / `$CODEX_SESSION_ID`) is excluded by default
- Any language works: words are matched as plain strings, so Japanese and other non-ASCII words work the same as English

## Requirements

- [ripgrep](https://github.com/BurntSushi/ripgrep) (`rg`)
- Either the prebuilt binary (macOS arm64, Linux x86_64) or Ruby 3.4 or later (standard library only, no gems)
- Optional for Antigravity CLI metadata: the `sqlite3` command with `-json` support

## Install

### Prebuilt binary

Each release has an archive per platform with the `session-grep` binary, `LICENSE`, and `THIRD_PARTY_NOTICES`. Download it from the [Releases](https://github.com/hoshinotsuyoshi/session-grep/releases) page, or with [gh](https://cli.github.com/):

```sh
gh release download --repo hoshinotsuyoshi/session-grep --pattern '*-darwin-arm64.tar.gz' --pattern SHA256SUMS
shasum -a 256 --ignore-missing -c SHA256SUMS
tar xzf session-grep-*-darwin-arm64.tar.gz
install -m 755 session-grep-*-darwin-arm64/session-grep ~/.local/bin/session-grep   # anywhere on your PATH
```

On Linux, use `'*-linux-x86_64.tar.gz'` and `sha256sum --ignore-missing -c SHA256SUMS`. The Linux binary links glibc dynamically and needs glibc 2.35 or later (Ubuntu 22.04, Debian 12 and newer).

The binary is compiled from `bin/session-grep` and the files in `lib/` it loads with [Spinel](https://github.com/matz/spinel) (the version is in `.spinel-version`), and CI checks that it gives the same output as the script. It starts in about 4 ms instead of about 40 ms, and `--show` is about 2x faster, but searches are only 1.0-1.6x faster: most of their time goes to rg and to parsing the lines it prints. Searches with the binary are 1.3-2.8x faster than with v0.1.1's, which read whole files after rg had found them. (Measured on about 2.2 GB of real logs on macOS arm64 with Ruby 3.4.4 and 4.0.7: logs in the page cache, median of 7 runs, 7 sets of arguments.) [docs/performance.md](docs/performance.md) has the details and what was tried.

### From source (Ruby)

```sh
git clone https://github.com/hoshinotsuyoshi/session-grep.git
ln -s "$PWD/session-grep/bin/session-grep" ~/.local/bin/session-grep   # anywhere on your PATH
```

Keep the clone: the script loads the files in `lib/` next to it.

## Usage

```sh
session-grep maintenance --repo example-org --since 3d   # for humans
session-grep maintenance --repo example-org --json       # for agents (JSON Lines)
session-grep zprofile rbenv --since 2d                   # multiple words are ANDed
session-grep --show 1234abcd                             # one session's messages in time order
session-grep --list --cwd example-app-02 --since 7d      # recent sessions in a directory, no word needed
session-grep --tool agy maintenance --json               # Antigravity CLI sessions
session-grep --version                                   # e.g. session-grep 0.1.9
session-grep --help
```

Words are fixed strings, not regular expressions. Common words can take a few seconds across all logs, so narrow by time or repo.

Exit status is 0 when something was found, 1 when nothing was, and 2 for a usage error (one line on stderr). `--json` is JSON Lines, one object per line; see `skills/session-grep/SKILL.md` for the keys and examples for agents.

When nothing is found, stderr may say why (never with `--json`): a word that appears only in the sessions' cwd, with the `--repo` to put in its place, or prompts in `~/.claude/history.jsonl` from sessions whose logs Claude Code already deleted (it removes them after `cleanupPeriodDays`, 30 days by default).

`--repo` matches the cwd the session was started in. A session started in another directory that touched this repo is not included; search without `--repo` if you don't want to miss it.

### Antigravity CLI

Under `~/.gemini/antigravity-cli/brain`, session-grep reads each conversation's `.system_generated/logs/transcript_full.jsonl`, falling back to `transcript.jsonl`. Set `--agy-dir DIR` to use another Antigravity CLI data directory. `--since` uses the transcript's modification time and `--until` uses the first recorded timestamp of the root conversation when available.

With `sqlite3`, session-grep opens `conversation_summaries.db` read-only to get titles, local workspace paths, and parent conversation IDs. `--repo` matches any local workspace path, and the first path is used for the displayed cwd and resume command. Child logs are merged under their root conversation with their IDs on matching messages. Use `--no-subagents` to leave them out of search or show one transcript on its own. If the database or command is unavailable, transcripts are searchable by their own IDs and messages.

## Use as a Claude Code skill

Put `skills/session-grep/SKILL.md` in your Claude Code skills directory, and Claude will call `session-grep` when you ask things like "find the session where I looked into X". Put `session-grep` (the binary or `bin/session-grep`) on your PATH first.

```sh
ln -s "$PWD/session-grep/skills/session-grep" ~/.claude/skills/session-grep
```

## Test

```sh
ruby test/session_grep_test.rb
SG_BIN=/path/to/session-grep ruby test/session_grep_test.rb   # run the CLI tests against a compiled binary
ruby test/compare_binary.rb /path/to/session-grep             # same output as the script on synthetic logs
ruby test/perf.rb /path/to/session-grep                       # timings; fails if the binary is over 1.5x slower
```

Tested with Ruby 3.4.13, 4.0.7 and 4.1.0.

## Release

Set `VERSION` in `lib/session_grep.rb` to the new version, commit, and push a tag `v` + that version (e.g. `v0.1.8`). The release workflow fails if the tag and `--version` of the script or the binary differ.

## Similar tools

Other tools can also search past Claude Code and codex sessions.

- [memex](https://github.com/nicosuave/memex) searches an index (BM25, plus semantic search if you build embeddings). It has a CLI, a TUI, and MCP, and overlaps with session-grep in several ways, such as merging subagents into the parent session and not counting history copied by forks.
- [cass](https://github.com/Dicklesworthstone/coding_agent_session_search) is a TUI and CLI backed by a SQLite index. It supports more than 30 agents.
- [recall](https://github.com/zippoxer/recall) is a full-text search TUI. It also has `recall search` for agents.

session-grep builds no index and reads the jsonl files directly with rg every time. The whole tool is `bin/session-grep` and the files in `lib/` it loads, using only the standard library (the prebuilt binaries are compiled from them).

## Contributing

This repository does not accept pull requests; they are turned off on GitHub.

## License

MIT

The prebuilt binaries also contain the Spinel runtime and parts of the libraries Spinel compiles into them; their licenses are in [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES).
