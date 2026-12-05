# frozen_string_literal: true

require "date"

module Zakat
  class PalestinianNisab
    DECISIONS = [
      {
        amount: 7000,
        currency: "JOD",
        decision_date: Date.new(2026, 2, 12).freeze,
        decision_number: "235/1",
        source_url: "https://www.darifta.ps/majles/show.php?id=481"
      }.freeze,
      {
        amount: 5600,
        currency: "JOD",
        decision_date: Date.new(2025, 2, 20).freeze,
        decision_number: "225/1",
        source_url: "https://www.darifta.ps/majles/show.php?id=462"
      }.freeze
    ].freeze
    private_constant :DECISIONS

    def self.call(valuation_date:)
      date = valuation_date.is_a?(Date) ? valuation_date.to_date : Date.iso8601(valuation_date)
      return { status: :incomplete } if date.year > DECISIONS.first.fetch(:decision_date).year

      decision = DECISIONS.find { |entry| entry.fetch(:decision_date) <= date }

      return { status: :incomplete } unless decision

      decision.merge(status: :complete)
    end
  end
end
