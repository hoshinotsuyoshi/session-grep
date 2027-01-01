# frozen_string_literal: true

# session-grep: search past Claude Code, codex and Antigravity CLI session logs (jsonl) for words and
# print, per session, what it was about and the command to resume it. bin/session-grep runs main;
# this file loads the parts in lib/session_grep/.
#
# For speed, rg prints only the lines containing a word, and of those only lines that can be a
# message are parsed as JSON.

require "json"
require "optparse"
require "set"
require "shellwords"
require "time"

module SessionGrep
  # Bump this before tagging a release: the release workflow fails when the tag (vX.Y.Z) differs
  VERSION = "0.1.8"
  SNIPPET_WIDTH = 160
  VISIBLE_KINDS = %w[human hc agent].freeze
  ALL_KINDS = %w[human hc agent tool thinking meta].freeze
  MESSAGE_KINDS = %w[human hc agent].freeze
  TOOLS = %w[claude codex agy].freeze

  # Messages between agents (e.g. SendMessage), in any tool (user_text_kind)
  HC_PREFIXES = ["<hc from=", "<hc>", "<teammate-message", "Another Claude session sent a"].freeze

  # uuid: the line's uuid (a fork copies lines with the same uuid). also_in: the other sessions that
  # hold the same line, shown with it. terms: the words in the message, used to choose which hits
  # text output shows (not printed)
  Hit = Struct.new(:kind, :ts, :text, :agent_id, :uuid, :also_in, :terms, keyword_init: true)
end

require_relative "session_grep/matcher"
require_relative "session_grep/session"
require_relative "session_grep/text"
require_relative "session_grep/scan"
require_relative "session_grep/claude"
require_relative "session_grep/codex"
require_relative "session_grep/agy"
require_relative "session_grep/search"
require_relative "session_grep/output"
require_relative "session_grep/show"
require_relative "session_grep/cli"
