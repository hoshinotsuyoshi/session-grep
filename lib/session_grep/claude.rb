# frozen_string_literal: true

# Claude Code logs (~/.claude/projects)

module SessionGrep
  module Claude
    # Which lines can hold a message, in one place. classify reads messages only from these record
    # types (an attachment only when it is a queued prompt, see queued_prompt?), and message_line? /
    # meta_line? look for MESSAGE_MARKS, made from the same names, in a compact line without parsing
    # it. A queued prompt is marked by its key only: its value may follow a space, and queued_prompt?
    # judges it after parsing
    USER_TYPE = "user"
    ASSISTANT_TYPE = "assistant"
    ATTACHMENT_TYPE = "attachment"
    QUEUED_PROMPT_KEY = "commandMode"
    MESSAGE_MARKS = ([USER_TYPE, ASSISTANT_TYPE].map { |t| %("type":"#{t}") } + [%("#{QUEUED_PROMPT_KEY}")]).freeze
    # User text that is not human input (user_text_kind), and the wrapper pasted text comes in
    META_PREFIXES = [
      "<task-notification>", "<local-command-", "<bash-stdout>", "<bash-stderr>",
      "<system-reminder>", "<user-prompt-submit-hook>"
    ].freeze
    PASTED_OPEN = /\A\s*<pasted_content id="\d+">/

    module_function

    # Regexp that narrows project directory names from a cwd substring.
    # A directory name is the cwd with every non-alphanumeric character replaced by "-"
    def dir_pattern(cwd_filter)
      return nil if cwd_filter.nil? || cwd_filter.empty?

      Regexp.new(cwd_filter.chars.map { |c| c.match?(/[A-Za-z0-9]/) ? Regexp.escape(c) : "." }.join)
    end

    def files(root, cwd_filter)
      pat = dir_pattern(cwd_filter)
      Dir.glob(File.join(root, "*")).select { |d| File.directory?(d) && (pat.nil? || File.basename(d).match?(pat)) }
         .flat_map { |d| Dir.glob(File.join(d, "*.jsonl")) + Dir.glob(File.join(d, "*", "subagents", "*.jsonl")) }
    end

    # For a subagent file, return the parent session's file
    def parent_path(path)
      return nil unless File.basename(File.dirname(path)) == "subagents"

      session_dir = File.dirname(File.dirname(path))
      "#{session_dir}.jsonl"
    end

    def metadata_path(path)
      parent = parent_path(path)
      parent && File.exist?(parent) ? parent : path
    end

    def text_of(content)
      return content if content.is_a?(String)
      return "" unless content.is_a?(Array)

      content.map do |c|
        next "" unless c.is_a?(Hash)

        c["text"] || c["thinking"] || (c["input"] && JSON.generate(c["input"])) ||
          (c["content"].is_a?(String) ? c["content"] : text_of(c["content"]))
      end.join("\n")
    end

    # Turn one JSON line into (kind, text)
    def classify(rec)
      msg = rec["message"].is_a?(Hash) ? rec["message"] : {}
      content = msg["content"]
      case rec["type"]
      when USER_TYPE
        # Injected skill bodies, compact summaries, etc.
        return ["meta", text_of(content)] if rec["isMeta"] || rec["isCompactSummary"]

        classify_user(content)
      when ASSISTANT_TYPE then classify_assistant(content)
      when ATTACHMENT_TYPE
        a = rec["attachment"]
        return ["meta", nil] unless queued_prompt?(a)

        text = text_of(a["prompt"])
        [user_text_kind(text), text]
      else
        ["meta", nil]
      end
    end

    def classify_user(content)
      if content.is_a?(String)
        [user_text_kind(content), content]
      elsif content.is_a?(Array) && content.any? { |c| c.is_a?(Hash) && c["type"] == "tool_result" }
        ["tool", text_of(content)]
      else
        # In the desktop app and elsewhere, a <system-reminder> text block precedes human input.
        # Classify what remains without it; if nothing remains, it is meta
        blocks = Array(content)
        rest = blocks.reject do |c|
          c.is_a?(Hash) && c["type"] == "text" && SessionGrep.starts_with_any?(c["text"], META_PREFIXES)
        end
        return ["meta", text_of(blocks)] if rest.empty?

        [user_text_kind(text_of(rest)), text_of(rest)]
      end
    end

    def classify_assistant(content)
      types = Array(content).map { |c| c.is_a?(Hash) ? c["type"] : nil }
      if types.include?("text") then ["agent", text_of(content)]
      elsif types.include?("tool_use") then ["tool", text_of(content)]
      elsif types.include?("thinking") then ["thinking", text_of(content)]
      else ["meta", text_of(content)]
      end
    end

    # A prompt typed while the agent was working, delivered between tool calls: logged as an
    # attachment, not a user line. The same shape from a subagent carries isMeta and stays meta
    def queued_prompt?(attachment)
      attachment.is_a?(Hash) && attachment["type"] == "queued_command" &&
        attachment[QUEUED_PROMPT_KEY] == "prompt" && !attachment["isMeta"]
    end

    # The kind of user text, judged without the wrapper of pasted text
    def user_text_kind(text)
      SessionGrep.user_text_kind(text.sub(PASTED_OPEN, ""), META_PREFIXES)
    end

    # Whether a compact line can hold a message (MESSAGE_MARKS)
    def message_line?(line)
      MESSAGE_MARKS.any? { |m| line.include?(m) }
    end

    # Every line is read. A fork's copies are told apart later by uuid (merge_fork_copies)
    def skip?(_rec)
      false
    end

    # A session created by /branch holds copies of the original's lines with forkedFrom (/fork doesn't
    # add it). Returns the original's id, or nil
    def fork_origin(rec)
      rec["forkedFrom"].is_a?(Hash) ? rec["forkedFrom"]["sessionId"] : nil
    end

    # :meta when the line can't be a message, judged without parsing: classify only finds messages in
    # user and assistant lines and queued prompts, and a JSON string can't hold a bare `"type":"user"`
    # (its quotes would be escaped), so a compact line without any of message_line?'s marks can only be
    # meta. Lines written with spaces (no `"type":"` at all) and lines with forkedFrom (they give the
    # fork origin and their uuid) are parsed
    def meta_line?(line)
      return nil unless line.include?('"type":"')
      return nil if message_line?(line) || line.include?('"forkedFrom"')

      :meta
    end

    UUID_KEY = '"uuid":"'

    # The uuid of a line judged without parsing, so a fork's copy of it is counted once: the last
    # `"uuid":"<36 chars>"`. Claude writes the line's own uuid after nested objects (checked on real
    # logs), and a key inside a JSON string would have escaped quotes
    def line_uuid(line)
      i = line.rindex(UUID_KEY)
      return nil unless i

      u = line[i + UUID_KEY.size, 36]
      u && line[i + UUID_KEY.size + 36] == '"' && u.match?(/\A[0-9a-f-]{36}\z/) ? u : nil
    end

    TITLE_MARK = '"type":"ai-title"'

    # The title of each file: its last ai-title line, found with one rg run over all the files.
    # Returns { file => [title] } (the array tells a title of null from no ai-title line)
    def title_map(paths)
      found = {}
      SessionGrep.rg_lines(paths, [TITLE_MARK], false) do |file, line|
        next unless title_line?(line)

        rec = SessionGrep.parse_json(line)
        found[file] = [rec["aiTitle"]] if rec && rec["type"] == "ai-title"
      end
      found
    end

    def title_line?(line)
      line.include?(TITLE_MARK) && line.bytesize < 10_000
    end

    # Read session info (cwd, branch, start time, first prompt, fork origin) from the start of the
    # file, stopping once cwd, branch and first prompt are known. The title comes from title_map(), since
    # it can be anywhere. Large lines (tool output etc.) are not parsed as JSON
    def read_meta(path, session, titles)
      session.path ||= path
      title = titles[path]
      session.title = title.first if title
      File.foreach(path) do |line|
        next if title_line?(line)
        break if session.cwd && session.branch && session.first_prompt
        next if line.bytesize > 200_000

        rec = SessionGrep.parse_json(line)
        next unless rec

        session.forked_from ||= rec.dig("forkedFrom", "sessionId") if rec["forkedFrom"].is_a?(Hash)
        if session.cwd.nil? && rec["cwd"]
          session.cwd = rec["cwd"]
          session.started_at ||= rec["timestamp"]
        end
        session.branch ||= rec["gitBranch"]
        next unless session.first_prompt.nil? && rec["type"] == USER_TYPE

        kind, text = classify(rec)
        session.first_prompt = SessionGrep.truncate(text) if kind == "human" && !text.to_s.strip.empty?
      end
    end

    # When the conversation started (for --until): the timestamp of the first line with a cwd, the
    # line read_meta takes started_at from. nil when no such line has one. Kept per path, since every
    # subagent log of a session asks for the parent's
    def start_time(path)
      @start ||= {}
      return @start[path] if @start.key?(path)

      @start[path] = read_start_time(path)
    end

    def read_start_time(path)
      File.foreach(path) do |line|
        next if line.bytesize > 200_000 || !line.include?('"cwd"') || title_line?(line)

        rec = SessionGrep.parse_json(line)
        return SessionGrep.parse_ts(rec["timestamp"]) if rec && rec["cwd"]
      end
      nil
    end

    # Get the sessionId from the path (file name = sessionId; for subagents, the parent directory name)
    def session_id(path)
      parent = parent_path(path)
      File.basename(parent || path, ".jsonl")
    end

    def agent_id(path)
      parent_path(path) ? File.basename(path, ".jsonl").delete_prefix("agent-") : nil
    end

    # The session a file's matches belong to
    def group_key(path)
      session_id(path)
    end
  end
end
