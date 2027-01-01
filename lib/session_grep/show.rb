# frozen_string_literal: true

# --show: one session's messages in time order

module SessionGrep
  module_function

  def find_session_file(id, opts)
    found = []
    if opts[:tools].include?("claude")
      claude = Claude.files(opts[:claude_dir], nil).filter_map do |path|
        agent_id = Claude.agent_id(path)
        if agent_id
          next unless opts[:subagents] && agent_id.start_with?(id)

          Claude.metadata_path(path)
        elsif Claude.session_id(path).start_with?(id)
          path
        end
      end.uniq
      found.concat(claude.map { |f| ["claude", f] })
    end
    if opts[:tools].include?("codex")
      all = Codex.files(opts[:codex_dir])
      Codex.use_index(all) if opts[:subagents]
      found.concat(find_conversation_files(id, opts, "codex", Codex, all))
    end
    if opts[:tools].include?("agy")
      all = Agy.files(opts[:agy_dir])
      Agy.use_index(all, opts[:agy_dir])
      found.concat(find_conversation_files(id, opts, "agy", Agy, all))
    end
    raise "session not found: #{id}" if found.empty?
    raise "id matches more than one session; give a longer prefix: #{found.map(&:last).join(' ')}" if found.size > 1

    found.first
  end

  # With subagents, a root ID can also resolve through its subagents if its own log is gone.
  def find_conversation_files(id, opts, tool, mod, all)
    paths = all.select { |f| mod.session_id(f).start_with?(id) }
    if opts[:subagents]
      conversations = {}
      paths.each { |f| conversations[mod.group_key(f)] ||= f }
      all.each do |f|
        root = mod.group_key(f)
        conversations[root] ||= f if root != mod.session_id(f) && root.start_with?(id)
      end
      paths = conversations.values
    end
    paths.map { |f| [tool, f] }
  end

  def show(id, opts, io = $stdout)
    tool, path = find_session_file(id, opts)
    mod = tool_module(tool)
    conversation_id, paths = show_paths(path, mod, opts)
    path = paths.first
    s = show_session(tool, conversation_id, paths, opts)
    print_show_header(s, opts, io)
    if tool == "claude" && opts[:subagents] && !Claude.parent_path(path)
      paths.concat(Dir.glob(File.join(path.delete_suffix(".jsonl"), "subagents", "*.jsonl")))
    end
    prev = nil
    each_show_message(paths, mod, opts) do |msg|
      if opts[:json]
        record = { kind: msg.kind, ts: msg.ts, text: msg.text }
        record[:agent_id] = msg.agent_id if msg.agent_id
        io.puts JSON.generate(record)
      else
        time, prev = stamp(msg.ts, prev)
        who = msg.agent_id ? "#{msg.kind}@#{msg.agent_id}" : msg.kind
        io.puts "[#{who} #{time}] #{msg.text}"
      end
    end
  end

  # [the id to show, the logs to read (the one with the metadata first)]. A codex or agy conversation
  # is shown from its root with its subagents' logs
  def show_paths(path, mod, opts)
    return [mod.session_id(path), [path]] unless mod != Claude && opts[:subagents]

    conversation_id = mod.group_key(path)
    subagents = mod.subagent_paths(conversation_id).sort
    root = (mod == Agy ? Agy.conversation_path(conversation_id) : mod.index_path(conversation_id)) || path
    [conversation_id, [root] + subagents.reject { |f| f == root }]
  end

  # The session --show prints the heading of, read from paths.first
  def show_session(tool, conversation_id, paths, opts)
    path = paths.first
    mod = tool_module(tool)
    s = Session.new(tool: tool, id: conversation_id)
    case tool
    when "claude" then Claude.read_meta(path, s, Claude.title_map([path]))
    when "codex" then Codex.read_meta(path, s, opts[:codex_dir])
    when "agy"
      Agy.read_meta(path, s, opts[:agy_dir])
      s.subagents = paths.map { |f| Agy.session_id(f) }.reject { |sid| sid == conversation_id }
    end
    s.updated_at = mod == Agy ? paths.map { |f| File.mtime(f) }.max : File.mtime(path)
    s.last_message_at = latest_message_at(paths, mod)
    s
  end

  def print_show_header(s, opts, io)
    if opts[:json]
      io.puts JSON.generate(s.to_h([]).except(:hits, :hit_counts))
    else
      io.puts "#{s.tool}  #{s.id}  #{s.cwd}  #{s.branch}"
      io.puts "  title: #{s.title}" if s.title
      io.puts "  fork of: #{s.forked_from}" if s.forked_from
      io.puts "  resume: #{s.resume_command}"
      io.puts
    end
  end

  def each_show_message(paths, mod, opts)
    messages = []
    merge = paths.size > 1
    paths.each do |path|
      agent_id = mod == Claude ? Claude.agent_id(path) : nil
      # A subagent's messages in its conversation carry its thread or conversation ID
      if mod != Claude
        own = mod.session_id(path)
        agent_id = opts[:subagents] && mod.group_key(path) != own ? own : nil
      end
      File.foreach(path) do |line|
        next if mod != Agy && line.bytesize > 2_000_000

        rec = parse_json(line)
        next unless rec.is_a?(Hash)
        next if mod.skip?(rec)

        record_parts(rec, mod).each do |kind, text|
          next unless opts[:kinds].include?(kind) && !text.to_s.strip.empty?

          body = opts[:full] ? text.to_s : truncate(text, 400)
          msg = Hit.new(kind: kind, ts: record_timestamp(rec, mod), text: body, agent_id: agent_id)
          if merge
            messages << msg
          else
            yield msg
          end
        end
      end
    end
    messages.each_with_index.sort_by { |msg, i| [parse_ts(msg.ts) || Time.at(0), i] }.each do |msg, _|
      yield msg
    end
  end
end
