# frozen_string_literal: true

# Helpers for JSON, times and text shared by the rest

module SessionGrep
  module_function

  def parse_json(line)
    JSON.parse(line)
  rescue JSON::ParserError, EncodingError
    nil
  end

  def parse_ts(ts)
    ts && Time.parse(ts.to_s)
  rescue ArgumentError
    nil
  end

  def record_timestamp(rec, mod)
    mod == Agy ? rec["created_at"] : rec["timestamp"]
  end

  # Not a ternary or if/else: from those, Spinel 4586f9b85 made C that did not compile (sp_PtrArray for sp_PolyArray)
  def record_parts(rec, mod)
    return [mod.classify(rec)] unless mod == Agy

    Agy.parts(rec)
  end

  def one_line(str)
    str.to_s.gsub(/\s+/, " ").strip
  end

  def truncate(str, width = SNIPPET_WIDTH)
    s = one_line(str)
    s.length > width ? "#{s[0, width - 1]}…" : s
  end

  # Cut out the text around the matched word. When the words found are too far apart to fit, cut a
  # piece around each of them instead, so the snippet shows every word in the line: each word is kept
  # whole, and the context around them shares what is left of the width
  def snippet(text, matcher, width = SNIPPET_WIDTH)
    s = one_line(text)
    spans = matcher.spans(s)
    return truncate(s, width) if spans.empty? || s.length <= width

    first = spans.first[0]
    last_end = spans.map { |pos, len| pos + len }.max # a word inside a longer word can end earlier
    if last_end - first <= width - (width / 3)
      start = [first - (width / 3), 0].max
      return "#{start.positive? ? '…' : ''}#{s[start, width]}#{start + width < s.length ? '…' : ''}"
    end

    groups = spans.map { |pos, len| [pos, pos + len] }
    loop do
      context = piece_context(groups, width)
      merged = []
      groups.each do |g|
        if !merged.empty? && g[0] - merged.last[1] <= context
          merged.last[1] = [merged.last[1], g[1]].max
        else
          merged << [g[0], g[1]]
        end
      end
      break if merged.size == groups.size

      groups = merged
    end
    pieces(s, groups, piece_context(groups, width))
  end

  # The context each piece gets: the width left after the words, shared equally
  def piece_context(groups, width)
    [(width - groups.sum { |g| g[1] - g[0] }) / groups.size, 0].max
  end

  # One piece per [from, to) group, with a third of the context before it and the rest after,
  # joined with "…" where text is left out
  def pieces(s, groups, context)
    out = +""
    prev_end = 0
    groups.each do |from, to|
      start = [from - (context / 3), prev_end].max
      finish = [to + context - (context / 3), s.length].min
      out << "…" if start > prev_end
      out << s[start, finish - start]
      prev_end = finish
    end
    out << "…" if prev_end < s.length
    out
  end

  def starts_with_any?(text, prefixes)
    t = text.to_s.lstrip
    prefixes.any? { |p| t.start_with?(p) }
  end

  # The kind of a user message's text: meta when the tool injected it (meta_prefixes, from the tool's
  # module), hc for a message between agents, else human. Every tool judges user text here
  def user_text_kind(text, meta_prefixes)
    return "meta" if starts_with_any?(text, meta_prefixes)
    return "hc" if starts_with_any?(text, HC_PREFIXES)

    "human"
  end

  # Turn "3d", "12h", "2w", or "2026-10-01" into a Time
  def parse_time(str, now: Time.now)
    case str
    when /\A(\d+)([mhdw])\z/
      n = Regexp.last_match(1).to_i
      sec = { "m" => 60, "h" => 3600, "d" => 86_400, "w" => 604_800 }[Regexp.last_match(2)]
      now - (n * sec)
    else
      Time.parse(str)
    end
  rescue ArgumentError
    raise OptionParser::InvalidArgument, "can't parse time: #{str} (e.g. 3d, 12h, 2w, 2026-10-01)"
  end

  def date_only?(str)
    str.match?(/\A\d{4}-\d{2}-\d{2}\z/)
  end

  def next_midnight(time)
    # Advance the calendar date in UTC, then construct midnight in local time.
    tomorrow = Time.utc(time.year, time.month, time.day) + 86_400
    Time.local(tomorrow.year, tomorrow.month, tomorrow.day)
  end
end
