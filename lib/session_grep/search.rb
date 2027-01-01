# frozen_string_literal: true

# Searching: collecting sessions, and saying why nothing was found

module SessionGrep
  module_function

  # --since looks at the log's mtime. --until looks at when the conversation started, since opening
  # an old session with resume moves its mtime; a log that doesn't say falls back to its mtime
  def in_range?(path, opts, mod, start_path = path)
    return false if opts[:since] && File.mtime(path) < opts[:since]
    return true unless opts[:until]

    until_ok?(mod.start_time(start_path) || File.mtime(start_path), opts)
  end

  def time_in_range?(m, opts)
    return false if opts[:since] && m < opts[:since]
    return true unless opts[:until]

    until_ok?(m, opts)
  end

  def until_ok?(m, opts)
    opts[:until_exclusive] ? m < opts[:until] : m <= opts[:until]
  end

  def excluded?(id, opts)
    opts[:exclude].any? { |x| id.start_with?(x) }
  end

  # notes collects lines that explain why nothing was found (see cwd_only_notes)
  def search(terms, opts, notes = [])
    sessions = {}
    matcher = Matcher.new(terms, opts[:ignore_case])
    search_claude(sessions, matcher, opts) if opts[:tools].include?("claude")
    if opts[:tools].include?("codex")
      all = Codex.files(opts[:codex_dir])
      Codex.use_index(all)
      search_conversations(sessions, all, matcher, opts, "codex", Codex, opts[:codex_dir])
    end
    if opts[:tools].include?("agy")
      all = Agy.files(opts[:agy_dir])
      Agy.use_index(all, opts[:agy_dir])
      search_conversations(sessions, all, matcher, opts, "agy", Agy, opts[:agy_dir])
    end

    list = narrow_sessions(sessions.values, terms, opts, notes)
    list.each { |s| finish_session(s, opts) }
    list = list.each_with_index.sort_by { |s, i| [s.sort_time, i] }.map(&:first)
    list = merge_fork_copies(list, opts[:limit]) unless opts[:list]
    list = list.last(opts[:limit]) if opts[:limit]
    add_claude_titles(list)
    list
  end

  # Claude Code logs: one file per session, and its subagents' files under the session's directory
  def search_claude(sessions, matcher, opts)
    files = Claude.files(opts[:claude_dir], opts[:cwd])
    files.reject! { |f| Claude.parent_path(f) } unless opts[:subagents]
    files.reject! { |f| excluded?(Claude.session_id(f), opts) }
    if opts[:since] || opts[:until]
      files.select! { |f| in_range?(Claude.metadata_path(f), opts, Claude) }
    end
    scans = {}
    unless opts[:list]
      scans = scan_files(files, matcher, opts, Claude)
      files = candidate_files(scans, matcher) { |f| Claude.session_id(f) }
    end
    files = files.sort
    files.each do |path|
      id = Claude.session_id(path)
      s = (sessions[["claude", id]] ||= Session.new(tool: "claude", id: id))
      if s.path.nil?
        meta_path = Claude.metadata_path(path)
        # The title is read later (add_claude_titles)
        Claude.read_meta(meta_path, s, {})
        s.updated_at = File.mtime(meta_path)
      end
      s.updated_at = [s.updated_at, File.mtime(path)].compact.max
      add_hits(s, scans[path], opts, Claude.agent_id(path)) unless opts[:list]
    end
  end

  # Keep the sessions in --cwd, without codex subagents listed on their own under --no-subagents, and
  # whose shown kinds of messages contain every word (--all checks all kinds). --list has no words and
  # keeps every session in range. When none is left, notes says why if it can
  def narrow_sessions(list, terms, opts, notes)
    if opts[:cwd]
      list.select! do |s|
        s.tool == "agy" ? Agy.workspaces(s.id).any? { |d| d.include?(opts[:cwd]) } : s.cwd&.include?(opts[:cwd])
      end
    end
    list.reject! { |s| s.subagents.any? { |a| a.start_with?("codex:") } } unless opts[:subagents]
    return list if opts[:list]

    before = list.dup
    list.select! { |s| s.hits.any? && terms.all? { |t| s.terms.include?(t) } }
    notes.concat(cwd_only_notes(before, terms, opts)) if list.empty?
    list
  end

  # Put a session's hits in time order and find its last message (in its subagents' logs too)
  def finish_session(s, opts)
    s.hits = s.hits.each_with_index.sort_by { |h, i| [h.ts.to_s, i] }.map(&:first)
    mod = tool_module(s.tool)
    if mod != Claude && opts[:subagents]
      s.extra_paths.concat(mod.subagent_paths(s.id).reject { |f| excluded?(mod.session_id(f), opts) })
    end
    s.last_message_at = latest_message_at([s.path] + s.extra_paths, mod)
  end

  # Titles are used neither for narrowing nor for the order, so the ai-title lines, which can be
  # anywhere in a file, are looked up only in the files of the sessions left
  def add_claude_titles(list)
    claude = list.select { |s| s.tool == "claude" }
    titles = Claude.title_map(claude.map(&:path).uniq)
    claude.each do |s|
      title = titles[s.path]
      s.title = title.first if title
    end
  end

  # A codex or agy subagent writes its own log; group its matches under the root conversation.
  def search_conversations(sessions, all, matcher, opts, tool, mod, root)
    files = all.select do |path|
      next false if excluded?(mod.session_id(path), opts)

      start_path = if mod == Agy && opts[:until] && opts[:subagents]
                     Agy.conversation_path(Agy.group_key(path), opts) || path
                   else
                     path
                   end
      in_range?(path, opts, mod, start_path)
    end
    scans = {}
    unless opts[:list]
      scans = scan_files(files, matcher, opts, mod)
      files = candidate_files(scans, matcher) { |f| mod.group_key(f) }
    end
    files.sort.each do |path|
      next if !opts[:subagents] && mod.parent_id(path)

      id = mod.group_key(path)
      next if excluded?(id, opts)

      s = (sessions[[tool, id]] ||= Session.new(tool: tool, id: id))
      if s.path.nil?
        main = (mod == Agy ? Agy.conversation_path(id, opts) : mod.index_path(id)) || path
        mod.read_meta(main, s, root)
        s.updated_at = File.mtime(main)
      end
      child = id == mod.session_id(path) ? nil : mod.session_id(path)
      if child
        s.subagents << child
        s.extra_paths << path
      end
      s.updated_at = [s.updated_at, File.mtime(path)].compact.max
      add_hits(s, scans[path], opts, child) unless opts[:list]
    end
  end

  def tool_module(tool)
    case tool
    when "claude" then Claude
    when "agy" then Agy
    else Codex
    end
  end


  # A word found only in a session's cwd (the repo name in "482 example-app") is metadata, so the
  # session is dropped. Say so and say which --repo to put in its place. Only the replacement is
  # given, not a whole command, so the other options (--since, --include-self, ...) stay as typed
  def cwd_only_notes(sessions, terms, opts)
    notes = []
    terms.each do |t|
      in_cwd = Matcher.new([t], opts[:ignore_case])
      others = terms.reject { |o| o == t }
      matched = sessions.select do |s|
        s.cwd && in_cwd.any?(s.cwd) && !s.terms.include?(t) && others.all? { |o| s.terms.include?(o) }
      end
      next if matched.empty?

      n = matched.size
      repo = cwd_spelling(matched.first.cwd, t, opts[:ignore_case])
      # --repo=VALUE, so a value starting with "-" is not read as an option
      arg = repo.start_with?("-") ? "--repo=#{Shellwords.escape(repo)}" : "--repo #{Shellwords.escape(repo)}"
      what = others.empty? ? "to list the sessions there, replace the word (and its -e, if any) with --list #{arg}" : "to narrow by directory, replace the word (and its -e, if any) with #{arg}"
      notes << "session-grep: \"#{t}\" appears only in the cwd of #{n} session#{n == 1 ? '' : 's'}; #{what}"
    end
    notes
  end

  # --repo is case-sensitive even with -i, so suggest the word as the cwd spells it. The cwd is compared
  # piece by piece rather than by position in cwd.downcase, which can be longer than cwd (e.g. "İ")
  def cwd_spelling(cwd, word, ignore_case)
    return word unless ignore_case

    target = word.downcase
    n = word.length
    i = 0
    while i + n <= cwd.length
      piece = cwd[i, n]
      return piece if piece.downcase == target

      i += 1
    end
    word
  end

  HISTORY_SHOWN = 5

  # One session's prompts in history.jsonl (or one prompt, for old entries without sessionId)
  class HistoryPrompts
    attr_accessor :sid, :project, :time, :text, :terms

    def initialize(sid, project)
      @sid = sid
      @project = project
      @time = nil
      @text = nil
      @terms = []
    end
  end

  # Claude Code deletes session logs after cleanupPeriodDays (30 by default), but the prompts typed in
  # them stay in ~/.claude/history.jsonl. When the logs match nothing, point at the prompts of sessions
  # whose log is gone and that have every word, so the time and directory can still be traced
  def history_notes(terms, opts)
    return [] unless opts[:tools].include?("claude")

    path = File.join(File.dirname(opts[:claude_dir]), "history.jsonl")
    return [] unless File.file?(path)

    matcher = Matcher.new(terms, opts[:ignore_case])
    gone = history_groups(path, terms, matcher, opts).select { |g| terms.all? { |t| g.terms.include?(t) } }
    return [] if gone.empty?

    gone = gone.each_with_index.sort_by { |g, i| [g.time, i] }.map(&:first)
    home = Dir.home
    notes = ["session-grep: no session logs match, but #{path.sub(home, '~')} has prompts with every word " \
             "from sessions whose logs are gone (Claude Code deletes logs older than cleanupPeriodDays, " \
             "30 days by default). They can't be resumed; the time and directory may lead to the work:"]
    notes << "  (+#{gone.size - HISTORY_SHOWN} older)" if gone.size > HISTORY_SHOWN
    gone.last(HISTORY_SHOWN).each do |g|
      notes << "  #{g.time.localtime.strftime('%Y-%m-%d %H:%M')}  #{g.project.sub(home, '~')}  " \
               "#{g.sid ? g.sid[0, 8] : '?'}  #{snippet(g.text, matcher, 100)}"
    end
    notes
  end

  # The prompts in history.jsonl with a word, in range, from sessions whose log is gone, grouped by
  # session (a prompt without sessionId is a group of its own). Each group keeps its latest prompt
  def history_groups(path, terms, matcher, opts)
    live = Claude.files(opts[:claude_dir], nil).to_set { |f| Claude.session_id(f) }
    groups = {}
    n = 0
    rg_lines([path], terms, opts[:ignore_case]) do |_, line|
      n += 1
      rec = parse_json(line)
      next unless rec.is_a?(Hash) && rec["display"].is_a?(String) && rec["timestamp"].is_a?(Integer)

      found = matcher.found(rec["display"])
      next if found.empty?

      time = Time.at(rec["timestamp"] / 1000)
      next unless time_in_range?(time, opts)

      project = rec["project"].to_s
      next if opts[:cwd] && !project.include?(opts[:cwd])

      sid = rec["sessionId"].is_a?(String) && !rec["sessionId"].empty? ? rec["sessionId"] : nil
      next if sid && (live.include?(sid) || excluded?(sid, opts))

      g = (groups[sid || "line #{n}"] ||= HistoryPrompts.new(sid, project))
      g.terms = (g.terms + found).uniq
      if g.time.nil? || time >= g.time
        g.time = time
        g.text = rec["display"]
      end
    end
    groups.values
  end

  # The latest last message of several logs (a codex conversation and its subagents)
  def latest_message_at(paths, mod)
    times = paths.uniq.filter_map { |path| last_message_at(path, mod) }
    times.max_by { |ts| parse_ts(ts) || Time.at(0) }
  end
end
