# frozen_string_literal: true

# Options and the entry point

module SessionGrep
  module_function

  def parse_args(argv, env: ENV)
    opts = {
      tools: TOOLS, kinds: VISIBLE_KINDS.dup, json: false, ignore_case: false,
      since: nil, until: nil, cwd: nil, limit: nil, max_hits: 3, subagents: true,
      claude_dir: env.fetch("SESSION_GREP_CLAUDE_DIR", File.join(Dir.home, ".claude", "projects")),
      codex_dir: env.fetch("SESSION_GREP_CODEX_DIR", File.join(Dir.home, ".codex")),
      agy_dir: env.fetch("SESSION_GREP_AGY_DIR", File.join(Dir.home, ".gemini", "antigravity-cli")),
      show: nil, full: false, list: false, terms: [], exclude: [], include_self: false, version: false
    }
    parser = OptionParser.new do |o|
      o.banner = <<~USAGE
        Usage: session-grep [options] WORD [WORD...]
               session-grep [options] -e WORD [-e WORD...]
               session-grep --list [--cwd SUBSTR] [--since TIME] [--until TIME] [--json]
               session-grep --show SESSION_ID [--full] [--json]

        Search past Claude Code (~/.claude/projects), codex (~/.codex/sessions) and
        Antigravity CLI (~/.gemini/antigravity-cli) sessions
        for WORD (a fixed string) and print, per session, the cwd, branch, title, first prompt,
        matching messages, and a resume command.
        - Multiple WORDs are ANDed (all must appear somewhere in the same session, not necessarily on one line)
        - Sessions are listed oldest first by their last message (newest at the bottom). Matches within a session are in time order
        - Times are "HH:MM", or "MM-DD HH:MM" when the date differs from the previous line
        - The session running the search ($CLAUDE_CODE_SESSION_ID, $CODEX_THREAD_ID, $CODEX_SESSION_ID) is excluded by default
        - --list lists the sessions in a --cwd / --since range without a WORD (hits are empty)
        - --show prints one whole session and takes no WORD (pipe --show ID --full to grep to filter)
        - Exit status: 0 = found, 1 = nothing found, 2 = usage error (one line on stderr)
        - When nothing is found, stderr may say why (not with --json): a word found only in the cwd,
          or prompts in ~/.claude/history.jsonl from sessions whose logs were deleted

      USAGE
      o.on("-e WORD", "Search word. Repeat for AND") { |v| opts[:terms] << v }
      o.on("--tool TOOL", TOOLS + ["all"], "claude / codex / agy / all (default: all)") do |v|
        opts[:tools] = v == "all" ? TOOLS : [v]
      end
      o.on("--cwd SUBSTR", "--repo SUBSTR",
           "Only sessions whose cwd contains SUBSTR (e.g. example-org).",
           "Matched against the cwd the session started in, so sessions started elsewhere are not included") { |v| opts[:cwd] = v }
      o.on("--since TIME", "Only logs updated at or after TIME (3d, 12h, 2w, 2026-10-01)") { |v| opts[:since] = parse_time(v) }
      o.on("--until TIME", "Only conversations started at or before TIME (dates include the whole day)") do |v|
        time = parse_time(v)
        opts[:until_exclusive] = date_only?(v)
        opts[:until] = opts[:until_exclusive] ? next_midnight(time) : time
      end
      o.on("-i", "--ignore-case", "Ignore case") { opts[:ignore_case] = true }
      o.on("--all", "Also show matches in tool input/output, thinking, and meta (skill list, AGENTS.md, etc.)") do
        opts[:kinds] = ALL_KINDS.dup
      end
      o.on("--no-subagents", "Leave out subagent logs") { opts[:subagents] = false }
      o.on("--exclude-session ID", "Exclude this session (prefix match, repeatable)") do |v|
        opts[:exclude] << v
      end
      o.on("--include-self", "Include the session running the search") { opts[:include_self] = true }
      o.on("--limit N", Integer, "Only the newest N sessions") { |v| opts[:limit] = v }
      o.on("--hits N", Integer, "Matching lines shown per session (default 3; --json prints all).",
           "With several WORDs, lines that show each word are chosen first",
           "(every word is shown when N is at least the number of WORDs,",
           "except words a fork has only in lines copied from the original)") { |v| opts[:max_hits] = v }
      o.on("--json", "Print JSON Lines (one session per line)") { opts[:json] = true }
      o.on("--list", "List sessions (no WORD) in the --cwd / --since / --until range") { opts[:list] = true }
      o.on("--show ID", "Print one session's messages in time order (session or agent ID prefix)") { |v| opts[:show] = v }
      o.on("--full", "With --show, don't truncate messages") { opts[:full] = true }
      o.on("--claude-dir DIR", "Default: ~/.claude/projects") { |v| opts[:claude_dir] = v }
      o.on("--codex-dir DIR", "Default: ~/.codex") { |v| opts[:codex_dir] = v }
      o.on("--agy-dir DIR", "Default: ~/.gemini/antigravity-cli") { |v| opts[:agy_dir] = v }
      # OptionParser's built-in --version looks for a top-level Version constant, which the script
      # doesn't define and the Spinel binary resolved to Gem::Version
      o.on("--version", "Print the version and exit") { opts[:version] = true }
    end
    rest = parser.parse(argv)
    opts[:terms].concat(rest)
    # The searching session: Claude Code's, or codex's thread and the root thread of its conversation
    unless opts[:include_self]
      %w[CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID CODEX_SESSION_ID].each do |name|
        self_id = env[name].to_s
        opts[:exclude] << self_id unless self_id.empty?
      end
    end
    [opts, parser]
  end

  def main(argv)
    opts, = parse_args(argv)
    if opts[:version]
      puts "session-grep #{VERSION}"
      return 0
    end
    if opts[:show]
      # --show prints the whole session; a WORD would be silently ignored
      raise "--show takes no WORD; pipe --show ID --full to grep, or drop --show to search" unless opts[:terms].empty?
      show(opts[:show], opts)
      return 0
    end
    if opts[:list]
      raise "--list takes no WORD; drop --list to search" unless opts[:terms].empty?
      # Without rg narrowing, every file's metadata is read, so a range is required
      raise "--list needs --cwd, --since or --until" unless opts[:cwd] || opts[:since] || opts[:until]
    elsif opts[:terms].empty? || opts[:terms].any?(&:empty?)
      raise "give a WORD to search, or --list to list sessions by --cwd / --since (see --help)"
    end
    notes = []
    list = search(opts[:terms].uniq, opts, notes)
    opts[:json] ? print_json(list, opts) : print_text(list, opts)
    # Explanations go to stderr and never with --json: agents often run it with 2>&1 piped into jq
    if list.empty? && !opts[:json] && !opts[:list]
      notes.concat(history_notes(opts[:terms].uniq, opts))
      notes.each { |l| warn l }
    end
    list.empty? ? 1 : 0
  rescue OptionParser::ParseError, RuntimeError => e
    warn "session-grep: #{e.message}"
    2
  end
end
