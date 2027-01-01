# frozen_string_literal: true

# Antigravity CLI logs (~/.gemini/antigravity-cli)

module SessionGrep
  module Agy
    UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
    # Which steps are messages, in one place: classify judges a step by its source (TOOL_* types are
    # tool steps), and message_line? looks for the same sources, quoted, in a line without parsing it.
    # Agy injects no user text of its own, so no user text is meta (user_text_kind)
    USER_SOURCE = "USER_EXPLICIT"
    MODEL_SOURCE = "MODEL"
    TOOL_TYPE_PREFIX = "TOOL_"
    MESSAGE_MARKS = [USER_SOURCE, MODEL_SOURCE].map { |s| %("#{s}") }.freeze
    META_PREFIXES = [].freeze

    module_function

    # Pass explicit paths to rg so it reads the hidden directory without walking chunks.
    def files(root)
      brain = File.join(root, "brain")
      return [] unless File.directory?(brain)

      entries = begin
        Dir.children(brain)
      rescue SystemCallError
        return []
      end
      entries.sort.filter_map do |id|
        next unless id.match?(UUID)

        dir = File.join(brain, id, ".system_generated", "logs")
        full = File.join(dir, "transcript_full.jsonl")
        short = File.join(dir, "transcript.jsonl")
        if File.file?(full) && File.readable?(full)
          full
        elsif File.file?(short) && File.readable?(short)
          short
        end
      end
    end

    def use_index(paths, root)
      @index = paths.to_h { |f| [session_id(f), f] }
      @summaries = paths.empty? ? {} : summaries(root)
      @starts = {}
      @groups = {}
      @children = nil
      @representatives = {}
    end

    def summaries(root)
      db = File.expand_path(File.join(root, "conversation_summaries.db"))
      return {} unless File.file?(db)

      query = "SELECT conversation_id, title, workspace_uris, parent_conversation_id FROM conversation_summaries"
      args = ["sqlite3", "-batch", "-init", File::NULL, "-readonly", "-json", db, query]
      output = IO.popen(args, "rb", err: File::NULL, &:read)
      unless $?.success?
        # SQLite may need to create sidecars even in read-only mode. Retry without locking
        # only for a WAL-mode database without an existing WAL. A rollback-journal database
        # needs locking to avoid reading changes that an active writer hasn't committed.
        return {} if File.exist?("#{db}-wal")

        header = File.binread(db, 20)
        return {} unless header.start_with?("SQLite format 3\0") && header.getbyte(18) == 2 && header.getbyte(19) == 2

        escaped = db.b.gsub(/[^A-Za-z0-9._~\/-]/) { |byte| format("%%%02X", byte.getbyte(0)) }
        args[-2] = "file:#{escaped}?mode=ro&immutable=1"
        output = IO.popen(args, "rb", err: File::NULL, &:read)
        return {} unless $?.success?
      end

      rows = SessionGrep.parse_json(output.force_encoding(Encoding::UTF_8))
      return {} unless rows.is_a?(Array)

      rows.to_h { |row| [row["conversation_id"], row] }
    rescue SystemCallError
      {}
    end

    def session_id(path)
      File.basename(File.dirname(File.dirname(File.dirname(path))))
    end

    def parent_id(path)
      summary_parent(session_id(path))
    end

    def summary_parent(id)
      parent = @summaries.dig(id, "parent_conversation_id")
      parent if parent.is_a?(String) && parent != id && parent.match?(UUID)
    end

    def index_path(id)
      @index[id]
    end

    def group_key(path)
      own = session_id(path)
      @groups[own] ||= begin
        id = own
        seen = []
        while (parent = summary_parent(id))
          cycle = seen.index(id)
          return seen[cycle..].min if cycle

          seen << id
          id = parent
        end
        id
      end
    end

    def subagent_paths(root_id)
      @children ||= begin
        children = {}
        @index.each do |id, path|
          root = group_key(path)
          (children[root] ||= []) << path unless id == root
        end
        children
      end
      @children[root_id] || []
    end

    # With no root log, use the earliest eligible child that recorded a start.
    # Fall back to mtime if none of those children recorded one.
    def conversation_path(root_id, opts = nil)
      root = index_path(root_id)
      return root if root

      key = [root_id, opts && opts[:exclude]]
      @representatives[key] ||= begin
        paths = subagent_paths(root_id)
        paths = paths.reject { |f| SessionGrep.excluded?(session_id(f), opts) } if opts
        paths.min_by do |path|
          started = start_time(path)
          [started ? 0 : 1, started || File.mtime(path), path]
        end
      end
    end

    # The summary can list more than one local workspace. Decode file URI escapes without
    # interpreting a literal '+' as a space.
    def workspaces(id)
      uris = @summaries.dig(id, "workspace_uris")
      return [] unless uris.is_a?(String)

      Array(SessionGrep.parse_json(uris)).filter_map do |uri|
        next unless uri.is_a?(String)

        path = uri[/\Afile:\/\/(?:localhost)?(\/[^?#]*)\z/i, 1]
        next unless path

        decoded = path.b.gsub(/%[0-9a-f]{2}/i) { |escape| escape[1, 2].to_i(16).chr }
                      .force_encoding(Encoding::UTF_8)
        decoded if decoded.valid_encoding? && !decoded.include?("\0")
      end
    end

    def read_meta(path, session, _root)
      session.path = path
      session.title = @summaries.dig(session.id, "title")
      session.cwd = workspaces(session.id).first
      File.foreach(path) do |line|
        rec = SessionGrep.parse_json(line)
        next unless rec.is_a?(Hash)

        session.started_at ||= rec["created_at"] if session.started_at.nil? && SessionGrep.parse_ts(rec["created_at"])
        kind, text = classify(rec)
        if kind == "human" && !text.strip.empty?
          session.first_prompt ||= SessionGrep.truncate(text)
          break if session.started_at
        end
      end
    end

    def start_time(path)
      return @starts[path] if @starts.key?(path)

      @starts[path] = read_start_time(path)
    end

    def read_start_time(path)
      File.foreach(path) do |line|
        rec = SessionGrep.parse_json(line)
        next unless rec.is_a?(Hash)

        ts = SessionGrep.parse_ts(rec["created_at"])
        return ts if ts
      end
      nil
    end

    def field_text(value)
      return value if value.is_a?(String)
      return "" if value.nil? || value == [] || value == {}

      JSON.generate(value)
    end

    def classify(rec)
      text = field_text(rec["content"])
      return ["tool", text] if rec["type"].to_s.start_with?(TOOL_TYPE_PREFIX)

      case rec["source"]
      when USER_SOURCE then [SessionGrep.user_text_kind(text, META_PREFIXES), text]
      when MODEL_SOURCE then ["agent", text]
      else ["meta", text]
      end
    end

    # A single model step can contain a reply, thinking and tool calls.
    def parts(rec)
      kind, text = classify(rec)
      parts = []
      parts << [kind, text] unless text.empty?
      thinking = field_text(rec["thinking"])
      parts << ["thinking", thinking] unless thinking.empty?
      tools = field_text(rec["tool_calls"])
      parts << ["tool", tools] unless tools.empty?
      parts
    end

    def message_line?(line)
      MESSAGE_MARKS.any? { |m| line.include?(m) }
    end

    def meta_line?(_line)
      nil
    end

    def skip?(_rec)
      false
    end

    def fork_origin(_rec)
      nil
    end
  end
end
