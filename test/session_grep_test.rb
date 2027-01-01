# frozen_string_literal: true

# Run: ruby test/session_grep_test.rb
#      SG_BIN=/path/to/session-grep ruby test/session_grep_test.rb  (against a compiled binary)
# Run it on Ruby 3.4, 4.0 and 4.1, as CI does (README "Tested with" lists the patch versions)
#
# The fixtures are partly Japanese on purpose: real logs are in the user's language.

require "minitest/autorun"
require "json"
require "open3"
require "tmpdir"
require "fileutils"

SCRIPT = File.expand_path("../bin/session-grep", __dir__)
CLI = ENV["SG_BIN"] ? [File.expand_path(ENV["SG_BIN"])] : [RbConfig.ruby, SCRIPT]
load SCRIPT

class SessionGrepTest < Minitest::Test
  CWD_A = "/Users/x/src/github.com/example-org/app-01"
  CWD_B = "/Users/x/src/github.com/other/repo"
  SID = "11111111-1111-1111-1111-111111111111"
  SID2 = "22222222-2222-2222-2222-222222222222"
  SID3 = "33333333-3333-3333-3333-333333333333"
  SID4 = "44444444-4444-4444-4444-444444444444"
  CODEX_ID = "019a0000-aaaa-7bbb-8ccc-dddddddddddd"
  AGY_ROOT = "aaaaaaaa-1111-4111-8111-111111111111"
  AGY_CHILD = "bbbbbbbb-2222-4222-8222-222222222222"
  AGY_GRANDCHILD = "cccccccc-3333-4333-8333-333333333333"
  # uuids of SID's lines that the fork SID4 copies
  U1 = "aaaaaaaa-0000-4000-8000-000000000001"
  U2 = "aaaaaaaa-0000-4000-8000-000000000002"

  def setup
    @dir = Dir.mktmpdir
    @claude = File.join(@dir, "projects")
    @codex = File.join(@dir, "codex")
    @agy = File.join(@dir, "antigravity-cli")
    build_claude
    build_codex
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def write_jsonl(path, records)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, records.map { |r| JSON.generate(r) }.join("\n") + "\n")
  end

  def user(cwd, sid, content, ts, extra = {})
    { parentUuid: nil, type: "user", cwd: cwd, gitBranch: "main", sessionId: sid, timestamp: ts,
      message: { role: "user", content: content } }.merge(extra)
  end

  def assistant(cwd, sid, content, ts)
    { type: "assistant", cwd: cwd, gitBranch: "main", sessionId: sid, timestamp: ts,
      message: { role: "assistant", content: content } }
  end

  def build_claude
    proj_a = File.join(@claude, CWD_A.gsub(/[^A-Za-z0-9]/, "-"))
    write_jsonl(File.join(proj_a, "#{SID}.jsonl"), [
      { type: "permission-mode", permissionMode: "auto", sessionId: SID },
      { type: "attachment", cwd: CWD_A, sessionId: SID, timestamp: "2026-10-01T00:00:00Z",
        attachment: { content: "skills: banana-skill" } },
      user(CWD_A, SID, "最初の質問です", "2026-10-01T00:00:01Z", uuid: U1),
      user(CWD_A, SID, "banana の件どうなった?", "2026-10-01T00:00:02Z", uuid: U2),
      assistant(CWD_A, SID, [{ type: "text", text: "banana は対応済みです" }], "2026-10-01T00:00:03Z"),
      assistant(CWD_A, SID, [{ type: "tool_use", name: "Bash", input: { command: "rg banana" } }],
                "2026-10-01T00:00:04Z"),
      user(CWD_A, SID, [{ type: "tool_result", content: "banana.txt" }], "2026-10-01T00:00:05Z"),
      user(CWD_A, SID, [{ type: "text", text: "Base directory for this skill: banana" }],
           "2026-10-01T00:00:06Z", isMeta: true),
      user(CWD_A, SID, "<hc from=\"t1 lead\">cherry を調べて", "2026-10-01T00:00:07Z"),
      assistant(CWD_A, SID, [{ type: "text", text: "elder の結果をまとめました" }], "2026-10-01T00:02:00Z"),
      { type: "ai-title", aiTitle: "banana 対応", sessionId: SID }
    ])
    # subagent: the parent is SID
    write_jsonl(File.join(proj_a, SID, "subagents", "agent-afable-1.jsonl"), [
      user(CWD_A, SID, "durian をレビューして", "2026-10-01T00:01:00Z", isSidechain: true, agentId: "afable-1"),
      assistant(CWD_A, SID, [{ type: "text", text: "elder を確認" }], "2026-10-01T00:01:30Z")
    ])
    # Another session that matches only in meta (noise from the skill list)
    proj_b = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"))
    write_jsonl(File.join(proj_b, "#{SID2}.jsonl"), [
      { type: "attachment", cwd: CWD_B, sessionId: SID2, timestamp: "2026-10-02T00:00:00Z",
        attachment: { content: "skills: banana-skill" } },
      user(CWD_B, SID2, "apple の話", "2026-10-02T00:00:01Z")
    ])
    # A session spanning two dates (JST 10-01 23:00 and 10-02 01:00)
    write_jsonl(File.join(proj_a, "#{SID3}.jsonl"), [
      user(CWD_A, SID3, "grape を調べて", "2026-10-01T14:00:00Z"),
      assistant(CWD_A, SID3, [{ type: "text", text: "grape は 2 件" }], "2026-10-01T16:00:00Z")
    ])
    # A session forked from SID with /branch: the copied lines keep their uuid and have forkedFrom
    fork = { forkedFrom: { sessionId: SID, messageUuid: U2 } }
    write_jsonl(File.join(proj_a, "#{SID4}.jsonl"), [
      user(CWD_A, SID4, "最初の質問です", "2026-10-01T00:00:01Z", fork.merge(uuid: U1)),
      user(CWD_A, SID4, "banana の件どうなった?", "2026-10-01T00:00:02Z", fork.merge(uuid: U2)),
      user(CWD_A, SID4, "fig を追加で", "2026-10-05T00:00:00Z")
    ])
  end

  def build_codex
    path = File.join(@codex, "sessions", "2026", "10", "03", "rollout-2026-10-03T10-00-00-#{CODEX_ID}.jsonl")
    msg = ->(role, text) { { type: "response_item", timestamp: "2026-10-03T01:00:00Z",
                             payload: { type: "message", role: role, content: [{ type: "input_text", text: text }] } } }
    write_jsonl(path, [
      { type: "session_meta", timestamp: "2026-10-03T01:00:00Z",
        payload: { id: CODEX_ID, cwd: CWD_A, timestamp: "2026-10-03T01:00:00Z",
                   git: { branch: "feat/x" }, source: "cli" } },
      msg.call("developer", "banana 開発者向け"),
      msg.call("user", "# AGENTS.md instructions for /x\nbanana"),
      msg.call("user", "PR の banana をレビューして"),
      { type: "event_msg", timestamp: "2026-10-03T01:00:01Z",
        payload: { type: "user_message", message: "PR の banana をレビューして" } },
      msg.call("assistant", "banana に問題はありません"),
      { type: "response_item", timestamp: "2026-10-03T01:00:02Z",
        payload: { type: "function_call_output", call_id: "c1", output: "banana.rb" } }
    ])
    File.write(File.join(@codex, "session_index.jsonl"),
               JSON.generate({ id: CODEX_ID, thread_name: "banana レビュー" }) + "\n")
  end

  # SG_BIN=/path/to/binary runs the CLI tests against a compiled binary instead of bin/session-grep.
  # Tests that call SessionGrep methods directly still exercise the Ruby script
  def fixture_env
    { "SESSION_GREP_CLAUDE_DIR" => @claude, "SESSION_GREP_CODEX_DIR" => @codex,
      "SESSION_GREP_AGY_DIR" => @agy, "TZ" => "Asia/Tokyo", "CLAUDE_CODE_SESSION_ID" => "",
      "CODEX_THREAD_ID" => "", "CODEX_SESSION_ID" => "" }
  end

  def run_cli(*args, env: {})
    Open3.capture3(fixture_env.merge(env), *CLI, *args)
  end

  def json_cli(*args, env: {})
    out, err, status = run_cli(*args, "--json", env: env)
    [out.lines.map { |l| JSON.parse(l) }, err, status]
  end

  def test_claude_session_summary_and_kinds
    list, _, status = json_cli("banana", "--tool", "claude")
    assert_equal 0, status.exitstatus
    assert_equal [SID], list.map { |s| s["session_id"] }
    s = list.first
    assert_equal CWD_A, s["cwd"]
    assert_equal "main", s["branch"]
    assert_equal "banana 対応", s["title"]
    assert_equal "最初の質問です", s["first_prompt"]
    assert_equal %w[human agent], s["hits"].map { |h| h["kind"] }
    assert_equal 2, s["hit_counts"]["tool"]
    assert_equal 3, s["hit_counts"]["meta"] # attachment, isMeta, ai-title
    assert_equal "cd #{CWD_A} && claude --resume #{SID}", s["resume"]
  end

  def agy_path(id, name = "transcript_full.jsonl")
    File.join(@agy, "brain", id, ".system_generated", "logs", name)
  end

  def agy_step(index, source, content, ts:, type: "GENERIC", **fields)
    { step_index: index, source: source, type: type, content: content, created_at: ts }.merge(fields)
  end

  def write_agy_summaries
    skip "sqlite3 is required for agy metadata fixtures" unless system("sqlite3", "-version", out: File::NULL, err: File::NULL)

    FileUtils.mkdir_p(@agy)
    db = File.join(@agy, "conversation_summaries.db")
    sql = <<~SQL
      CREATE TABLE conversation_summaries (
        conversation_id TEXT PRIMARY KEY, title TEXT, workspace_uris TEXT,
        last_modified_time TEXT, parent_conversation_id TEXT
      );
      INSERT INTO conversation_summaries VALUES
        ('#{AGY_ROOT}', 'Example cleanup', '["file:///tmp/example%20app+main","file://localhost/tmp/example-secondary"]', NULL, NULL),
        ('#{AGY_CHILD}', 'Example child', '[]', NULL, '#{AGY_ROOT}'),
        ('#{AGY_GRANDCHILD}', 'Example grandchild', '[]', NULL, '#{AGY_CHILD}');
    SQL
    _, err, status = Open3.capture3("sqlite3", "-batch", "-init", File::NULL, db, sql)
    assert status.success?, err
    db
  end

  def test_agy_prefers_full_transcript_and_classifies_step_fields
    start = "2026-10-03T01:00:00Z"
    reply = "2026-10-03T01:00:01Z"
    tail = "2026-10-03T01:00:02Z"
    write_jsonl(agy_path(AGY_ROOT), [
      agy_step(0, "USER_EXPLICIT", "例題の prompt", ts: start),
      agy_step(1, "MODEL", "例題の full-only reply", ts: reply, type: "PLANNER_RESPONSE",
               thinking: "例題の private reasoning", tool_calls: [{ name: "example-tool", input: "例題" }]),
      agy_step(2, "SYSTEM_SDK", "例題の example metadata", ts: tail),
      agy_step(3, "MODEL", "", ts: tail, tool_calls: [{ name: "other-tool" }])
    ])
    write_jsonl(agy_path(AGY_ROOT, "transcript.jsonl"), [
      agy_step(0, "USER_EXPLICIT", "例題の short-only", ts: start)
    ])
    write_jsonl(agy_path(AGY_ROOT, "chunks/transcript_full.jsonl"), [
      agy_step(0, "USER_EXPLICIT", "例題の chunk-only", ts: start)
    ])

    rows, err, status = json_cli("例題")
    assert status.success?, err
    s = rows.fetch(0)
    assert_equal ["agy", AGY_ROOT, "例題の prompt"], s.values_at("tool", "session_id", "first_prompt")
    assert_equal [start, reply], s.values_at("started_at", "last_message_at")
    assert_equal [start, reply], s["hits"].map { |h| h["ts"] }
    assert_equal %w[human agent], s["hits"].map { |h| h["kind"] }
    assert_equal({ "human" => 1, "agent" => 1, "thinking" => 1, "tool" => 1, "meta" => 1 }, s["hit_counts"])
    assert_equal "agy --resume #{AGY_ROOT}", s["resume"]
    assert_equal agy_path(AGY_ROOT), s["path"]
    assert_empty json_cli("short-only", "--tool", "agy").first
    assert_empty json_cli("chunk-only", "--tool", "agy").first
    assert_empty json_cli("private reasoning", "--tool", "agy").first
    assert_equal ["thinking"], json_cli("private reasoning", "--tool", "agy", "--all").first.first["hits"].map { |h| h["kind"] }
    assert_empty json_cli("full-only", "--tool", "codex").first
    shown, err, status = json_cli("--show", AGY_ROOT[0, 8], "--tool", "agy", "--all", "--full")
    assert status.success?, err
    assert_equal %w[human agent thinking tool meta tool], shown.drop(1).map { |h| h["kind"] }
    assert_includes shown[4]["text"], "example-tool"
  end

  def test_agy_uses_readonly_metadata_for_workspaces_and_merges_descendants
    db = write_agy_summaries
    contents = File.binread(db)
    start = "2026-10-03T01:00:00Z"
    child_time = "2026-10-04T01:00:00Z"
    root = agy_path(AGY_ROOT, "transcript.jsonl")
    write_jsonl(root, [agy_step(0, "USER_EXPLICIT", "root-needle", ts: start)])
    write_jsonl(agy_path(AGY_CHILD), [agy_step(0, "MODEL", "child-needle", ts: child_time)])
    write_jsonl(agy_path(AGY_GRANDCHILD), [agy_step(0, "MODEL", "grandchild-needle", ts: child_time)])
    [root, agy_path(AGY_CHILD), agy_path(AGY_GRANDCHILD)].each do |path|
      t = Time.utc(2026, 10, 5)
      File.utime(t, t, path)
    end

    rows, err, status = json_cli("root-needle", "grandchild-needle", "--tool", "agy", "--repo", "example-secondary")
    assert status.success?, err
    s = rows.fetch(0)
    assert_equal [AGY_ROOT, "Example cleanup", "/tmp/example app+main", root], s.values_at("session_id", "title", "cwd", "path")
    assert_equal "cd /tmp/example\\ app+main && agy --resume #{AGY_ROOT}", s["resume"]
    assert_equal [nil, AGY_GRANDCHILD], s["hits"].map { |h| h["agent_id"] }
    assert_equal [AGY_GRANDCHILD], s["subagents"]
    assert_equal child_time, json_cli("root-needle", "--tool", "agy").first.first["last_message_at"]
    assert_empty json_cli("grandchild-needle", "--tool", "agy", "--no-subagents").first
    assert_empty json_cli("grandchild-needle", "--tool", "agy", "--exclude-session", AGY_ROOT[0, 8]).first

    listed, err, status = json_cli("--list", "--tool", "agy", "--since", "2026-10-04T00:00:00Z",
                                   "--until", "2026-10-03T23:00:00Z", "--repo", "example app")
    assert status.success?, err
    assert_equal [AGY_ROOT], listed.map { |row| row["session_id"] }
    assert_equal [AGY_CHILD, AGY_GRANDCHILD], listed.first["subagents"]
    assert_empty listed.first["hits"]
    assert_empty json_cli("--list", "--tool", "agy", "--since", "2026-10-06").first
    assert_empty json_cli("--list", "--tool", "agy", "--until", "2026-10-02").first

    shown, err, status = json_cli("--show", AGY_CHILD[0, 8], "--tool", "agy")
    assert status.success?, err
    assert_equal AGY_ROOT, shown.first["session_id"]
    assert_equal [nil, AGY_CHILD, AGY_GRANDCHILD], shown.drop(1).map { |h| h["agent_id"] }
    alone, = json_cli("--show", AGY_CHILD[0, 8], "--tool", "agy", "--no-subagents")
    assert_equal [AGY_CHILD, "child-needle"], [alone.first["session_id"], alone.last["text"]]

    File.delete(root, agy_path(AGY_CHILD))
    orphan, = json_cli("--show", AGY_ROOT[0, 8], "--tool", "agy")
    assert_equal [AGY_ROOT, "Example cleanup", "grandchild-needle"],
                 [orphan.first["session_id"], orphan.first["title"], orphan.last["text"]]
    assert_equal contents, File.binread(db)
  end

  def test_agy_works_with_an_unreadable_summary_database
    short = agy_path(AGY_ROOT, "transcript.jsonl")
    write_jsonl(short, [agy_step(0, "USER_EXPLICIT", "example fallback", ts: "2026-10-03T01:00:00Z")])
    File.write(File.join(@agy, "conversation_summaries.db"), "not a SQLite database")

    rows, err, status = json_cli("example fallback", "--tool", "agy")
    assert status.success?, err
    assert_empty err
    assert_equal [AGY_ROOT, short, nil, nil], rows.first.values_at("session_id", "path", "title", "cwd")
  end

  def test_agy_search_does_not_require_sqlite3
    db = write_agy_summaries
    private_bin = File.join(@dir, "bin")
    FileUtils.mkdir_p(private_bin)
    rg = ENV.fetch("PATH").split(File::PATH_SEPARATOR).map { |dir| File.join(dir, "rg") }
            .find { |path| File.file?(path) && File.executable?(path) }
    File.symlink(rg, File.join(private_bin, "rg"))
    write_jsonl(agy_path(AGY_ROOT), [
      agy_step(0, "USER_EXPLICIT", "example transcript without metadata", ts: "2026-10-03T01:00:00Z")
    ])

    rows, err, status = json_cli("example transcript", "--tool", "agy", env: { "PATH" => private_bin })
    assert status.success?, err
    assert_empty err
    assert_equal [AGY_ROOT, nil, nil], rows.first.values_at("session_id", "title", "cwd")
    assert File.file?(db)
  end

  def test_agy_dir_with_glob_metacharacters
    @agy = File.join(@dir, "example[app]")
    transcript = agy_path(AGY_ROOT)
    write_jsonl(transcript, [
      agy_step(0, "USER_EXPLICIT", "example path", ts: "2026-10-03T01:00:00Z")
    ])

    rows, err, status = json_cli("example path", "--tool", "agy", "--agy-dir", @agy)
    assert status.success?, err
    assert_equal transcript, rows.fetch(0)["path"]
  end

  def test_unreadable_agy_brain_does_not_break_other_tools
    skip "root can read a directory with mode 000" if Process.euid.zero?

    brain = File.join(@agy, "brain")
    FileUtils.mkdir_p(brain)
    begin
      File.chmod(0o000, brain)

      rows, err, status = json_cli("banana", "--tool", "claude")
      assert status.success?, err
      assert_empty err
      assert_equal [SID], rows.map { |row| row["session_id"] }

      rows, err, status = json_cli("banana")
      assert status.success?, err
      assert_empty err
      assert_equal %w[claude codex], rows.map { |row| row["tool"] }.sort
    ensure
      File.chmod(0o700, brain)
    end
  end

  def test_unreadable_agy_transcripts_do_not_break_search
    skip "root can read a file with mode 000" if Process.euid.zero?

    unreadable = [agy_path(AGY_ROOT), agy_path(AGY_CHILD)]
    unreadable.each do |path|
      write_jsonl(path, [agy_step(0, "USER_EXPLICIT", "banana hidden", ts: "2026-10-03T01:00:00Z")])
    end
    fallback = agy_path(AGY_CHILD, "transcript.jsonl")
    write_jsonl(fallback, [agy_step(0, "USER_EXPLICIT", "banana fallback", ts: "2026-10-03T01:00:00Z")])
    begin
      File.chmod(0o000, *unreadable)

      rows, err, status = json_cli("banana")
      assert status.success?, err
      assert_empty err
      assert_equal %w[agy claude codex], rows.map { |row| row["tool"] }.sort
      assert_equal [AGY_CHILD, fallback], rows.find { |row| row["tool"] == "agy" }.values_at("session_id", "path")
    ensure
      File.chmod(0o600, *unreadable)
    end
  end

  def test_agy_show_uses_the_same_representative_after_the_root_log_disappears
    write_agy_summaries
    first = "2026-10-03T01:00:00Z"
    write_jsonl(agy_path(AGY_CHILD), [agy_step(0, "USER_EXPLICIT", "example child prompt", ts: first)])
    write_jsonl(agy_path(AGY_GRANDCHILD), [
      agy_step(0, "USER_EXPLICIT", "example grandchild prompt", ts: "2026-10-04T01:00:00Z")
    ])

    [AGY_ROOT, AGY_CHILD, AGY_GRANDCHILD].each do |id|
      rows, err, status = json_cli("--tool", "agy", "--show", id[0, 8])
      assert status.success?, err
      assert_equal [AGY_ROOT, agy_path(AGY_CHILD), first, "example child prompt"],
                   rows.fetch(0).values_at("session_id", "path", "started_at", "first_prompt"), id
      assert_equal [AGY_CHILD, AGY_GRANDCHILD], rows.drop(1).map { |row| row["agent_id"] }, id
    end
  end

  def test_agy_until_uses_the_earliest_child_when_the_root_log_is_missing
    write_agy_summaries
    early = "2026-10-01T01:00:00Z"
    late = "2026-10-03T01:00:00Z"
    write_jsonl(agy_path(AGY_CHILD), [agy_step(0, "USER_EXPLICIT", "example late", ts: late)])
    write_jsonl(agy_path(AGY_GRANDCHILD), [agy_step(0, "USER_EXPLICIT", "example early", ts: early)])
    cutoff = ["--tool", "agy", "--until", "2026-10-02"]

    rows, err, status = json_cli("early", "late", *cutoff)
    assert status.success?, err
    assert_equal [AGY_GRANDCHILD, AGY_CHILD], rows.fetch(0)["hits"].map { |row| row["agent_id"] }

    listed, err, status = json_cli("--list", *cutoff)
    assert status.success?, err
    assert_equal [AGY_CHILD, AGY_GRANDCHILD], listed.fetch(0)["subagents"]
    shown, err, status = json_cli("--show", AGY_CHILD, "--tool", "agy")
    assert status.success?, err
    [rows, listed, shown].each do |result|
      assert_equal [AGY_ROOT, agy_path(AGY_GRANDCHILD), early],
                   result.fetch(0).values_at("session_id", "path", "started_at")
    end
    assert_empty json_cli("--list", "--tool", "agy", "--until", "2026-09-30").first
  end

  def test_agy_excludes_children_when_choosing_a_representative_for_a_missing_root
    write_agy_summaries
    early = "2026-10-01T01:00:00Z"
    late = "2026-10-03T01:00:00Z"
    write_jsonl(agy_path(AGY_CHILD), [agy_step(0, "USER_EXPLICIT", "example early", ts: early)])
    write_jsonl(agy_path(AGY_GRANDCHILD), [agy_step(0, "USER_EXPLICIT", "example late", ts: late)])
    args = ["--tool", "agy", "--exclude-session", AGY_CHILD[0, 8]]

    rows, err, status = json_cli("--list", "--until", "2026-10-02", *args)
    assert_equal 1, status.exitstatus, err
    assert_empty rows

    expected = [AGY_ROOT, agy_path(AGY_GRANDCHILD), late, "example late"]
    [["late"], ["--list", "--until", "2026-10-03"]].each do |query|
      rows, err, status = json_cli(*query, *args)
      assert status.success?, err
      assert_equal expected, rows.fetch(0).values_at("session_id", "path", "started_at", "first_prompt")
    end
  end

  def test_agy_reads_a_wal_mode_database_in_a_readonly_directory
    skip "root can create files in a directory with mode 500" if Process.euid.zero?

    @agy = File.join(@dir, "example +%?# 日本語")
    db = write_agy_summaries
    journal, err, status = Open3.capture3("sqlite3", "-batch", "-init", File::NULL, db, "PRAGMA journal_mode=WAL")
    assert status.success?, err
    assert_equal "wal", journal.strip
    sidecars = ["#{db}-wal", "#{db}-shm"]
    sidecars.each { |path| refute File.exist?(path) }
    bytes = File.binread(db)
    write_jsonl(agy_path(AGY_ROOT), [
      agy_step(0, "USER_EXPLICIT", "example database", ts: "2026-10-03T01:00:00Z")
    ])

    begin
      File.chmod(0o500, @agy)
      rows, err, status = json_cli("example database", "--tool", "agy", "--repo", "example-secondary")
      assert status.success?, err
      assert_equal "Example cleanup", rows.fetch(0)["title"]
      sidecars.each { |path| refute File.exist?(path) }
      assert_equal bytes, File.binread(db)
    ensure
      File.chmod(0o700, @agy)
    end
  end

  def test_agy_does_not_bypass_a_rollback_journal_write_lock
    db = write_agy_summaries
    write_jsonl(agy_path(AGY_ROOT), [
      agy_step(0, "USER_EXPLICIT", "example database", ts: "2026-10-03T01:00:00Z")
    ])

    Open3.popen3("sqlite3", "-batch", "-bail", "-init", File::NULL, db) do |input, output, _errors, _writer|
      input.puts "PRAGMA journal_mode=DELETE;", "BEGIN EXCLUSIVE;",
                 "UPDATE conversation_summaries SET title = 'Example uncommitted';", ".print locked"
      input.flush
      assert IO.select([output], nil, nil, 5), "sqlite3 did not report its journal mode"
      assert_equal "delete\n", output.gets
      assert IO.select([output], nil, nil, 5), "sqlite3 did not acquire the lock"
      assert_equal "locked\n", output.gets

      rows, err, status = json_cli("example database", "--tool", "agy")
      assert status.success?, err
      assert_nil rows.fetch(0)["title"]
    end

    rows, err, status = json_cli("example database", "--tool", "agy")
    assert status.success?, err
    assert_equal "Example cleanup", rows.fetch(0)["title"]
  end

  def test_agy_ignores_invalid_last_message_timestamps
    valid = "2026-10-03T01:00:00Z"
    write_jsonl(agy_path(AGY_ROOT), [
      agy_step(0, "USER_EXPLICIT", "example start", ts: valid),
      agy_step(1, "MODEL", "example reply", ts: "invalid")
    ])

    rows, err, status = json_cli("example", "--tool", "agy")
    assert status.success?, err
    assert_equal valid, rows.fetch(0)["last_message_at"]
    shown, err, status = json_cli("--tool", "agy", "--show", AGY_ROOT)
    assert status.success?, err
    assert_equal valid, shown.fetch(0)["last_message_at"]
  end

  def test_meta_only_session_is_hidden_by_default_and_shown_with_all
    list, = json_cli("banana", "--tool", "claude")
    refute_includes list.map { |s| s["session_id"] }, SID2
    list, = json_cli("banana", "--tool", "claude", "--all")
    assert_includes list.map { |s| s["session_id"] }, SID2
  end

  def test_hc_message_kind
    list, = json_cli("cherry")
    assert_equal ["hc"], list.first["hits"].map { |h| h["kind"] }
  end

  def test_search_ignores_ripgrep_configuration
    config = File.join(@dir, "ripgreprc")
    File.write(config, "--line-regexp\n")

    list, err, status = json_cli("cherry", "durian", "--tool", "claude",
                                 env: { "RIPGREP_CONFIG_PATH" => config })
    assert status.success?, err
    assert_equal [SID], list.map { |session| session["session_id"] }
    assert_equal %w[hc human], list.first["hits"].map { |hit| hit["kind"] }
    assert_equal "banana 対応", list.first["title"]
  end

  def test_pasted_hc_messages_are_skipped_as_first_prompt
    sid = "77777777-7777-7777-7777-777777777777"
    proj = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"))
    report = "<pasted_content id=\"12\">\n<hc from=\"t1 example\">\nplum report\n</hc>\n</pasted_content>"
    write_jsonl(File.join(proj, "#{sid}.jsonl"), [
      user(CWD_B, sid, report, "2026-10-07T00:00:01Z"),
      user(CWD_B, sid, [{ type: "text", text: report }], "2026-10-07T00:00:02Z"),
      user(CWD_B, sid, "<pasted_content id=\"13\">\nplum question\n</pasted_content>", "2026-10-07T00:00:03Z")
    ])

    rows, err, status = json_cli("--show", sid)
    assert status.success?, err
    assert_includes rows.first["first_prompt"], "plum question"
    assert_equal %w[hc hc human], rows.drop(1).map { |row| row["kind"] }
    list, err, status = json_cli("plum")
    assert status.success?, err
    assert_equal rows.first["first_prompt"], list.first["first_prompt"]
    assert_equal %w[hc hc human], list.first["hits"].map { |hit| hit["kind"] }
  end

  # In a session moved to the desktop app, human input is an array with a system-reminder text block in front
  def test_system_reminder_block_before_human_text_is_meta
    sid = "55555555-5555-5555-5555-555555555555"
    proj = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"))
    reminder = "<system-reminder>\nThis conversation is now continuing in the Claude desktop app (Code tab).\n</system-reminder>"
    write_jsonl(File.join(proj, "#{sid}.jsonl"), [
      user(CWD_B, sid, [{ type: "text", text: reminder }, { type: "text", text: "kiwi を調べたい" }],
           "2026-10-06T00:00:01Z"),
      user(CWD_B, sid, [{ type: "text", text: reminder }], "2026-10-06T00:00:02Z")
    ])
    list, = json_cli("kiwi")
    s = list.find { |x| x["session_id"] == sid }
    assert_equal "kiwi を調べたい", s["first_prompt"]
    assert_equal ["human"], s["hits"].map { |h| h["kind"] }
    refute_includes s["hits"].first["text"], "desktop app"

    list, = json_cli("desktop app")
    refute_includes list.map { |x| x["session_id"] }, sid
    list, = json_cli("desktop app", "--all")
    s = list.find { |x| x["session_id"] == sid }
    assert_equal 2, s["hit_counts"]["meta"]
  end

  # Agent notifications (<hc>...) and Agent Teams teammate-messages are not human input
  def test_hc_notification_and_teammate_message_are_hc
    sid = "66666666-6666-6666-6666-666666666666"
    proj = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"))
    write_jsonl(File.join(proj, "#{sid}.jsonl"), [
      user(CWD_B, sid, "lemon を頼みたい", "2026-10-07T00:00:01Z"),
      user(CWD_B, sid, "<hc>t1h lemon exited (signal 9). Read: hc read t1h</hc>", "2026-10-07T00:00:02Z"),
      user(CWD_B, sid, "<teammate-message teammate_id=\"team-lead\">\nlemon をレビューして\n</teammate-message>",
           "2026-10-07T00:00:03Z")
    ])
    list, = json_cli("lemon")
    s = list.find { |x| x["session_id"] == sid }
    assert_equal %w[human hc hc], s["hits"].map { |h| h["kind"] }
  end

  # A message typed while the agent is working is logged as an attachment (queued_command), not a
  # user line. Typed prompts are human / hc; the same shape from a subagent (isMeta) stays meta
  def test_queued_prompt_while_working_is_a_message
    sid = "99999999-9999-9999-9999-999999999999"
    proj = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"))
    queued = lambda do |prompt, ts, extra = {}|
      { type: "attachment", cwd: CWD_B, sessionId: sid, timestamp: ts,
        attachment: { type: "queued_command", prompt: prompt, commandMode: "prompt",
                      origin: { kind: "human" }, timestamp: ts }.merge(extra) }
    end
    write_jsonl(File.join(proj, "#{sid}.jsonl"), [
      user(CWD_B, sid, "mango を作って", "2026-10-08T00:00:00Z"),
      queued.call("やっぱり mango は X 方式で", "2026-10-08T00:00:10Z"),
      queued.call("<hc from=\"t1 lead\">mango の進み具合は?", "2026-10-08T00:00:20Z"),
      queued.call("<agent-message>mango report</agent-message>", "2026-10-08T00:00:30Z",
                  { isMeta: true, origin: { kind: "peer" } }),
      { type: "attachment", cwd: CWD_B, sessionId: sid, timestamp: "2026-10-08T00:00:40Z",
        attachment: { type: "queued_command", prompt: "<task-notification>mango done</task-notification>",
                      commandMode: "task-notification" } }
    ])

    list, err, status = json_cli("mango", "--tool", "claude")
    assert status.success?, err
    s = list.find { |x| x["session_id"] == sid }
    assert_equal %w[human human hc], s["hits"].map { |h| h["kind"] }
    assert_equal "やっぱり mango は X 方式で", s["hits"][1]["text"]
    assert_equal "2026-10-08T00:00:10Z", s["hits"][1]["ts"]
    assert_equal 2, s["hit_counts"]["meta"]
    assert_equal "2026-10-08T00:00:20Z", s["last_message_at"]

    # Found by the default search even when only the queued prompt has the word
    list, = json_cli("X 方式", "--tool", "claude")
    assert_equal [sid], list.map { |x| x["session_id"] }

    rows, = json_cli("--show", sid)
    assert_equal %w[human human hc], rows.drop(1).map { |row| row["kind"] }

    # A space after the key's colon: still parsed, found, and used for the last message time
    path = File.join(proj, "#{sid}.jsonl")
    File.write(path, JSON.generate(queued.call("papaya を先に", "2026-10-08T00:01:00Z"))
                       .sub('"commandMode":"prompt"', '"commandMode": "prompt"') + "\n", mode: "a")
    list, = json_cli("papaya", "--tool", "claude")
    assert_equal [%w[human]], list.map { |x| x["hits"].map { |h| h["kind"] } }
    assert_equal "2026-10-08T00:01:00Z", SessionGrep.last_message_at(path, SessionGrep::Claude)
  end

  def test_subagent_hits_are_grouped_into_parent
    list, = json_cli("durian")
    assert_equal [SID], list.map { |s| s["session_id"] }
    assert_equal "afable-1", list.first["hits"].first["agent_id"]
    assert_equal "banana 対応", list.first["title"]
    list, _, status = json_cli("durian", "--no-subagents")
    assert_empty list
    assert_equal 1, status.exitstatus
  end

  def test_codex_session
    list, = json_cli("banana", "--tool", "codex")
    assert_equal 1, list.size
    s = list.first
    assert_equal CODEX_ID, s["session_id"]
    assert_equal "feat/x", s["branch"]
    assert_equal "banana レビュー", s["title"]
    assert_equal "PR の banana をレビューして", s["first_prompt"]
    # Duplicate event_msg lines are not counted; AGENTS.md and developer are meta
    assert_equal %w[human agent], s["hits"].map { |h| h["kind"] }
    assert_equal 1, s["hit_counts"]["tool"]
    assert_equal 2, s["hit_counts"]["meta"]
    assert_equal "cd #{CWD_A} && codex resume #{CODEX_ID}", s["resume"]
  end

  def test_cwd_filter
    list, = json_cli("apple", "--all", "--repo", "other/repo")
    assert_equal [SID2], list.map { |s| s["session_id"] }
    list, = json_cli("apple", "--all", "--repo", "example-org")
    assert_empty list
  end

  def test_since_filters_by_mtime
    old = Time.now - (10 * 86_400)
    Dir.glob(File.join(@dir, "**", "*.jsonl")).each { |f| File.utime(old, old, f) }
    list, = json_cli("banana", "--since", "3d")
    assert_empty list
    list, = json_cli("banana", "--since", "11d")
    assert_equal 2, list.size
  end

  def test_subagent_since_uses_parent_mtime
    proj = File.join(@claude, CWD_A.gsub(/[^A-Za-z0-9]/, "-"))
    parent = File.join(proj, "#{SID}.jsonl")
    child = File.join(proj, SID, "subagents", "agent-afable-1.jsonl")
    old = Time.iso8601("2026-12-10T12:00:00+09:00")
    recent = Time.iso8601("2026-12-20T23:59:59.500+09:00")
    File.utime(recent, recent, parent)
    File.utime(old, old, child)

    list, err, status = json_cli("cherry", "durian", "--since", "2026-12-18")
    assert status.success?, err
    assert_equal [SID], list.map { |session| session["session_id"] }
    assert_equal %w[hc human], list.first["hits"].map { |hit| hit["kind"] }

    File.utime(old, old, parent)
    File.utime(recent, recent, child)
    list, _, status = json_cli("durian", "--since", "2026-12-18")
    assert_equal 1, status.exitstatus
    assert_empty list
  end

  # Opening an old session with resume and closing it moves its mtime, so --until looks at when the
  # conversation started (the timestamp of its first line with a cwd, the same as started_at)
  def test_until_uses_claude_start_time
    now = Time.now
    Dir.glob(File.join(@claude, "**", "*.jsonl")).each { |f| File.utime(now, now, f) }
    # SID started 2026-10-01 09:00 JST, SID3 23:00 JST the same day, SID2 on 10-02
    list, err, status = json_cli("durian", "--until", "2026-10-01")
    assert status.success?, err
    assert_equal [SID], list.map { |s| s["session_id"] }
    assert_equal "2026-10-01T00:00:00Z", list.first["started_at"]
    assert_equal [SID3], json_cli("grape", "--until", "2026-10-01").first.map { |s| s["session_id"] }
    assert_equal [SID3], json_cli("grape", "--until", "2026-10-01T23:00:00+09:00").first.map { |s| s["session_id"] }
    assert_empty json_cli("grape", "--until", "2026-10-01T22:59:59+09:00").first
    assert_empty json_cli("apple", "--all", "--until", "2026-10-01").first
    list, = json_cli("--list", "--tool", "claude", "--until", "2026-10-01")
    assert_equal [SID, SID3, SID4].sort, list.map { |s| s["session_id"] }.sort

    # An mtime before --until doesn't let in a session that started after it
    old = Time.iso8601("2026-09-01T00:00:00Z")
    Dir.glob(File.join(@claude, "**", "*.jsonl")).each { |f| File.utime(old, old, f) }
    assert_empty json_cli("apple", "--all", "--until", "2026-09-30").first
  end

  # A log that never says its cwd (so no start time) falls back to its mtime
  def test_until_falls_back_to_mtime_without_start_time
    sid = "55555555-5555-5555-5555-555555555555"
    path = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl")
    write_jsonl(path, [{ type: "user", sessionId: sid, timestamp: "2026-10-01T00:00:00Z",
                         message: { role: "user", content: "papaya の話" } }])
    old = Time.iso8601("2026-09-01T00:00:00Z")
    File.utime(old, old, path)
    assert_equal [sid], json_cli("papaya", "--until", "2026-09-02").first.map { |s| s["session_id"] }
    assert_empty json_cli("papaya", "--until", "2026-08-31").first
  end

  # The start time is read the way started_at is: a Claude ai-title line is skipped, and so are
  # blank lines before codex's session_meta
  def test_until_start_time_matches_started_at
    sid = "55555555-5555-5555-5555-555555555555"
    path = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl")
    write_jsonl(path, [{ type: "ai-title", aiTitle: "papaya", cwd: CWD_B, timestamp: "2026-10-01T00:00:00Z" },
                       user(CWD_B, sid, "papaya の話", "2026-10-04T00:00:00Z")])
    assert_equal "2026-10-04T00:00:00Z", json_cli("papaya").first.first["started_at"]
    assert_empty json_cli("papaya", "--until", "2026-10-03").first

    codex = Dir.glob(File.join(@codex, "sessions", "**", "*.jsonl")).first
    File.write(codex, "\n" + File.read(codex))
    late = Time.iso8601("2026-10-05T00:00:00Z")
    File.utime(late, late, codex)
    list, = json_cli("banana", "--tool", "codex", "--until", "2026-10-03")
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
  end

  # codex: the start is session_meta's payload.timestamp, and a subagent's log goes by the root
  # thread's start, as its matches are shown under the root
  def test_until_uses_codex_start_time
    child = write_codex(CODEX_CHILD, "04", { session_id: CODEX_ID, parent_thread_id: CODEX_ID,
                                             source: { subagent: { thread_spawn: { parent_thread_id: CODEX_ID, depth: 1 } } } },
                        [["user", "kiwi を調べて"]])
    now = Time.now
    Dir.glob(File.join(@codex, "**", "*.jsonl")).each { |f| File.utime(now, now, f) }
    # The root started 2026-10-03 10:00 JST, the child 2026-10-04
    list, err, status = json_cli("banana", "--tool", "codex", "--until", "2026-10-03")
    assert status.success?, err
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
    assert_empty json_cli("banana", "--tool", "codex", "--until", "2026-10-02").first
    list, = json_cli("kiwi", "--tool", "codex", "--until", "2026-10-03")
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
    assert_equal [CODEX_CHILD], list.first["subagents"]
    assert_empty json_cli("kiwi", "--tool", "codex", "--until", "2026-10-02").first

    # --since still looks at each log's mtime
    old = Time.iso8601("2026-10-05T00:00:00Z")
    File.utime(old, old, child)
    assert_empty json_cli("kiwi", "--tool", "codex", "--since", "1d").first
  end

  def test_ignore_case
    list, = json_cli("BANANA", "--tool", "codex")
    assert_empty list
    list, = json_cli("BANANA", "--tool", "codex", "-i")
    assert_equal 1, list.size
  end

  def test_text_output
    out, _, status = run_cli("banana", "--tool", "claude")
    assert_equal 0, status.exitstatus
    assert_match(/title: banana 対応/, out)
    assert_match(/\[human \d\d:\d\d\] banana の件どうなった\?/, out)
    assert_match(/2 in tool/, out)
    assert_match(/resume: cd .* && claude --resume #{SID}/, out)
  end

  def test_show
    out, _, status = run_cli("--show", CODEX_ID[0, 8])
    assert_equal 0, status.exitstatus
    assert_match(/\[human 10-03 10:00\] PR の banana/, out)
    assert_match(/\[agent 10:00\] banana に問題/, out)
    refute_match(/AGENTS\.md/, out)
  end

  # No WORD is a one-line usage error on stderr that points to --list; stdout stays empty
  def test_usage_error
    out, err, status = run_cli
    assert_equal 2, status.exitstatus
    assert_equal 1, err.lines.size
    assert_match(/--list/, err)
    refute_match(/Usage:/, err)
    assert_empty out
    out, err, status = run_cli("--since", "1d", "--json")
    assert_equal 2, status.exitstatus
    assert_match(/give a WORD/, err)
    assert_empty out
  end

  def test_list_sessions_by_cwd_and_since
    list, _, status = json_cli("--list", "--cwd", "example-org", "--since", "1d")
    assert_equal 0, status.exitstatus
    assert_equal [SID, SID3, CODEX_ID, SID4].sort, list.map { |s| s["session_id"] }.sort
    list.each do |s|
      assert_equal [], s["hits"]
      assert_equal({}, s["hit_counts"])
      assert_includes s["cwd"], "example-org"
      assert s["resume"]
      assert s["last_message_at"]
    end
    times = list.map { |s| Time.parse(s["last_message_at"]) }
    assert_equal times.sort, times
    sid = list.find { |s| s["session_id"] == SID }
    assert_equal "banana 対応", sid["title"]
    assert_equal "最初の質問です", sid["first_prompt"]
    assert_equal "2026-10-01T00:02:00Z", sid["last_message_at"]
    assert_equal SID, list.find { |s| s["session_id"] == SID4 }["forked_from"]
  end

  def test_list_respects_tool_limit_and_exclude
    list, = json_cli("--list", "--since", "1d", "--tool", "codex")
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
    list, = json_cli("--list", "--since", "1d", "--limit", "1")
    assert_equal [SID4], list.map { |s| s["session_id"] }
    list, = json_cli("--list", "--since", "1d", "--exclude-session", SID[0, 8])
    refute_includes list.map { |s| s["session_id"] }, SID
  end

  def test_list_text_output
    out, _, status = run_cli("--list", "--cwd", "other/repo")
    assert_equal 0, status.exitstatus
    assert_match(/^2026-10-02 09:00  claude  #{Regexp.escape(CWD_B)}  main/, out)
    assert_match(/first: apple の話/, out)
    assert_match(/resume: cd .* && claude --resume #{SID2}/, out)
    refute_match(/\[human/, out)
  end

  def test_list_requires_filter
    out, err, status = run_cli("--list")
    assert_equal 2, status.exitstatus
    assert_match(/needs --cwd/, err)
    assert_empty out
  end

  def test_list_rejects_words
    out, err, status = run_cli("--list", "banana", "--since", "1d")
    assert_equal 2, status.exitstatus
    assert_match(/takes no WORD/, err)
    assert_empty out
  end

  # --show prints the whole session, so a WORD with it is a usage error instead of being ignored
  def test_show_rejects_words
    [["--show", CODEX_ID[0, 8], "banana"], ["--show", CODEX_ID[0, 8], "-e", "banana"],
     ["banana", "--show", CODEX_ID[0, 8], "--json"]].each do |args|
      out, err, status = run_cli(*args)
      assert_equal 2, status.exitstatus, args.inspect
      assert_equal 1, err.lines.size, args.inspect
      assert_match(/^session-grep: --show takes no WORD/, err)
      assert_empty out
    end
  end

  def test_list_nothing_found_is_exit_1
    out, _, status = run_cli("--list", "--cwd", "nope", "--since", "1d")
    assert_equal 1, status.exitstatus
    assert_empty out
  end

  # ---- Saying why nothing was found ----

  APP_CWD = "/Users/x/src/example-app-01"
  GONE_SID = "66666666-6666-6666-6666-666666666666"

  def build_app_session
    sid = "88888888-8888-8888-8888-888888888888"
    write_jsonl(File.join(@claude, APP_CWD.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl"), [
      user(APP_CWD, sid, "PR 482 を見て", "2026-10-08T00:00:01Z"),
      assistant(APP_CWD, sid, [{ type: "text", text: "482 はマージ済みです" }], "2026-10-08T00:00:02Z")
    ])
    sid
  end

  def test_word_only_in_cwd_suggests_repo
    sid = build_app_session
    out, err, status = run_cli("482", "example-app")
    assert_equal 1, status.exitstatus
    assert_empty out
    assert_includes err, "\"example-app\" appears only in the cwd of 1 session"
    assert_includes err, "to narrow by directory, replace the word (and its -e, if any) with --repo example-app"
    list, = json_cli("482", "--repo", "example-app")
    assert_equal [sid], list.map { |s| s["session_id"] }
    # One word that is only in the cwd: listing by directory is the way
    _, err, status = run_cli("example-app", "--tool", "claude")
    assert_equal 1, status.exitstatus
    assert_includes err, "to list the sessions there, replace the word (and its -e, if any) with --list --repo example-app"
    # -i matches the cwd ignoring case too. --repo is case-sensitive, so the command uses the cwd's spelling
    _, err, = run_cli("-i", "482", "EXAMPLE-APP")
    assert_includes err, "replace the word (and its -e, if any) with --repo example-app"
    list, = json_cli("-i", "482", "--repo", "example-app")
    assert_equal [sid], list.map { |s| s["session_id"] }
  end

  # The note says only what replaces the word, so the options typed (here --include-self) are kept.
  # A cwd whose downcase is longer than itself still gives the cwd's spelling
  def test_cwd_note_keeps_other_options_and_unicode_spelling
    sid = "13131313-1313-1313-1313-131313131313"
    cwd = "/Users/x/İ/example-app"
    write_jsonl(File.join(@claude, cwd.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl"), [
      user(cwd, sid, "lychee の件", "2026-10-09T00:00:01Z")
    ])
    _, err, status = run_cli("-i", "lychee", "EXAMPLE-APP", "--include-self", env: { "CLAUDE_CODE_SESSION_ID" => sid })
    assert_equal 1, status.exitstatus
    assert_includes err, "replace the word (and its -e, if any) with --repo example-app"
    refute_includes err, "session-grep lychee"
    list, err, status = json_cli("-i", "lychee", "--repo", "example-app", "--include-self",
                                 env: { "CLAUDE_CODE_SESSION_ID" => sid })
    assert status.success?, err
    assert_equal [sid], list.map { |s| s["session_id"] }
  end

  # The suggested --repo must still be read as a value when it starts with "-"
  def test_suggested_command_keeps_words_starting_with_dash
    sid = "12121212-1212-1212-1212-121212121212"
    cwd = "/Users/x/src/-dash-app"
    write_jsonl(File.join(@claude, cwd.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl"), [
      user(cwd, sid, "--verbose の意味は?", "2026-10-09T00:00:01Z")
    ])
    _, err, status = run_cli("-e", "--verbose", "-e", "-dash-app")
    assert_equal 1, status.exitstatus
    assert_includes err, "replace the word (and its -e, if any) with --repo=-dash-app"
    list, err, status = json_cli("-e", "--verbose", "--repo=-dash-app")
    assert status.success?, err
    assert_equal [sid], list.map { |s| s["session_id"] }
  end

  def test_no_explanation_with_json_or_when_nothing_is_anywhere
    build_app_session
    out, err, status = run_cli("482", "example-app", "--json")
    assert_equal 1, status.exitstatus
    assert_empty out
    assert_empty err
    out, err, status = run_cli("absentterm")
    assert_equal 1, status.exitstatus
    assert_empty out
    assert_empty err
  end

  def write_history(entries)
    File.write(File.join(@dir, "history.jsonl"), entries.map { |e| JSON.generate(e) + "\n" }.join)
  end

  def history(display, time, project, sid = nil)
    rec = { display: display, pastedContents: {}, timestamp: (time.to_i * 1000) + 123, project: project }
    rec[:sessionId] = sid if sid
    rec
  end

  def test_prompts_of_deleted_sessions_are_pointed_out_from_history
    write_history([
      history("mango の移行を始めて", Time.utc(2026, 9, 1, 1, 0), APP_CWD, GONE_SID),
      history("続き: mango を pear に", Time.utc(2026, 9, 1, 2, 0), APP_CWD, GONE_SID),
      # SID's log still exists, so it is not a deleted session
      history("mango pear", Time.utc(2026, 10, 1, 0, 0), CWD_A, SID),
      # An old entry without sessionId
      history("mango と pear の比較", Time.utc(2026, 8, 1, 0, 0), CWD_B),
      history("pear だけ", Time.utc(2026, 9, 2, 0, 0), CWD_B, "99999999-9999-9999-9999-999999999999"),
      { not_a_prompt: true }
    ])
    out, err, status = run_cli("mango", "pear")
    assert_equal 1, status.exitstatus
    assert_empty out
    assert_includes err, "history.jsonl has prompts with every word"
    lines = err.lines.grep(/\A  /)
    assert_equal 2, lines.size, err
    assert_includes lines[0], "/Users/x/src/github.com/other/repo"
    assert_includes lines[0], "mango と pear の比較"
    assert_includes lines[1], "/Users/x/src/example-app-01"
    assert_includes lines[1], GONE_SID[0, 8]
    assert_includes lines[1], "mango を pear に"
    refute_includes err, SID[0, 8]
    refute_includes err, "99999999"

    # The same filters as the search apply
    _, err, = run_cli("mango", "pear", "--cwd", "example-app")
    assert_equal 1, err.lines.grep(/\A  /).size, err
    _, err, = run_cli("mango", "pear", "--since", "2026-08-15", "--until", "2026-08-31")
    assert_empty err
    _, err, = run_cli("mango", "pear", "--tool", "codex")
    assert_empty err
    _, err, = run_cli("mango", "pear", "--exclude-session", GONE_SID[0, 8], "--cwd", "example-app")
    assert_empty err
    _, err, = run_cli("-i", "MANGO", "--cwd", "example-app")
    assert_includes err, GONE_SID[0, 8]
    out, err, = run_cli("mango", "pear", "--json")
    assert_empty out
    assert_empty err
  end

  # The first line of --show --json has the session's times, like a search result
  def test_show_json_has_times
    out, _, status = run_cli("--show", SID[0, 8], "--json")
    assert_equal 0, status.exitstatus
    head = JSON.parse(out.lines.first)
    assert_equal "2026-10-01T00:02:00Z", head["last_message_at"]
    refute_nil head["updated_at"]
  end

  def test_show_merges_subagent_messages_and_resolves_agent_prefix
    opts = ["--show", SID[0, 8]]
    rows, err, status = json_cli(*opts)
    assert status.success?, err
    assert_equal SID, rows.first["session_id"]
    messages = rows.drop(1)
    assert_equal ["<hc from=\"t1 lead\">cherry を調べて", "durian をレビューして", "elder を確認", "elder の結果をまとめました"],
                 messages.last(4).map { |row| row["text"] }
    assert_equal [nil, "afable-1", "afable-1", nil], messages.last(4).map { |row| row["agent_id"] }

    by_agent, err, status = json_cli("--show", "afab")
    assert status.success?, err
    assert_equal rows, by_agent

    out, err, status = run_cli(*opts)
    assert status.success?, err
    assert_match(/\[agent@afable-1 [^\]]+\] elder を確認/, out)

    parent_only, err, status = json_cli(*opts, "--no-subagents")
    assert status.success?, err
    assert_equal rows.reject { |row| row.key?("agent_id") }, parent_only
  end

  def test_show_limits_id_resolution_to_the_selected_tool
    prefix = CODEX_ID[0, 8]
    claude_id = "#{prefix}-0000-4000-8000-000000000000"
    project = CWD_A.gsub(/[^A-Za-z0-9]/, "-")
    write_jsonl(File.join(@claude, project, "#{claude_id}.jsonl"), [
      user(CWD_A, claude_id, "example prompt", "2026-10-01T00:00:01Z")
    ])

    out, err, status = run_cli("--tool", "all", "--show", prefix)
    assert_equal 2, status.exitstatus
    assert_empty out
    assert_includes err, "id matches more than one session"

    { "claude" => claude_id, "codex" => CODEX_ID }.each do |tool, id|
      rows, err, status = json_cli("--tool", tool, "--show", prefix)
      assert status.success?, err
      assert_equal [tool, id], rows.first.values_at("tool", "session_id")
    end

    out, err, status = run_cli("--tool", "claude", "--show", CODEX_ID)
    assert_equal 2, status.exitstatus
    assert_empty out
    assert_includes err, "session not found"
  end

  # A matching line whose date differs from the previous line shows "MM-DD HH:MM"
  def test_hit_time_shows_date_when_day_changes
    out, = run_cli("grape", "--tool", "claude")
    assert_match(/^2026-10-02 01:00  claude /, out)
    assert_match(/\[human 10-01 23:00\] grape を調べて/, out)
    assert_match(/\[agent 10-02 01:00\] grape は 2 件/, out)
  end

  # Matching lines are in time order (even when the subagent file is read later)
  def test_hits_are_sorted_by_time
    list, = json_cli("elder", "--tool", "claude")
    hits = list.first["hits"]
    assert_equal ["2026-10-01T00:01:30Z", "2026-10-01T00:02:00Z"], hits.map { |h| h["ts"] }
    assert_equal "afable-1", hits.first["agent_id"]
  end

  # rg prints matching files in no fixed order; they are read in sorted order, parent before subagents
  def test_candidate_files_are_sorted
    files = Dir.glob(File.join(@claude, "**", "*.jsonl"))
    matcher = SessionGrep::Matcher.new(["elder"], false)
    opts = { kinds: SessionGrep::VISIBLE_KINDS, ignore_case: false }
    scans = SessionGrep.scan_files(files, matcher, opts, SessionGrep::Claude)
    reversed = scans.keys.sort.reverse.to_h { |f| [f, scans[f]] }
    found = SessionGrep.candidate_files(reversed, matcher) { |f| SessionGrep::Claude.session_id(f) }
    assert_equal ["#{SID}.jsonl", "agent-afable-1.jsonl"], found.map { |f| File.basename(f) }
  end

  # Hits with the same timestamp (or none) keep the order they appear in the log
  def test_hits_with_same_time_keep_log_order
    sid = "55555555-5555-5555-5555-555555555555"
    texts = (1..30).map { |i| format("kiwi %02d", i) }
    records = texts.each_with_index.map do |t, i|
      ts = i.even? ? "2026-10-04T00:00:00Z" : nil
      user(CWD_B, sid, t, ts)
    end
    write_jsonl(File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl"), records)
    list, = json_cli("kiwi", "--tool", "claude")
    hits = list.first["hits"]
    assert_equal texts.select.with_index { |_, i| i.odd? }, hits.reject { |h| h["ts"] }.map { |h| h["text"] }
    assert_equal texts.select.with_index { |_, i| i.even? }, hits.select { |h| h["ts"] }.map { |h| h["text"] }
  end

  # The heading uses the last message's time, plus the log's mtime if that is later
  def test_header_uses_last_message_time
    list, = json_cli("banana", "--tool", "claude")
    assert_equal "2026-10-01T00:02:00Z", list.first["last_message_at"]
    out, = run_cli("banana", "--tool", "claude")
    assert_match(/^2026-10-01 09:02  claude .*\(log \d\d-\d\d \d\d:\d\d\)$/, out)
  end

  def test_last_message_at_reads_backwards_across_chunks
    path = File.join(@dir, "big.jsonl")
    write_jsonl(path, [user(CWD_A, SID, "first", "2026-10-01T00:00:00Z"),
                       user(CWD_A, SID, [{ type: "tool_result", content: "x" * 5000 }], "2026-10-01T00:09:00Z"),
                       { type: "ai-title", aiTitle: "t", sessionId: SID }])
    assert_equal "2026-10-01T00:00:00Z", SessionGrep.last_message_at(path, SessionGrep::Claude, chunk: 100)
  end

  # Lines copied by a fork are not counted, and the fork origin is shown
  def test_forked_session_does_not_duplicate_parent
    list, = json_cli("banana", "--tool", "claude")
    refute_includes list.map { |s| s["session_id"] }, SID4
    hit = list.first["hits"].find { |h| h["text"].include?("banana の件") }
    assert_equal [SID4], hit["also_in"]
    out, = run_cli("banana", "--tool", "claude")
    assert_includes out, "banana の件どうなった?  (also in #{SID4})"
    list, = json_cli("fig", "--tool", "claude")
    assert_equal [SID4], list.map { |s| s["session_id"] }
    assert_equal SID, list.first["forked_from"]
    out, = run_cli("fig", "--tool", "claude")
    assert_match(/fork of: #{SID}/, out)
  end

  # A word only in the lines a /branch fork copied, ANDed with a word said after the fork, finds the fork
  def test_forked_copy_counts_toward_and
    list, = json_cli("banana", "fig", "--tool", "claude")
    assert_equal [SID4], list.map { |s| s["session_id"] }
    texts = list.first["hits"].map { |h| h["text"] }
    assert_includes texts, "banana の件どうなった?"
    assert_includes texts, "fig を追加で"
  end

  # When the original has been deleted (e.g. by the 30-day cleanup), the copies in the fork are shown
  def test_forked_copy_shown_when_original_is_gone
    File.delete(File.join(@claude, CWD_A.gsub(/[^A-Za-z0-9]/, "-"), "#{SID}.jsonl"))
    list, = json_cli("banana", "--tool", "claude")
    assert_equal [SID4], list.map { |s| s["session_id"] }
    assert_equal ["banana の件どうなった?"], list.first["hits"].map { |h| h["text"] }
    assert_nil list.first["hits"].first["also_in"]
  end

  # --limit picks the sessions first and the session showing a copied line is chosen among them: when
  # the original is cut by --limit, the fork shows the copy
  def test_forked_copy_shown_when_original_is_cut_by_limit
    path = File.join(@claude, CWD_A.gsub(/[^A-Za-z0-9]/, "-"), "#{SID4}.jsonl")
    File.write(path, JSON.generate(user(CWD_A, SID4, "banana は fork 側でも", "2026-10-06T00:00:00Z")) + "\n", mode: "a")
    list, = json_cli("banana", "--tool", "claude", "--limit", "1")
    assert_equal [SID4], list.map { |s| s["session_id"] }
    assert_equal ["banana の件どうなった?", "banana は fork 側でも"], list.first["hits"].map { |h| h["text"] }
    assert(list.first["hits"].none? { |h| h["also_in"] })
    list, = json_cli("banana", "--tool", "claude")
    assert_equal [SID, SID4], list.map { |s| s["session_id"] }
    assert_equal ["banana は fork 側でも"], list.last["hits"].map { |h| h["text"] }
  end

  # A word that a fork matched only in copied lines is shown in the original session's lines (with
  # "also in"), since the fork itself no longer shows those lines
  def test_text_output_shows_words_a_fork_matched_in_copies
    orig = "aaaaaaaa-1111-4111-8111-111111111111"
    fork = "bbbbbbbb-2222-4222-8222-222222222222"
    proj = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"))
    shared = [["cccccccc-0000-4000-8000-000000000001", "example-app の end", "2026-10-11T00:00:01Z"],
              ["cccccccc-0000-4000-8000-000000000002", "example-app の retry", "2026-10-11T00:00:02Z"]]
    copied = { forkedFrom: { sessionId: orig, messageUuid: "cccccccc-0000-4000-8000-000000000002" } }
    write_jsonl(File.join(proj, "#{orig}.jsonl"),
                shared.map { |u, t, ts| user(CWD_B, orig, t, ts, uuid: u) } +
                [user(CWD_B, orig, "retry end どちらも", "2026-10-11T00:00:03Z", uuid: "cccccccc-0000-4000-8000-000000000003")])
    write_jsonl(File.join(proj, "#{fork}.jsonl"),
                shared.map { |u, t, ts| user(CWD_B, fork, t, ts, copied.merge(uuid: u)) } +
                [user(CWD_B, fork, "fork で end", "2026-10-12T00:00:00Z", uuid: "cccccccc-0000-4000-8000-000000000004")])
    out, _, status = run_cli("retry", "end", "--tool", "claude", "--hits", "2")
    assert_equal 0, status.exitstatus
    orig_part = out.split("\n\n").find { |b| b.include?("claude --resume #{orig}") }
    assert_includes orig_part, "example-app の retry  (also in #{fork})"
    assert_includes orig_part, "retry end どちらも"
  end

  # /fork copies lines without forkedFrom, but with the same uuid: a message is shown once, with a note
  # naming the other session, and counted once
  def test_fork_copy_without_forked_from_is_shown_once
    orig = "55555555-5555-5555-5555-555555555555"
    copy = "66666666-6666-6666-6666-666666666666"
    proj = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"))
    shared = [
      ["bbbbbbbb-0000-4000-8000-000000000001", user(CWD_B, nil, "kiwi 方式で進めて", "2026-10-09T00:00:00Z")],
      ["bbbbbbbb-0000-4000-8000-000000000002",
       assistant(CWD_B, nil, [{ type: "tool_use", name: "Bash", input: { command: "rg kiwi" } }], "2026-10-09T00:00:01Z")]
    ]
    lines = ->(sid) { shared.map { |u, r| r.merge(sessionId: sid, uuid: u) } }
    write_jsonl(File.join(proj, "#{orig}.jsonl"), lines.call(orig))
    write_jsonl(File.join(proj, "#{copy}.jsonl"),
                lines.call(copy) + [user(CWD_B, copy, "mango も足して", "2026-10-10T00:00:00Z", uuid: "bbbbbbbb-0000-4000-8000-000000000003")])
    list, = json_cli("kiwi", "--tool", "claude")
    assert_equal 1, list.size
    s = list.first
    other = ([orig, copy] - [s["session_id"]]).first
    assert_equal ["kiwi 方式で進めて"], s["hits"].map { |h| h["text"] }
    assert_equal [other], s["hits"].first["also_in"]
    assert_equal({ "human" => 1, "tool" => 1 }, s["hit_counts"])
    list, = json_cli("kiwi", "mango", "--tool", "claude")
    assert_equal [copy], list.map { |x| x["session_id"] }
  end

  # A copied meta line is counted once too, also when it is counted without parsing (a nested "uuid"
  # key before the line's own uuid is not taken for it)
  def test_fork_copy_of_meta_line_is_counted_once
    orig = "55555555-5555-5555-5555-555555555555"
    copy = "66666666-6666-6666-6666-666666666666"
    proj = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"))
    meta = { type: "attachment", attachment: { content: "plum skill", uuid: "cccccccc-0000-4000-8000-000000000009" },
             uuid: "cccccccc-0000-4000-8000-000000000001" }
    [[orig, "2026-10-11T00:00:00Z"], [copy, "2026-10-12T00:00:00Z"]].each do |sid, ts|
      write_jsonl(File.join(proj, "#{sid}.jsonl"),
                  [meta.merge(sessionId: sid), user(CWD_B, sid, "plum を #{sid[0]} で", ts, uuid: "#{sid[0, 8]}-0000-4000-8000-000000000002")])
    end
    [[], ["--all"]].each do |extra|
      list, = json_cli("plum", "--tool", "claude", *extra)
      assert_equal [orig, copy], list.map { |x| x["session_id"] }
      assert_equal 1, list.sum { |x| x["hit_counts"].fetch("meta", 0) }, extra.inspect
    end
  end

  # The $CLAUDE_CODE_SESSION_ID session is excluded. --include-self / --exclude-session.
  # The fork SID4's copies of SID's lines are then shown in SID4, since SID is not listed
  def test_excludes_own_session
    env = { "CLAUDE_CODE_SESSION_ID" => SID }
    list, = json_cli("banana", env: env)
    assert_equal [CODEX_ID, SID4].sort, list.map { |s| s["session_id"] }.sort
    list, = json_cli("banana", "--include-self", env: env)
    assert_equal [SID, CODEX_ID].sort, list.map { |s| s["session_id"] }.sort
    list, = json_cli("banana", "--exclude-session", CODEX_ID[0, 8])
    assert_equal [SID], list.map { |s| s["session_id"] }
  end

  # Multiple words are ANDed (anywhere in the same session)
  def test_multiple_terms_are_and
    list, = json_cli("-e", "banana", "-e", "cherry")
    assert_equal [SID], list.map { |s| s["session_id"] }
    list, = json_cli("banana", "cherry")
    assert_equal [SID], list.map { |s| s["session_id"] }
    kinds = list.first["hits"].map { |h| h["kind"] }
    assert_includes kinds, "hc"
    # banana in SID2 is only in meta (the skill list), so by default the AND is not satisfied
    list, _, status = json_cli("-e", "banana", "-e", "apple")
    assert_empty list
    assert_equal 1, status.exitstatus
    list, = json_cli("-e", "banana", "-e", "apple", "--all")
    assert_equal [SID2], list.map { |s| s["session_id"] }
  end

  # SPINEL_GC_STRESS=2 makes a Spinel binary collect at every allocation and poison what it frees, so
  # a value its GC doesn't keep alive breaks at once (the Ruby script ignores the variable). rg_filter
  # once lost its each_slice chunk this way: the binary returned nothing, or looped forever
  # (SPINEL_GC_STRESS=1 collects without poisoning, which made it loop instead, so a time limit is kept too)
  def test_binary_keeps_values_alive_under_gc_stress
    %w[2 1].each do |stress|
      env = fixture_env.merge("SPINEL_GC_STRESS" => stress)
      [[%w[-e banana -e cherry --json], 1], [%w[--list --since 1d --json], 5]].each do |args, size|
        out, status = Open3.popen2(env, *CLI, *args) do |stdin, stdout, wait|
          stdin.close
          reader = Thread.new { stdout.read }
          unless wait.join(20)
            Process.kill("KILL", wait.pid)
            flunk "SPINEL_GC_STRESS=#{stress} #{args.join(' ')} did not finish in 20 seconds"
          end
          [reader.value, wait.value]
        end
        assert_equal 0, status.exitstatus, "SPINEL_GC_STRESS=#{stress} #{args.join(' ')}"
        assert_equal size, out.lines.size, "SPINEL_GC_STRESS=#{stress} #{args.join(' ')}"
      end
    end
  end

  # With several words, the lines shown in text output cover every word before filling up with the
  # earliest lines, so a word that appears only after --hits lines of another word is still seen
  def test_text_output_shows_every_and_word
    sid = "88888888-8888-8888-8888-888888888888"
    write_jsonl(File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl"), [
      user(CWD_B, sid, "example-app の retry 1", "2026-10-07T00:00:01Z"),
      user(CWD_B, sid, "example-app の retry 2", "2026-10-07T00:00:02Z"),
      user(CWD_B, sid, "example-app の retry 3", "2026-10-07T00:00:03Z"),
      assistant(CWD_B, sid, [{ type: "text", text: "retry には idemkey を使うと決めました" }], "2026-10-07T00:00:04Z")
    ])
    out, _, status = run_cli("retry", "idemkey", "--tool", "claude")
    assert_equal 0, status.exitstatus
    shown = out.lines.grep(/^  \[/)
    assert_equal 3, shown.size
    assert_match(/retry 1/, shown[0])
    assert_match(/retry 2/, shown[1])
    assert_match(/\[agent \d\d:\d\d\] retry には idemkey を使うと決めました/, shown[2])
    assert_match(/\+1 more/, out)
    # --json is unchanged: every hit, in time order, without the fields used for choosing
    list, = json_cli("retry", "idemkey", "--tool", "claude")
    assert_equal 4, list.first["hits"].size
    assert_equal %w[kind text ts], list.first["hits"].last.keys.sort
  end

  # When the words of a long line are too far apart for one snippet, the snippet is made of a piece
  # around each word, so every word in the line is seen
  def test_snippet_shows_far_apart_words
    sid = "99999999-9999-9999-9999-999999999999"
    write_jsonl(File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl"), [
      user(CWD_B, sid, "#{'w' * 100} retry #{'x' * 300} idemkey #{'y' * 100}", "2026-10-07T00:00:01Z")
    ])
    out, _, status = run_cli("retry", "idemkey", "--tool", "claude", "--hits", "1")
    assert_equal 0, status.exitstatus
    shown = out.lines.grep(/^  \[/)
    assert_equal 1, shown.size
    text = shown[0][/\] (.*)$/, 1]
    assert_match(/\A…w+ retry x+…x+ idemkey y+…\z/, text)
    assert_operator text.length, :<=, SessionGrep::SNIPPET_WIDTH + 3
    # Words close together keep the single snippet around the first match
    m = SessionGrep::Matcher.new(%w[retry idemkey], false)
    long = "#{'w' * 100} retry then idemkey #{'y' * 300}"
    assert_equal "…#{'w' * 52} retry then idemkey #{'y' * 88}…", SessionGrep.snippet(long, m)
    # A long word is kept whole in its piece; the context gets what is left of the width
    ident = "example_app_#{'z' * 52}"
    m = SessionGrep::Matcher.new([ident, "end"], false)
    text = SessionGrep.snippet("#{'w' * 100} #{ident} #{'x' * 300} end #{'y' * 100}", m)
    assert_includes text, ident
    assert_includes text, " end "
    assert_operator text.length, :<=, SessionGrep::SNIPPET_WIDTH + 3
    # A word inside a longer word starts later but ends earlier; the longer word is still kept whole
    long_word = "abc#{'z' * 117}"
    m = SessionGrep::Matcher.new([long_word, "bc"], false)
    assert_includes SessionGrep.snippet("#{'x' * 100}#{long_word}end", m), long_word
    # With -i, a character whose lowercase is longer (İ) doesn't shift the pieces
    m = SessionGrep::Matcher.new(%w[retry end], true)
    text = SessionGrep.snippet("RETRY#{'İ' * 40}#{'x' * 300}END", m)
    assert_match(/\ARETRYİ{40}x*…x+END\z/, text)
  end

  # The help says that --repo matches the cwd the session started in
  def test_help_explains_repo_and_order
    out, = run_cli("--help")
    assert_match(/cwd the session started in/, out)
    assert_match(/AND/, out)
    assert_match(/time order/, out)
    assert_match(/Exit status: 0 = found, 1 = nothing found, 2 = usage error/, out)
    assert_match(/--list/, out)
  end

  # --version prints the version from bin/session-grep (the release checks it against the tag)
  def test_version
    out, err, status = run_cli("--version")
    assert_equal 0, status.exitstatus
    assert_equal "session-grep #{SessionGrep::VERSION}\n", out
    assert_equal "", err
    assert_match(/\A\d+\.\d+\.\d+\z/, SessionGrep::VERSION)
    out, = run_cli("--help")
    assert_match(/--version/, out)
  end

  # Non-ASCII search words work, alone and ANDed with ASCII words
  def test_non_ascii_terms
    list, = json_cli("対応済み", "--tool", "claude")
    assert_equal [SID], list.map { |s| s["session_id"] }
    assert_equal ["banana は対応済みです"], list.first["hits"].map { |h| h["text"] }
    list, = json_cli("-e", "banana", "-e", "対応済み", "--tool", "claude")
    assert_equal [SID], list.map { |s| s["session_id"] }
    list, = json_cli("レビュー", "--tool", "codex")
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
    list, _, status = json_cli("-e", "対応済み", "-e", "apple", "--tool", "claude")
    assert_empty list
    assert_equal 1, status.exitstatus
  end

  # The title is the last ai-title line wherever it is, though the rest of the info is read only
  # from the start of the file. A huge line with the marker is not a title
  def test_title_is_last_ai_title_line
    sid = "66666666-6666-6666-6666-666666666666"
    records = [{ type: "ai-title", aiTitle: "old title", sessionId: sid },
               user(CWD_B, sid, "mango を調べて", "2026-10-06T00:00:00Z")]
    records += (1..50).map { |i| assistant(CWD_B, sid, [{ type: "text", text: "line #{i}" }], "2026-10-06T00:01:00Z") }
    records << { type: "ai-title", aiTitle: "new title", sessionId: sid }
    records << { type: "ai-title", aiTitle: "huge #{'x' * 10_000}", sessionId: sid }
    write_jsonl(File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl"), records)
    list, = json_cli("mango", "--tool", "claude")
    assert_equal "new title", list.first["title"]
    assert_equal "mango を調べて", list.first["first_prompt"]
    out, = run_cli("--show", sid[0, 8])
    assert_match(/title: new title/, out)
    list, = json_cli("--list", "--cwd", CWD_B, "--tool", "claude")
    assert_equal "new title", list.find { |s| s["session_id"] == sid }["title"]
  end

  # Titles are looked up only for the sessions left after the AND check and --limit: not for files
  # that matched only in meta (SID2) or only in copied fork lines (SID4)
  def test_titles_are_read_only_for_the_sessions_printed
    calls = []
    original = SessionGrep::Claude.method(:title_map)
    # remove before defining, so that ruby -w doesn't warn about redefining
    SessionGrep::Claude.singleton_class.send(:remove_method, :title_map)
    SessionGrep::Claude.define_singleton_method(:title_map) do |paths|
      calls << paths.map { |p| File.basename(p, ".jsonl") }
      original.call(paths)
    end
    search = lambda do |*args|
      opts, = SessionGrep.parse_args(args, env: fixture_env)
      SessionGrep.search(opts[:terms], opts)
    end

    list = search.call("banana")
    assert_equal [[SID]], calls
    assert_equal [["claude", SID, "banana 対応"], ["codex", CODEX_ID, "banana レビュー"]],
                 list.map { |s| [s.tool, s.id, s.title] }.sort

    old_sid = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
    new_sid = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
    dir = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"))
    write_jsonl(File.join(dir, "#{old_sid}.jsonl"), [user(CWD_B, old_sid, "kiwi 古い方", "2026-10-08T00:00:00Z"),
                                                    { type: "ai-title", aiTitle: "old kiwi", sessionId: old_sid }])
    write_jsonl(File.join(dir, "#{new_sid}.jsonl"), [user(CWD_B, new_sid, "kiwi 新しい方", "2026-10-09T00:00:00Z"),
                                                    { type: "ai-title", aiTitle: "new kiwi", sessionId: new_sid }])
    calls.clear
    list = search.call("--tool", "claude", "--limit", "1", "kiwi")
    assert_equal [[new_sid]], calls
    assert_equal ["new kiwi"], list.map(&:title)

    # A match only in a subagent log still gets the parent's title
    calls.clear
    list = search.call("--tool", "claude", "durian")
    assert_equal [[SID]], calls
    assert_equal ["banana 対応"], list.map(&:title)
  ensure
    if original
      SessionGrep::Claude.singleton_class.send(:remove_method, :title_map)
      SessionGrep::Claude.define_singleton_method(:title_map, original)
    end
  end

  # A null aiTitle on the last ai-title line clears the title, as when every line was read
  def test_title_null_on_last_line
    sid = "77777777-7777-7777-7777-777777777777"
    write_jsonl(File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl"), [
      user(CWD_B, sid, "papaya の件", "2026-10-06T00:00:00Z"),
      { type: "ai-title", aiTitle: "papaya", sessionId: sid },
      { type: "ai-title", aiTitle: nil, sessionId: sid }
    ])
    list, = json_cli("papaya", "--tool", "claude")
    assert_nil list.first["title"]
  end

  def test_top_level_type
    t = ->(line) { SessionGrep.top_level_type(line) }
    assert_equal "event_msg", t.call('{"timestamp":"2026-10-03T01:00:00Z","type":"event_msg","payload":{"type":"x"}}')
    assert_equal "event_msg", t.call('{"timestamp":"2026-10-03T01:00:00Z","ordinal":12,"type":"event_msg","payload":{}}')
    assert_equal "user", t.call(%({"parentUuid":null,"isSidechain":false, "type" : "user","message":{}}\n))
    # Gives up at an object or array before the key, and at escapes
    assert_nil t.call('{"payload":{"type":"event_msg"},"type":"response_item"}')
    assert_nil t.call('{"list":[1],"type":"event_msg"}')
    assert_nil t.call('{"note":"say \"hi\"","type":"event_msg"}')
    assert_nil t.call("{\"type\":\"event#{92.chr}u005fmsg\"}") # an escaped "_"
    assert_nil t.call('{"type":null}')
    assert_nil t.call('{"timestamp":"2026-10-03T01:00:00Z","type":"event')
    assert_nil t.call("not json")
  end

  # The line's own uuid comes after nested objects: the last one is taken, an escaped key is not
  def test_claude_line_uuid
    own = "cccccccc-0000-4000-8000-000000000001"
    nested = "cccccccc-0000-4000-8000-000000000009"
    line = JSON.generate({ type: "attachment", attachment: { uuid: nested, content: %("uuid":"#{nested}") }, uuid: own })
    assert_equal own, SessionGrep::Claude.line_uuid(line)
    assert_nil SessionGrep::Claude.line_uuid(JSON.generate({ type: "attachment", attachment: { content: %("uuid":"#{nested}") } }))
    assert_nil SessionGrep::Claude.line_uuid(%({"type":"system","uuid":"short"}))
  end

  def test_complete_json
    assert SessionGrep.complete_json?(%({"type":"attachment"}\n))
    refute SessionGrep.complete_json?(%({"type":"attachment","attachment":{"content":"banana))
    refute SessionGrep.complete_json?("")
  end

  # Lines that can't be a message are counted as meta without parsing, and the counts stay the same
  # as when every line is parsed: a broken line is not counted, a forked copy whose original isn't
  # found is counted, and a line with a nested "type":"user" is parsed and still counted once
  def test_claude_meta_lines_counted_without_parsing
    sid = "88888888-8888-8888-8888-888888888888"
    path = File.join(@claude, CWD_B.gsub(/[^A-Za-z0-9]/, "-"), "#{sid}.jsonl")
    write_jsonl(path, [
      user(CWD_B, sid, "quince はどう?", "2026-10-07T00:00:00Z"),
      { type: "attachment", sessionId: sid, attachment: { content: "quince skill" } },
      { type: "attachment", sessionId: sid, attachment: { messages: [{ type: "user", text: "quince" }] } },
      { type: "system", sessionId: sid, content: "quince", forkedFrom: { sessionId: SID, messageUuid: "u" } }
    ])
    # Written with spaces: not judged by the compact `"type":"user"`, so it is parsed
    File.write(path, %({"type": "user", "cwd": "#{CWD_B}", "timestamp": "2026-10-07T00:01:00Z", ) +
                     %("message": {"role": "user", "content": "quince again"}}\n), mode: "a")
    File.write(path, %({"type":"attachment","attachment":{"content":"quince), mode: "a") # being written
    list, = json_cli("quince", "--tool", "claude")
    s = list.first
    assert_equal({ "human" => 2, "meta" => 3 }, s["hit_counts"])
    assert_equal SID, s["forked_from"]
    list, = json_cli("quince", "--tool", "claude", "--all")
    assert_equal({ "human" => 2, "meta" => 3 }, list.first["hit_counts"])
  end

  # codex: event_msg is skipped and other non-message types are meta, judged from the top-level type
  # even with keys before it (ordinal) or after payload (then the line is parsed)
  def test_codex_lines_judged_by_top_level_type
    id = "019a0000-eeee-7bbb-8ccc-dddddddddddd"
    path = File.join(@codex, "sessions", "2026", "10", "08", "rollout-2026-10-08T10-00-00-#{id}.jsonl")
    write_jsonl(path, [
      { timestamp: "2026-10-08T01:00:00Z", type: "session_meta",
        payload: { id: id, cwd: CWD_B, timestamp: "2026-10-08T01:00:00Z", source: "cli" } },
      { timestamp: "2026-10-08T01:00:01Z", ordinal: 1, type: "response_item",
        payload: { type: "message", role: "user", content: [{ type: "input_text", text: "lychee を調べて" }] } },
      { timestamp: "2026-10-08T01:00:01Z", ordinal: 2, type: "event_msg",
        payload: { type: "user_message", message: "lychee を調べて" } },
      { payload: { type: "user_message", message: "lychee" }, timestamp: "2026-10-08T01:00:01Z", type: "event_msg" },
      { timestamp: "2026-10-08T01:00:02Z", ordinal: 3, type: "turn_context", payload: { note: "lychee" } },
      { payload: { type: "message", role: "assistant", content: [{ type: "output_text", text: "lychee は 3 件" }] },
        timestamp: "2026-10-08T01:00:03Z", type: "response_item" }
    ])
    list, = json_cli("lychee", "--tool", "codex")
    s = list.find { |x| x["session_id"] == id }
    assert_equal({ "human" => 1, "agent" => 1, "meta" => 1 }, s["hit_counts"])
    assert_equal %w[human agent], s["hits"].map { |h| h["kind"] }
  end

  # A codex log: session_meta (with extra payload keys) and then messages of [role, text, time?]
  def write_codex(id, day, meta, messages)
    path = File.join(@codex, "sessions", "2026", "10", day, "rollout-2026-10-#{day}T10-00-00-#{id}.jsonl")
    ts = "2026-10-#{day}T01:00:00Z"
    write_jsonl(path, [
      { type: "session_meta", timestamp: ts,
        payload: { id: id, cwd: CWD_A, timestamp: ts, git: { branch: "feat/x" } }.merge(meta) }
    ] + messages.map do |role, text, at|
      { type: "response_item", timestamp: at || ts,
        payload: { type: "message", role: role, content: [{ type: "input_text", text: text }] } }
    end)
    path
  end

  CODEX_CHILD = "019a0000-aaaa-7bbb-8ccc-000000000001"
  CODEX_GRANDCHILD = "019a0000-aaaa-7bbb-8ccc-000000000002"

  # A codex subagent (its own rollout file) is merged into the root thread of its conversation:
  # one session, resumed with the root's id, child hits carry the child's id as agent_id
  def test_codex_subagent_is_grouped_into_root
    write_codex(CODEX_CHILD, "03", { session_id: CODEX_ID, parent_thread_id: CODEX_ID,
                                     source: { subagent: { thread_spawn: { parent_thread_id: CODEX_ID, depth: 1 } } } },
                [["user", "kiwi を調べて"], ["assistant", "kiwi は 2 件"]])
    list, = json_cli("kiwi", "--tool", "codex")
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
    s = list.first
    assert_equal "cd #{CWD_A} && codex resume #{CODEX_ID}", s["resume"]
    assert_equal "banana レビュー", s["title"]
    assert_equal "PR の banana をレビューして", s["first_prompt"]
    assert_equal [CODEX_CHILD, CODEX_CHILD], s["hits"].map { |h| h["agent_id"] }
    assert_equal [CODEX_CHILD], s["subagents"]
    # A word of the parent ANDed with a word of the child
    list, = json_cli("-e", "banana", "-e", "kiwi", "--tool", "codex")
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
    list, _, status = json_cli("kiwi", "--tool", "codex", "--no-subagents")
    assert_empty list
    assert_equal 1, status.exitstatus
    list, = json_cli("--list", "--since", "1d", "--tool", "codex")
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
    # --show of the root finds the child even when its log name sorts before the root's
    out, = json_cli("--show", CODEX_ID)
    assert_equal [CODEX_CHILD], out.drop(1).select { |m| m["text"] == "kiwi を調べて" }.map { |m| m["agent_id"] }
  end

  # Older children name only their parent (no session_id): a grandchild follows the chain to the root
  def test_codex_grandchild_follows_parent_ids
    write_codex(CODEX_CHILD, "03", { source: { subagent: { thread_spawn: { parent_thread_id: CODEX_ID, depth: 1 } } } },
                [["user", "kiwi を調べて"]])
    write_codex(CODEX_GRANDCHILD, "04", { parent_thread_id: CODEX_CHILD,
                                          source: { subagent: { thread_spawn: { parent_thread_id: CODEX_CHILD, depth: 2 } } } },
                [["user", "mango を調べて"]])
    list, = json_cli("-e", "kiwi", "-e", "mango", "--tool", "codex")
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
    assert_equal [CODEX_CHILD, CODEX_GRANDCHILD], list.first["subagents"]
  end

  # Messages a child copied from its parent's history are counted again (not told apart yet)
  def test_codex_child_copied_history_is_counted_again
    write_codex(CODEX_CHILD, "03", { session_id: CODEX_ID, parent_thread_id: CODEX_ID,
                                     source: { subagent: { thread_spawn: { parent_thread_id: CODEX_ID, depth: 1 } } } },
                [["user", "PR の banana をレビューして"], ["assistant", "banana に問題はありません"],
                 ["user", "banana の追加の確認"]])
    list, = json_cli("banana", "--tool", "codex")
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
    s = list.first
    assert_equal 3, s["hit_counts"]["human"]
    assert_equal 2, s["hit_counts"]["agent"]
  end

  # A subagent with no parent id (an older review subagent) stays a session of its own
  def test_codex_subagent_without_parent_stays_separate
    write_codex(CODEX_CHILD, "03", { source: { subagent: "review" } }, [["user", "kiwi をレビュー"]])
    list, = json_cli("kiwi", "--tool", "codex")
    assert_equal [CODEX_CHILD], list.map { |s| s["session_id"] }
    assert_empty json_cli("kiwi", "--tool", "codex", "--no-subagents").first
  end

  # Searching from codex excludes its own conversation ($CODEX_THREAD_ID, and $CODEX_SESSION_ID for
  # the root thread, which also drops the root's subagents)
  def test_excludes_own_codex_session
    write_codex(CODEX_CHILD, "03", { session_id: CODEX_ID, parent_thread_id: CODEX_ID,
                                     source: { subagent: { thread_spawn: { parent_thread_id: CODEX_ID, depth: 1 } } } },
                [["user", "kiwi を調べて"]])
    list, = json_cli("banana", "--tool", "codex", env: { "CODEX_THREAD_ID" => CODEX_ID })
    assert_empty list
    list, = json_cli("kiwi", "--tool", "codex", env: { "CODEX_THREAD_ID" => CODEX_CHILD, "CODEX_SESSION_ID" => CODEX_ID })
    assert_empty list
    list, = json_cli("kiwi", "--tool", "codex", "--include-self", env: { "CODEX_SESSION_ID" => CODEX_ID })
    assert_equal [CODEX_ID], list.map { |s| s["session_id"] }
  end

  CODEX_SIBLING = "019a0000-aaaa-7bbb-8ccc-000000000003"

  def spawn_meta(parent)
    { session_id: CODEX_ID, parent_thread_id: parent,
      source: { subagent: { thread_spawn: { parent_thread_id: parent, depth: 1 } } } }
  end

  # Two sibling subagents saying the same thing are both counted
  def test_codex_sibling_subagents_with_the_same_text_are_both_counted
    write_codex(CODEX_CHILD, "04", spawn_meta(CODEX_ID), [["assistant", "kiwi は問題ありません"]])
    write_codex(CODEX_SIBLING, "04", spawn_meta(CODEX_ID), [["assistant", "kiwi は問題ありません"]])
    list, = json_cli("kiwi", "--tool", "codex")
    s = list.first
    assert_equal 2, s["hit_counts"]["agent"]
    assert_equal [CODEX_CHILD, CODEX_SIBLING], s["hits"].map { |h| h["agent_id"] }.sort
  end

  # The last message of a subagent counts as the conversation's last message
  def test_codex_last_message_includes_subagents
    write_codex(CODEX_CHILD, "04", spawn_meta(CODEX_ID), [["assistant", "kiwi は 2 件"]])
    s = json_cli("banana", "--tool", "codex").first.first
    assert_equal "2026-10-04T01:00:00Z", s["last_message_at"]
    s = json_cli("banana", "--tool", "codex", "--no-subagents").first.first
    assert_equal "2026-10-03T01:00:00Z", s["last_message_at"]
    s = json_cli("banana", "--tool", "codex", "--exclude-session", CODEX_CHILD).first.first
    assert_equal "2026-10-03T01:00:00Z", s["last_message_at"]
  end

  # --show with the root id (or a subagent's id) prints the subagents' messages too
  def test_show_merges_codex_subagents
    write_codex(CODEX_CHILD, "04", spawn_meta(CODEX_ID),
                [["user", "PR の banana をレビューして"], ["assistant", "kiwi は 2 件"]])
    out, = json_cli("--show", CODEX_ID)
    assert_equal CODEX_ID, out.first["session_id"]
    msgs = out.drop(1)
    assert_equal CODEX_CHILD, msgs.find { |m| m["text"] == "kiwi は 2 件" }["agent_id"]
    out, = json_cli("--show", CODEX_CHILD)
    assert_equal CODEX_ID, out.first["session_id"]
    assert_equal msgs, out.drop(1)
    out, = json_cli("--show", CODEX_ID, "--no-subagents")
    refute(out.drop(1).any? { |m| m["text"] == "kiwi は 2 件" })
  end

  # With the root's log gone, the root id from a search still opens the conversation (its subagents)
  def test_show_codex_conversation_without_the_root_log
    root = "019a0000-ffff-7bbb-8ccc-dddddddddddd"
    child = "019b0000-aaaa-7bbb-8ccc-000000000001" # shares no prefix with CODEX_ID
    write_codex(child, "04", spawn_meta(root).merge(session_id: root), [["user", "plum を調べて"]])
    assert_equal [root], json_cli("plum", "--tool", "codex").first.map { |s| s["session_id"] }
    [root, child].each do |id|
      out, _, status = json_cli("--show", id)
      assert_equal 0, status.exitstatus, id
      assert_equal root, out.first["session_id"]
      assert_equal [child], out.drop(1).map { |m| m["agent_id"] }
    end
    # A prefix of both this conversation and CODEX_ID's is ambiguous
    _, err, status = run_cli("--show", "019a0000")
    assert_equal 2, status.exitstatus
    assert_match(/more than one session/, err)
  end

  # With several words, only the files of sessions that have every word are read line by line (a
  # subagent file without the words is kept with its parent); one word reads every file
  def test_files_with_all_terms
    files = Dir.glob(File.join(@claude, "**", "*.jsonl")).sort
    one = SessionGrep::Matcher.new(["banana"], false)
    assert_same files, SessionGrep.files_with_all_terms(files, one, false, SessionGrep::Claude)
    two = SessionGrep::Matcher.new(%w[cherry durian], false)
    kept = SessionGrep.files_with_all_terms(files, two, false, SessionGrep::Claude)
    assert_equal ["#{SID}.jsonl", "agent-afable-1.jsonl"], kept.map { |f| File.basename(f) }
    two_i = SessionGrep::Matcher.new(%w[CHERRY Durian], true)
    assert_equal kept, SessionGrep.files_with_all_terms(files, two_i, true, SessionGrep::Claude)
    none = SessionGrep::Matcher.new(%w[cherry grape], false)
    assert_empty SessionGrep.files_with_all_terms(files, none, false, SessionGrep::Claude)
  end

  def test_parse_time
    now = Time.utc(2026, 11, 1)
    assert_equal now - (3 * 86_400), SessionGrep.parse_time("3d", now: now)
    assert_equal now - (12 * 3600), SessionGrep.parse_time("12h", now: now)
    assert_equal Time.parse("2026-10-01"), SessionGrep.parse_time("2026-10-01")
    assert_raises(OptionParser::InvalidArgument) { SessionGrep.parse_time("someday") }
  end
end
