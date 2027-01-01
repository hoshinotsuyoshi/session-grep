# frozen_string_literal: true

# Finding the lines with a word: rg, judging each line, and fork copies

module SessionGrep
  module_function

  RG_CHUNK = 500

  # Run rg over files and yield (file, line) for each matching line. Called in chunks so the argument
  # list stays short. The chunk is a plain local, not an each_slice block parameter: Spinel before
  # matz/spinel@3a2d0d40d didn't always keep that parameter alive for its GC, so a collection could
  # free it while rg's arguments were being built and the binary then looped forever
  def rg_lines(files, patterns, ignore_case)
    i = 0
    while i < files.size
      chunk = files[i, RG_CHUNK]
      i += RG_CHUNK
      args = ["rg", "--no-config", "-F", "-H", "--null", "--no-messages"]
      args << "-i" if ignore_case
      patterns.each { |p| args << "-e" << p }
      args << "--"
      args += chunk
      IO.popen(args, "rb") do |io|
        io.each_line do |l|
          z = l.index("\0")
          next unless z

          file = l.byteslice(0, z).force_encoding(Encoding::UTF_8)
          yield file, l.byteslice(z + 1, l.bytesize - z - 1).force_encoding(Encoding::UTF_8)
        end
      end
      raise "rg failed (status #{$?.exitstatus})" if $?.exitstatus > 1
    end
  end

  # The files containing the word, listed by rg -l (it stops reading a file at its first match)
  def rg_files(files, term, ignore_case)
    found = []
    i = 0
    while i < files.size
      chunk = files[i, RG_CHUNK]
      i += RG_CHUNK
      args = ["rg", "--no-config", "-l", "-F", "--no-messages"]
      args << "-i" if ignore_case
      args += ["-e", term, "--"] + chunk
      out = IO.popen(args, "rb", &:read)
      raise "rg failed (status #{$?.exitstatus})" if $?.exitstatus > 1

      found.concat(out.force_encoding(Encoding::UTF_8).split("\n"))
    end
    found
  end

  # With several words, keep only the files of sessions where every word appears in some file. Without
  # this, a common word ANDed with a rare one would make rg print the common word's lines from every
  # file. One word needs no narrowing: the line pass reads the same files
  def files_with_all_terms(files, matcher, ignore_case, mod)
    return files if matcher.terms.size < 2

    common = nil
    matcher.terms.each do |t|
      keys = rg_files(files, t, ignore_case).to_set { |f| mod.group_key(f) }
      common = common ? (common & keys) : keys
    end
    files.select { |f| common.include?(mod.group_key(f)) }
  end

  # The words found in one file and its lines containing a word, judged line by line
  class FileScan
    attr_accessor :terms, :entries, :fork_origin

    def initialize
      @terms = Set.new
      @entries = []
      @fork_origin = nil
    end
  end

  # One judged line: its kind, time, the words in it, the snippet (only for shown kinds), its uuid
  # (nil when not parsed or absent) and whether it is marked as a fork's copy (forkedFrom)
  class Entry
    attr_reader :kind, :ts, :terms, :text, :uuid, :copy

    def initialize(kind, ts, terms, text, uuid = nil, copy = false)
      @kind = kind
      @ts = ts
      @terms = terms
      @text = text
      @uuid = uuid
      @copy = copy
    end
  end

  # One rg run prints every line containing a word, so only those lines are read, not whole files.
  # Each line becomes an Entry. Unless meta is shown,
  # lines that can't be a message (mod.meta_line?) are counted as meta without JSON parsing.
  # Returns { file => FileScan }
  def scan_files(files, matcher, opts, mod)
    scans = {}
    gate = !opts[:kinds].include?("meta")
    files = files_with_all_terms(files, matcher, opts[:ignore_case], mod)
    rg_lines(files, matcher.terms, opts[:ignore_case]) do |file, line|
      scan_line((scans[file] ||= FileScan.new), line, matcher, opts, mod, gate)
    end
    scans
  end

  # Judge one line rg printed. gate: meta isn't shown, so lines mod.meta_line? calls meta aren't parsed
  def scan_line(scan, line, matcher, opts, mod, gate)
    found = matcher.found(line)
    # rg -i and Ruby's downcase can disagree on a non-ASCII word. With one word, rg's match says which
    found = matcher.terms if found.empty? && matcher.terms.size == 1
    scan.terms.merge(found)
    return unless matcher.any?(line)

    if gate
      verdict = mod.meta_line?(line)
      return if verdict == :skip

      if verdict == :meta && complete_json?(line)
        scan.entries << Entry.new("meta", nil, matcher.found(line), nil, mod.line_uuid(line))
        return
      end
    end
    rec = parse_json(line)
    return unless rec.is_a?(Hash)
    return if mod.skip?(rec)

    scan_record(scan, rec, line, found, matcher, opts, mod)
  end

  # Add a parsed line's parts with a word to scan, or the line as meta when none of them has one
  def scan_record(scan, rec, line, found, matcher, opts, mod)
    origin = mod.fork_origin(rec)
    scan.fork_origin ||= origin
    ts = record_timestamp(rec, mod)
    uuid = rec["uuid"].is_a?(String) ? rec["uuid"] : nil
    matched = false
    record_parts(rec, mod).each do |kind, text|
      terms = text ? matcher.found(text) : []
      next if terms.empty?

      matched = true
      scan.entries << Entry.new(kind, ts, terms, opts[:kinds].include?(kind) ? snippet(text, matcher) : nil,
                                uuid, !origin.nil?)
    end
    # Lines that matched only in metadata (cwd etc.), not the message body, count as meta
    return if matched

    scan.entries << Entry.new("meta", ts, found, opts[:kinds].include?("meta") ? snippet(line, matcher) : nil,
                              uuid, !origin.nil?)
  end

  # A line counted as meta without parsing must still look like a whole JSON object, since a line
  # that fails to parse is not counted (e.g. the last line of a log that is still being written)
  def complete_json?(line)
    i = line.bytesize - 1
    i -= 1 while i >= 0 && line.getbyte(i) <= 32
    i >= 0 && line.getbyte(i) == 125
  end

  # Keep the files of sessions where every word appears in some file (one session can span several
  # files, like a Claude parent and its subagents). rg prints files in no fixed order, so sort them:
  # the order files are read in decides the order of hits with the same time and of the hit counts
  # (a parent session file sorts before its subagents).
  # The sets are made with to_set and a block on purpose: when every Set in the program came from a
  # bare Set.new, Spinel before 5f01c67fc compiled Set.new to a version whose sets its GC freed while
  # they were still in use (Session#terms broke under SPINEL_GC_STRESS=2)
  def candidate_files(scans, matcher, &session_key)
    files = scans.keys
    per_term = matcher.terms.map { |t| files.select { |f| scans[f].terms.include?(t) } }
    common = per_term.map { |fs| fs.to_set(&session_key) }.reduce(:&)
    files.sort.select { |f| common.include?(session_key.call(f)) }
  end

  # Add one file's judged lines to its session
  def add_hits(session, scan, opts, agent_id)
    session.forked_from ||= scan.fork_origin
    scan.entries.each do |e|
      session.counts[e.kind] += 1
      if e.uuid
        session.line_kinds[e.uuid] = e.kind
        session.copied[e.uuid] = true if e.copy
      end
      next unless opts[:kinds].include?(e.kind)

      session.terms.merge(e.terms)
      session.hits << Hit.new(kind: e.kind, ts: e.ts, agent_id: agent_id, text: e.text, uuid: e.uuid,
                              terms: e.terms)
    end
  end

  # A fork (/branch, /fork) copies the original's lines into the new session with the same uuid. The
  # copies count toward the AND of their own session (already done), but each line is shown and counted
  # in one of the listed sessions only, with the others named in also_in. The line goes to a session
  # where it isn't marked as a copy (forkedFrom); /fork doesn't mark its copies, so then it goes to the
  # session with the later last message, and on a tie to the larger id.
  # list is sorted oldest first. With a limit, sessions are taken newest first until `limit` of them
  # still show a line, and the lines are shared out among those only, so a line is never given to a
  # session that --limit then cuts. A session left with no line to show is dropped
  def merge_fork_copies(list, limit)
    chosen = list
    if limit
      chosen = []
      list.reverse_each do |s|
        chosen.unshift(s)
        break if shown_sessions(chosen, fork_copy_plan(chosen)).size >= limit
      end
    end
    plan = fork_copy_plan(chosen)
    plan.each do |uuid, owner, others|
      owner.hits.each { |h| h.also_in = others.map(&:id) if h.uuid == uuid }
      others.each do |s|
        kind = s.line_kinds[uuid]
        s.counts[kind] -= 1
        s.counts.delete(kind) if s.counts[kind] <= 0
        s.hits.reject! { |h| h.uuid == uuid }
      end
    end
    chosen.select { |s| s.hits.any? }
  end

  # [uuid, the session showing it, the other sessions holding it] for each uuid in two or more sessions
  def fork_copy_plan(list)
    holders = {}
    list.each do |s|
      s.line_kinds.each_key { |u| (holders[u] ||= []) << s }
    end
    plan = []
    holders.each do |uuid, ss|
      next if ss.size < 2

      owner = ss.max_by { |s| [s.copied[uuid] ? 0 : 1, s.sort_time, s.id] }
      plan << [uuid, owner, ss.reject { |s| s.equal?(owner) }]
    end
    plan
  end

  # The sessions that would still show a line after the plan
  def shown_sessions(list, plan)
    gone = {}
    plan.each do |uuid, _, others|
      others.each { |s| (gone["#{s.tool}:#{s.id}"] ||= {})[uuid] = true }
    end
    list.select do |s|
      g = gone["#{s.tool}:#{s.id}"]
      s.hits.any? { |h| g.nil? || h.uuid.nil? || !g[h.uuid] }
    end
  end

  # The value of the top-level "type" key of a JSON line, read from the start without parsing the
  # whole line. Gives up (nil) at the first object or array value, or at anything unusual (escapes etc.)
  def top_level_type(line)
    n = line.bytesize
    i = skip_space(line, 0)
    return nil unless line.getbyte(i) == 123 # {

    i += 1
    while i < n
      i = skip_space(line, i)
      return nil unless line.getbyte(i) == 34 # "

      key_end = string_end(line, i)
      return nil unless key_end

      key = line.byteslice(i + 1, key_end - i - 2)
      i = skip_space(line, key_end)
      return nil unless line.getbyte(i) == 58 # :

      i = skip_space(line, i + 1)
      c = line.getbyte(i)
      if c == 34
        value_end = string_end(line, i)
        return nil unless value_end
        return line.byteslice(i + 1, value_end - i - 2) if key == "type"

        i = value_end
      else
        return nil if c.nil? || c == 123 || c == 91 || key == "type" # { [
        i += 1 while i < n && line.getbyte(i) != 44 && line.getbyte(i) != 125 # , }
      end
      i = skip_space(line, i)
      return nil unless line.getbyte(i) == 44

      i += 1
    end
    nil
  end

  def skip_space(line, i)
    n = line.bytesize
    i += 1 while i < n && line.getbyte(i) <= 32
    i
  end

  # Index just past the closing quote of the string starting at i. nil for a string with escapes,
  # so a key or value is never misread
  def string_end(line, i)
    n = line.bytesize
    j = i + 1
    while j < n
      b = line.getbyte(j)
      return nil if b == 92 # backslash
      return j + 1 if b == 34

      j += 1
    end
    nil
  end

  # Read the file from the end and return the time of the last message (human / hc / agent)
  def last_message_at(path, mod, chunk: 1 << 20, max_bytes: 32 << 20)
    File.open(path, "rb") do |f|
      pos = f.size
      carry = String.new(encoding: Encoding::BINARY)
      read = 0
      while pos.positive? && read < max_bytes
        n = [chunk, pos].min
        pos -= n
        f.seek(pos)
        buf = f.read(n) + carry
        read += n
        lines = buf.split("\n")
        carry = pos.positive? ? lines.shift.to_s : String.new(encoding: Encoding::BINARY)
        lines.reverse_each do |l|
          next unless mod.message_line?(l)

          rec = parse_json(l.dup.force_encoding(Encoding::UTF_8))
          next unless rec.is_a?(Hash)

          kind, body = mod.classify(rec)
          next if mod == Agy && body.strip.empty?
          next unless MESSAGE_KINDS.include?(kind)

          ts = record_timestamp(rec, mod)
          return ts if parse_ts(ts)
        end
      end
    end
    nil
  end
end
