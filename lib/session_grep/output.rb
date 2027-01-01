# frozen_string_literal: true

# Printing search results as text or JSON Lines

module SessionGrep
  module_function

  # Format a time as "HH:MM", or "MM-DD HH:MM" if the date differs from the previous one. Returns [string, date]
  def stamp(ts, prev_date)
    t = ts.is_a?(Time) ? ts : parse_ts(ts)
    return ["", prev_date] if t.nil?

    t = t.localtime
    date = t.strftime("%Y-%m-%d")
    [date == prev_date ? t.strftime("%H:%M") : t.strftime("%m-%d %H:%M"), date]
  end

  def print_text(list, opts, io = $stdout)
    terms = opts[:terms].uniq
    missing = missing_terms(list, terms)
    list.each { |s| print_session(s, opts, terms, missing, io) }
  end

  # The words each session doesn't show in its own lines: a fork's copies are shown in the original
  # session only (with "also in"), so the original's lines should show them. { session id => words }
  def missing_terms(list, terms)
    missing = {}
    list.each do |s|
      own = s.hits.flat_map { |h| h.terms || [] }
      left = terms.reject { |t| own.include?(t) }
      missing[s.id] = left unless left.empty?
    end
    missing
  end

  def print_session(s, opts, terms, missing, io)
    cwd = s.cwd ? s.cwd.sub(Dir.home, "~") : "?"
    head = s.sort_time.localtime
    date = head.strftime("%Y-%m-%d")
    line = "#{head.strftime('%Y-%m-%d %H:%M')}  #{s.tool}  #{cwd}  #{s.branch}"
    # Also show the log's mtime if it is later than the last message (the log grew from tool runs or waiting)
    if s.last_message_at && s.updated_at && s.updated_at - head >= 60
      line += "  (log #{stamp(s.updated_at, date).first})"
    end
    io.puts line
    io.puts "  title: #{s.title}" if s.title
    io.puts "  fork of: #{s.forked_from}" if s.forked_from
    io.puts "  first: #{s.first_prompt}" if s.first_prompt
    shown = shown_hits(s.hits, terms, opts[:max_hits], missing)
    prev = date
    shown.each do |h|
      who = h.agent_id ? "#{h.kind}@#{h.agent_id[0, 20]}" : h.kind
      time, prev = stamp(h.ts, prev)
      also = h.also_in ? "  (also in #{h.also_in.join(', ')})" : ""
      io.puts "  [#{who} #{time}] #{h.text}#{also}"
    end
    rest = s.hits.size - shown.size
    hidden = s.counts.reject { |k, _| opts[:kinds].include?(k) }.reject { |k, _| k == "meta" }
    extra = []
    extra << "+#{rest} more" if rest.positive?
    extra << hidden.map { |k, n| "#{n} in #{k}" }.join(", ") unless hidden.empty?
    io.puts "  (#{extra.join('; ')})" unless extra.empty?
    io.puts "  resume: #{s.resume_command}"
    io.puts
  end

  # The hits text output shows: with several words, first the hits that show words not yet shown
  # (most new words first, then earliest), then the earliest of the rest; printed in time order.
  # Each pick shows at least one new word, so every word is shown when max >= the number of words.
  # With fewer slots this greedy choice can miss a combination that shows more words.
  # missing: { session id => words it doesn't show itself }. After the words of this session, the
  # slots left go to hits also in such a session (also_in) that show those words for it. That second
  # step is greedy too, so with few slots it can miss some of those words
  def shown_hits(hits, terms, max, missing = {})
    return hits.first(max) if terms.size < 2

    others = hits.map do |h|
      own = h.terms || []
      (h.also_in || []).flat_map { |id| (missing[id] || []).select { |t| own.include?(t) }.map { |t| "#{id}\n#{t}" } }
    end
    picked = []
    pick_covering(hits.map { |h| h.terms || [] }, terms, picked, max)
    pick_covering(others, others.flatten.uniq, picked, max)
    hits.each_index do |i|
      break if picked.size >= max

      picked << i unless picked.include?(i)
    end
    picked.sort.map { |i| hits[i] }
  end

  # Adds to picked (indexes) the items that cover the most of wanted not yet covered, earliest first,
  # until wanted is covered or picked has max items. covers[i] is what item i covers
  def pick_covering(covers, wanted, picked, max)
    left = wanted.reject { |w| picked.any? { |i| covers[i].include?(w) } }
    while picked.size < max && !left.empty?
      best = nil
      best_count = 0
      covers.each_with_index do |c, i|
        next if picked.include?(i)

        count = left.count { |w| c.include?(w) }
        if count > best_count
          best = i
          best_count = count
        end
      end
      break if best.nil?

      picked << best
      left = left.reject { |w| covers[best].include?(w) }
    end
  end

  def print_json(list, opts, io = $stdout)
    list.each { |s| io.puts JSON.generate(s.to_h(opts[:kinds])) }
  end
end
