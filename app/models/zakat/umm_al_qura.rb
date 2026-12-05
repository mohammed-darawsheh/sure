# frozen_string_literal: true

require "date"

module Zakat
  class UmmAlQura
    MONTH_STARTS = UmmAlQuraData
    private_constant :MONTH_STARTS

    def self.covers?(date)
      date >= MONTH_STARTS.first && date < MONTH_STARTS.last
    end

    def self.recent_month_starts(date, limit:)
      boundary = MONTH_STARTS.bsearch_index { |start| start > date }
      return [] unless boundary

      first = [ boundary - limit, 0 ].max
      MONTH_STARTS[first...boundary]
    end

    def self.anniversary(date)
      return if date < MONTH_STARTS.first

      next_month = MONTH_STARTS.bsearch_index { |start| start > date }
      return unless next_month && MONTH_STARTS[next_month + 12]

      day_offset = (date - MONTH_STARTS.fetch(next_month - 1)).to_i
      anniversary = MONTH_STARTS.fetch(next_month + 11) + day_offset

      # The policy for day 30 when the anniversary month has 29 days is open.
      anniversary if anniversary < MONTH_STARTS.fetch(next_month + 12)
    end
  end
end
