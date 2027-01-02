# Performance notes

These notes record where a search spends its time, what was tried to make it faster, which changes were kept, and the numbers behind them. Every number is a measurement unless it is marked as an estimate.

## How the numbers were taken

- macOS arm64 (12 cores), Ruby 3.4.4 and 4.0.7, rg 14.1.1.
- Real logs: about 2.2 GB, made up of about 1.6 GB of Claude Code logs (806 files, parents and subagents) and about 610 MB of codex logs (839 files).
- The logs were in the page cache: each case first ran once with every configuration being compared, and those runs were not counted.
- The configurations ran alternately (in one order on even runs, in reverse on odd runs), and each time is the median of the runs. The release table uses 7 runs. The other tables use 3.
- The machine was not idle. Each table gives its load average where it was recorded, which was between 2 and 10. With a load near 10, times varied by about 30%, so compare columns within one table, not across tables.
- The search words are ordinary ones that are rare or common in these logs: `spinel` (rare), `README` and `test` (common), and an invented word with no hits.

### Reproducing

There is no script in the repo for real logs, because their size and content differ on every machine. To repeat a table:

1. Get the binaries to compare with `gh release download <tag> --pattern '*-darwin-arm64.tar.gz' --pattern SHA256SUMS`, and the script for a tag with `git show <tag>:bin/session-grep`. For a tag whose script loads the files in `lib/`, check out the whole tag instead (`git worktree add <dir> <tag>`).
2. Run each configuration once per set of arguments to warm the page cache. Then run them alternately N times, and take the median of each. Set `CLAUDE_CODE_SESSION_ID` to your own session, or to empty, so that every configuration searches the same files.
3. Check that the outputs are identical before comparing times. Use `--until` a few minutes in the past, so that logs being written do not change between runs.

`test/perf.rb` is a different check. It times the script and a binary on synthetic logs (about 170 MB at the default scale), and fails only when the binary is more than 1.5x slower than the script. It guards against a Spinel build that is much slower. It is not meant to give the absolute numbers in this document, because the synthetic logs have none of the huge tool-output lines that dominate real logs.

## How a search works

- One rg run (`-F -H --null`, every word as `-e`) prints the matching lines with their file, so Ruby never reads the rest of a file. rg itself takes 0.03-0.1 s when warm; most of a search goes to parsing the lines it prints.
- With two or more words, `rg -l` runs per word first, and only the files of sessions that have every word go to the line pass. A common word ANDed with a rare one then reads only the few sessions the rare word leaves. One word runs no extra rg. When both words are common, the extra `rg -l` runs cost about 4% (0.15 s).
- Unless meta is shown, lines that cannot be a message are counted as meta without JSON parsing:
  - For Claude Code, a compact line without `"type":"user"`, `"type":"assistant"` or `forkedFrom`.
  - For codex, a line whose top-level type, read from the start of the line, is not `response_item` (`event_msg` lines are skipped).
  - A line that does not end in `}` is still parsed, so a line being written is not counted.
- `read_meta` stops once the cwd, the branch and the first prompt are known. Titles come from one rg run over all the files (the last `ai-title` line wins).

Binary times, 3 runs each (seconds):

| args | v0.1.1 | v0.1.5 |
|---|---|---|
| `spinel README` | 0.67 | 0.42 |
| `--all --json spinel README` | 0.94 | 0.74 |
| `--since 30d README test` | 5.86 | 3.75 |
| `-i spinel` | 0.95 | 0.33 |
| `--all -i readme` | 17.33 | 10.34 |

## Shape of the logs

- In Claude Code logs, user lines holding a tool_result are 34% of the bytes, and API and attachment dumps are another 30% or so. The text of the messages the default search shows (human, hc and agent) adds up to about 24 MB, 1.1% of all the logs. Tool text is about 361 MB.
- In a Claude Code line, the top-level `"type"` comes early for user lines (the fourth key), but after the whole message for assistant lines, near the end. So a test on the start of a line cannot tell an assistant line.
- In a codex line, the top-level `"type"` comes before the payload. Newer codex versions put an `"ordinal"` key between `"timestamp"` and `"type"`, so a check that assumes a fixed key order breaks. It did break in a prototype.
- Inside a JSON string, a `"` is always escaped. So a line without a bare `"type":"user"` cannot have `user` as its top-level type. The reverse does not hold, since the substring can come from a nested object, but such a line is parsed and nothing is lost.

## Tried and not kept

- **Scanning the files without rg.** A Spinel program that reads each file whole and calls `String#index` took 0.7-1.6 s over 1378 files. `rg -l` took 0.03-0.06 s for the same files. rg runs in parallel, uses SIMD, and with `-l` moves on at a file's first match. The Ruby script was no faster than the Spinel program, because reading and `memchr` are the limit. Since rg was never the slow part, replacing it was dropped.
- **Skipping huge lines.** With the search described above, this would save little. Human messages with pasted images reach 1.5 MB, so any size limit risks missing them.
- **rg `--max-columns`.** It hides the text of long lines, which would drop long human messages.

## Script and binary, 7 runs each (seconds)

7 kinds of arguments: `--help`, a word with no hits, `-i` with one word, two words with `--since 30d`, `--show ID --full`, `--all -i` with one word, and `--all --json` with two words. `--show` reads one Claude Code session of 4-8 MB.

v0.1.5, load 1.8-2.4:

| args | script, Ruby 3.4.4 | script, Ruby 4.0.7 | v0.1.5 binary | v0.1.1 binary |
|---|---|---|---|---|
| `--help` | 0.038 | 0.040 | 0.003 | 0.003 |
| no hits | 0.143 | 0.143 | 0.100 | 0.126 |
| `-i spinel` | 0.399 | 0.382 | 0.336 | 0.955 |
| `--since 30d README test` | 4.095 | 3.731 | 3.686 | 5.938 |
| `--show ID --full` | 0.080 | 0.076 | 0.040 | 0.039 |
| `--all -i readme` | 16.873 | 13.406 | 10.620 | 17.621 |
| `--all --json spinel README` | 1.148 | 0.897 | 0.730 | 0.939 |

From the v0.1.5 table:
- The binary starts in about 3-4 ms instead of about 40 ms.
- `--show` is 1.9-2.0x faster with the binary.
- Searches are 1.0-1.6x faster with the binary than with the script.
- Against v0.1.1's binary, searches are 1.3-2.8x faster.

With v0.1.5 a search is limited by rg and by parsing the lines rg prints, so the binary gains little over the script.

## Not tried yet: a cache built from logs that only grow

A prototype, outside the repo, kept per log file the extracted text and the offset read so far. On each run it parsed only the bytes added since. These are prototype measurements on the same logs:

| | measured |
|---|---|
| first build (parse every line, Ruby) | 7.9 s |
| check when nothing changed (stat every file) | 0.05 s |
| update after two files grew | 0.07 s |
| cache size | 25.6 MB of message text + 380 MB of tool and thinking text (18% of the logs) |
| search for `test` in the message text, parsing only the hits | 0.05 s |

Estimate (not measured): with the session info (cwd, branch, title, first prompt, last message time) in the cache too, a default search would take 0.2-0.4 s.

Open problems:
- It assumes that Claude Code and codex only append to their logs. This was not verified. Shrinking or a changed head of a file can be detected, but a rewrite in the middle cannot.
- `hit_counts.meta` in `--json`, and the rule that a line matching only in metadata (cwd and so on) counts as meta, both need the raw lines. A cache of extracted text cannot give exactly the same counts.
- Counting tool hits with `rg -c` on JSON-encoded text miscounts words with `"` or `\`, and words that are also key names.
- `--all` would still have to read the raw logs.
- It adds state to maintain: a cache directory, concurrent updates (write a temporary file and rename it), and removal of entries for deleted logs.

## Spinel notes found along the way

- With Spinel d2449044a, an `each_slice` block parameter was not a GC root. A collection could free the slice while rg's arguments were being built, and the binary looped forever. The rg helpers use a `while` loop over a plain local instead. matz/spinel@3a2d0d40d fixed this.
- With Spinel d2449044a, when every Set in a program came from a bare `Set.new`, sets were freed while still in use (caught by `SPINEL_GC_STRESS=2`). Spinel 5f01c67fc fixed this. `candidate_files` still builds its sets with `to_set` and a block.
- Spinel 5f01c67fc's `make` builds its bundled sqlite3 extension, which fails to link with the libsqlite3 3.37 of Ubuntu 22.04. `script/build-spinel.sh` passes `SQLITE3_AVAILABLE=no`.
