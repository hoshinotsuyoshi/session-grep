# frozen_string_literal: true

# codex logs (~/.codex)

module SessionGrep
  module Codex
    # Which lines hold messages, in one place: a message is a response_item line whose payload is a
    # message. event_msg repeats the same messages, so it is skipped (skip?, meta_line?). classify,
    # message_line? and meta_line? read these (message_line? as marks made from the same names)
    ITEM_TYPE = "response_item"
    DUPLICATE_TYPE = "event_msg"
    MESSAGE_PAYLOAD = "message"
    ITEM_MARK = %("type":"#{ITEM_TYPE}")
    MESSAGE_MARK = %("type":"#{MESSAGE_PAYLOAD}")
    # role=user text that codex injected (user_text_kind)
    META_PREFIXES = [
      "# AGENTS.md instructions", "<environment_context>", "<user_instructions>",
      "<turn_aborted>", "<user_shell_command>"
    ].freeze

    module_function

    def files(root)
      Dir.glob(File.join(root, "sessions", "*", "*", "*", "*.jsonl"))
    end

    # The id in rollout-<time>-<id>.jsonl
    def session_id(path)
      File.basename(path, ".jsonl")[/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/] ||
        File.basename(path, ".jsonl")
    end

    # The session_meta payload on the first line ({} for a log without one). Kept per path, since the
    # search asks for it more than once
    def meta(path)
      @meta ||= {}
      @meta[path] ||= begin
        line = File.open(path, "rb") { |f| f.gets }.to_s.force_encoding(Encoding::UTF_8)
        rec = line.include?('"subagent"') ? SessionGrep.parse_json(line) : nil
        p = rec.is_a?(Hash) && rec["type"] == "session_meta" ? rec["payload"] : nil
        p.is_a?(Hash) ? p : {}
      end
    end

    # For a subagent's log, the id of the thread above it: the root thread (session_id) when the log
    # has it, else the parent. nil for a session that isn't a subagent, or an older subagent log that
    # doesn't say its parent (such as a review subagent)
    def parent_id(path)
      p = meta(path)
      src = p["source"]
      sub = src.is_a?(Hash) ? src["subagent"] : nil
      return nil unless sub

      root = p["session_id"]
      return root if root.is_a?(String) && !root.empty? && root != p["id"]

      spawn = sub.is_a?(Hash) ? sub["thread_spawn"] : nil
      parent = p["parent_thread_id"] || (spawn.is_a?(Hash) ? spawn["parent_thread_id"] : nil)
      parent.is_a?(String) && !parent.empty? ? parent : nil
    end

    # Keep the logs as { id => path }, for following a subagent up to its root thread
    def use_index(paths)
      @index = paths.to_h { |f| [session_id(f), f] }
      @children = nil
    end

    # When the conversation started (for --until): the root thread's session_meta timestamp, since a
    # subagent's matches are shown under the root. nil when the log doesn't say
    def start_time(path)
      root = index_path(group_key(path)) || path
      @start ||= {}
      return @start[root] if @start.key?(root)

      # The first line that isn't blank (read_meta skips blank lines too)
      line = File.open(root, "rb") do |f|
        l = f.gets
        l = f.gets while l && l.strip.empty?
        l
      end.to_s.force_encoding(Encoding::UTF_8)
      rec = SessionGrep.parse_json(line)
      p = rec.is_a?(Hash) && rec["type"] == "session_meta" ? rec["payload"] : nil
      @start[root] = p.is_a?(Hash) ? SessionGrep.parse_ts(p["timestamp"]) : nil
    end

    def index_path(id)
      (@index || {})[id]
    end

    # The subagent logs of a root thread, in any time range (for the conversation's last message).
    # Built once from every log's first line; a line without "subagent" is not parsed
    def subagent_paths(root_id)
      @children ||= begin
        c = {}
        (@index || {}).each_value do |f|
          id = group_key(f)
          (c[id] ||= []) << f unless id == session_id(f)
        end
        c
      end
      @children[root_id] || []
    end

    # The id a log's matches are grouped under: the root thread of its conversation. A subagent that
    # names only its parent is followed up through the parents' logs (use_index)
    def group_key(path, depth = 0)
      parent = parent_id(path)
      return session_id(path) unless parent

      up = index_path(parent)
      up && up != path && depth < 16 ? group_key(up, depth + 1) : parent
    end

    def titles(root)
      @titles ||= {}
      @titles[root] ||= begin
        t = {}
        idx = File.join(root, "session_index.jsonl")
        if File.exist?(idx)
          File.foreach(idx) do |line|
            rec = SessionGrep.parse_json(line)
            t[rec["id"]] = rec["thread_name"] if rec && rec["id"]
          end
        end
        t
      end
    end

    def text_of(content)
      Array(content).map { |c| c.is_a?(Hash) ? (c["text"] || "") : c.to_s }.join("\n")
    end

    def classify(rec)
      p = rec["payload"].is_a?(Hash) ? rec["payload"] : {}
      return ["meta", nil] unless rec["type"] == ITEM_TYPE

      case p["type"]
      when MESSAGE_PAYLOAD
        text = text_of(p["content"])
        case p["role"]
        when "user" then [SessionGrep.user_text_kind(text, META_PREFIXES), text]
        when "assistant" then ["agent", text]
        else ["meta", text]
        end
      when "reasoning"
        ["thinking", Array(p["summary"]).map { |s| s.is_a?(Hash) ? s["text"] : s }.join("\n")]
      when "function_call", "custom_tool_call", "local_shell_call"
        ["tool", p["arguments"] || p["input"] || JSON.generate(p["action"] || {})]
      when "function_call_output", "custom_tool_call_output"
        out = p["output"]
        ["tool", out.is_a?(String) ? out : JSON.generate(out)]
      else
        ["tool", nil]
      end
    end

    def message_line?(line)
      line.include?(ITEM_MARK) && line.include?(MESSAGE_MARK)
    end

    def skip?(rec)
      rec["type"] == DUPLICATE_TYPE
    end

    def fork_origin(_rec)
      nil
    end

    def line_uuid(_line)
      nil
    end

    # Judged from the top-level type, read from the start of the line (codex puts it before payload):
    # :skip for DUPLICATE_TYPE, :meta for any type other than ITEM_TYPE, nil (parse it) otherwise
    def meta_line?(line)
      type = SessionGrep.top_level_type(line)
      return nil if type.nil? || type == ITEM_TYPE

      type == DUPLICATE_TYPE ? :skip : :meta
    end

    def read_meta(path, session, root)
      session.path ||= path
      session.title ||= titles(root)[session.id]
      File.foreach(path) do |line|
        rec = SessionGrep.parse_json(line)
        next unless rec

        if rec["type"] == "session_meta"
          p = rec["payload"] || {}
          session.cwd ||= p["cwd"]
          session.branch ||= p.dig("git", "branch")
          session.started_at ||= p["timestamp"]
          session.forked_from ||= p["forked_from_id"]
          src = p["source"]
          # A subagent whose parent isn't known is listed as a session of its own and marked here
          if src.is_a?(Hash) && src["subagent"] && parent_id(path).nil?
            session.subagents << "codex:#{src['subagent']}"
          end
          next
        end
        next unless rec["type"] == ITEM_TYPE

        kind, text = classify(rec)
        if kind == "human" && !text.to_s.strip.empty?
          session.first_prompt = SessionGrep.truncate(text)
          break
        end
      end
    end
  end
end
