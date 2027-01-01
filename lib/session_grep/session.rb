# frozen_string_literal: true

module SessionGrep
  class Session
    attr_accessor :tool, :id, :cwd, :branch, :started_at, :updated_at, :title,
                  :first_prompt, :path, :hits, :counts, :subagents, :terms,
                  :forked_from, :last_message_at, :line_kinds, :copied, :extra_paths

    def initialize(tool:, id:)
      @tool = tool
      @id = id
      @hits = []
      @counts = Hash.new(0)
      @subagents = []
      @terms = Set.new
      @line_kinds = {}
      @copied = {}
      @extra_paths = []
    end

    # Time used for sorting and the heading: the last message (or the log's mtime if none)
    def sort_time
      (last_message_at && SessionGrep.parse_ts(last_message_at)) || updated_at
    end

    def resume_command
      cmd = case tool
            when "claude" then "claude --resume #{id}"
            when "agy" then "agy --resume #{id}"
            else "codex resume #{id}"
            end
      cwd ? "cd #{Shellwords.escape(cwd)} && #{cmd}" : cmd
    end

    def to_h(kinds)
      {
        tool: tool, session_id: id, cwd: cwd, cwd_exists: cwd ? Dir.exist?(cwd) : false,
        branch: branch, started_at: started_at, last_message_at: last_message_at,
        updated_at: updated_at&.utc&.iso8601, title: title, first_prompt: first_prompt,
        forked_from: forked_from,
        hits: hits.select { |h| kinds.include?(h.kind) }.map { |h| h.to_h.except(:uuid, :terms).compact },
        hit_counts: counts, subagents: subagents.uniq,
        resume: resume_command, path: path
      }
    end
  end
end
