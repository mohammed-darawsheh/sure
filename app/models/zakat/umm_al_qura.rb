# frozen_string_literal: true

require "date"

module Zakat
  class UmmAlQura
    # First days of Hijri months from ICU 79.1 (islamic-umalqura), in UTC.
    # Starts at 1 Sha'ban 1446 AH. The last entry bounds the final month.
    MONTH_STARTS = %w[
      2025-01-31 2025-03-01 2025-03-30 2025-04-29 2025-05-28
      2025-06-26 2025-07-26 2025-08-24 2025-09-23 2025-10-23 2025-11-22
      2025-12-21 2026-01-20 2026-02-18 2026-03-20 2026-04-18 2026-05-18
      2026-06-16 2026-07-15 2026-08-14 2026-09-12 2026-10-12 2026-11-11
      2026-12-10 2027-01-09 2027-02-08 2027-03-09 2027-04-08 2027-05-07
      2027-06-06 2027-07-05 2027-08-03 2027-09-02 2027-10-01 2027-10-31
      2027-11-29 2027-12-29 2028-01-28 2028-02-26 2028-03-27 2028-04-26
      2028-05-25
    ].map { |date| Date.iso8601(date).freeze }.freeze
    private_constant :MONTH_STARTS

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
