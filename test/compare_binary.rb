# frozen_string_literal: true

# Runs bin/session-grep and a compiled binary on the same synthetic logs with the same arguments,
# and fails unless stdout, stderr and the exit status are identical.
#
#   ruby test/compare_binary.rb /path/to/session-grep [SCALE]

require "json"
require "open3"
require "time"
require "tmpdir"
require_relative "synthetic_logs"

binary = File.expand_path(ARGV.fetch(0) { abort "usage: ruby test/compare_binary.rb BINARY [SCALE]" })
scale = Integer(ARGV.fetch(1, "2"))
script = File.expand_path("../bin/session-grep", __dir__)

Dir.mktmpdir do |dir|
  logs = SyntheticLogs.generate(dir, scale: scale)
  agy_dir = File.join(dir, "antigravity-cli")
  agy_id = "aaaaaaaa-2222-4222-8222-222222222222"
  agy_log = File.join(agy_dir, "brain", agy_id, ".system_generated", "logs", "transcript_full.jsonl")
  agy_time = Time.utc(2026, 2, 1)
  SyntheticLogs.write(agy_log, [
    { step_index: 0, source: "USER_EXPLICIT", type: "GENERIC", created_at: agy_time.iso8601, content: "zephyr 例題" },
    { step_index: 1, source: "MODEL", type: "PLANNER_RESPONSE", created_at: agy_time.iso8601,
      content: "例題の結果", thinking: "zephyr example reasoning", tool_calls: [{ name: "example-tool" }] }
  ], agy_time)
  # Prompts whose session logs are gone, next to the Claude projects dir like ~/.claude/history.jsonl
  history = [
    { display: "quince の移行", timestamp: 1_767_000_000_123, project: "/home/u/src/github.com/org-1/proj-01",
      sessionId: "aaaaaaaa-0000-4000-8000-000000000001" },
    { display: "quince と zephyr", timestamp: 1_767_100_000_456, project: "/home/u/src/github.com/org-0/proj-00" }
  ]
  File.write(File.join(File.dirname(logs[:claude_dir]), "history.jsonl"), history.map { |h| "#{JSON.generate(h)}\n" }.join)
  env = { "SESSION_GREP_CLAUDE_DIR" => logs[:claude_dir], "SESSION_GREP_CODEX_DIR" => logs[:codex_dir],
          "SESSION_GREP_AGY_DIR" => agy_dir,
          "TZ" => "Asia/Tokyo", "CLAUDE_CODE_SESSION_ID" => "" }
  claude_id = File.basename(Dir.glob(File.join(logs[:claude_dir], "*", "*.jsonl")).min, ".jsonl")
  codex_id = Dir.glob(File.join(logs[:codex_dir], "sessions", "**", "*.jsonl")).min[/([0-9a-f-]{36})\.jsonl\z/, 1]

  cases = [
    %w[zephyr],
    %w[-i ZEPHYR],
    %w[zephyr 猫柳],
    %w[-e zephyr -e quokka],
    %w[--all --json zephyr],
    %w[--all -i 猫柳],
    %w[--json quokka],
    %w[--tool codex zephyr],
    %w[--tool codex --no-subagents zephyr],
    %w[--tool codex --json -e zephyr -e 猫柳],
    %w[--list --tool codex --json --since 2026-01-01],
    %w[--tool agy --all --json zephyr 例題],
    ["--tool", "agy", "--show", agy_id, "--all", "--full", "--json"],
    %w[--tool claude --no-subagents quokka],
    %w[--cwd proj-03 zephyr],
    %w[--since 2026-01-20 --until 2026-02-10 zephyr],
    %w[--limit 3 --hits 5 zephyr],
    ["--exclude-session", claude_id[0, 8], "zephyr"],
    ["--show", claude_id],
    ["--show", claude_id, "--json", "--full"],
    ["--show", codex_id[0, 13], "--all"],
    %w[absentterm],
    %w[zephyr proj-03],
    %w[-i zephyr PROJ-03],
    %w[-e -x -e zephyr],
    %w[--tool claude proj-03],
    %w[quince],
    %w[-i QUINCE --cwd proj-01],
    %w[--json quince zephyr],
    %w[--since bogus zephyr],
    %w[--hits x zephyr],
    %w[--help],
    %w[--version],
    %w[--list --cwd proj-03 --since 2026-01-20],
    %w[--list --json --since 2026-01-20 --limit 3],
    %w[--list],
    %w[--list zephyr --since 2026-01-20],
    %w[--since 2026-01-20],
  ]

  failures = cases.count do |args|
    ruby = Open3.capture3(env, RbConfig.ruby, script, *args)
    bin = Open3.capture3(env, binary, *args)
    same = ruby[0] == bin[0] && ruby[1] == bin[1] && ruby[2].exitstatus == bin[2].exitstatus
    puts "#{same ? 'same' : 'DIFF'}  exit #{ruby[2].exitstatus}  #{ruby[0].lines.size} lines  #{args.join(' ')}"
    unless same
      %w[stdout stderr].each_with_index do |name, i|
        next if ruby[i] == bin[i]

        r = ruby[i].lines
        b = bin[i].lines
        at = r.each_index.find { |j| r[j] != b[j] } || r.size
        puts "  #{name} first differs at line #{at + 1}:", "  ruby:   #{r[at].to_s[0, 300]}", "  binary: #{b[at].to_s[0, 300]}"
      end
      puts "  exit: ruby #{ruby[2].exitstatus}, binary #{bin[2].exitstatus}" if ruby[2].exitstatus != bin[2].exitstatus
    end
    !same
  end

  puts "#{cases.size - failures}/#{cases.size} cases identical"
  exit(failures.zero? ? 0 : 1)
end
