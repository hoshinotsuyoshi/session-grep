# frozen_string_literal: true

module SessionGrep
  # Search words (ANDed when several). Tests lines and reports which words they contain
  class Matcher
    attr_reader :terms

    def initialize(terms, ignore_case)
      @terms = terms
      @ignore_case = ignore_case
      @needles = ignore_case ? terms.map(&:downcase) : terms
    end

    def any?(str)
      s = norm(str)
      @needles.any? { |n| s.include?(n) }
    end

    def found(str)
      s = norm(str)
      @terms.select.with_index { |_, i| s.include?(@needles[i]) }
    end

    # [position, length] in str of the first match of each word found, in position order
    def spans(str)
      s = norm(str)
      found = @needles.filter_map { |n| (i = s.index(n)) && [i, n.length] }
      return found.sort if s.length == str.length

      # Some characters get longer when downcased (İ), so map positions back to str
      at = []
      str.each_char.with_index { |c, i| norm(c).length.times { at << i } }
      return [] unless at.size == s.length

      found.map { |i, len| [at[i], at[i + len - 1] + 1 - at[i]] }.sort
    end

    private

    def norm(str)
      @ignore_case ? str.to_s.downcase : str.to_s
    end
  end
end
