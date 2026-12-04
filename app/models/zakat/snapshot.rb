module Zakat
  # The Sure integration can populate this presentation input when results become available.
  class Snapshot
    attr_reader :currency, :assets, :nisab_groups, :lots, :reviews, :obligations,
                :payments, :nisab_history, :as_of, :status

    def initialize(currency:, assets: [], nisab_groups: [], lots: [], reviews: [],
                   obligations: [], payments: [], nisab_history: [], as_of: nil, status: :unavailable)
      @currency = currency
      @assets = assets
      @nisab_groups = nisab_groups
      @lots = lots
      @reviews = reviews
      @obligations = obligations
      @payments = payments
      @nisab_history = nisab_history
      @as_of = as_of
      @status = status
    end

    def self.available?
      Rails.env.local?
    end

    def self.for_family(family)
      new(currency: family.primary_currency_code)
    end

    def paid_for(obligation)
      payments.select { |payment| payment[:obligation_id] == obligation[:id] }.sum { |payment| payment[:amount] }
    end

    def outstanding(obligation)
      obligation[:amount] - paid_for(obligation)
    end

    def outstanding_total
      obligations.sum { |obligation| outstanding(obligation) }
    end

    def pending_reviews
      reviews.reject { |review| review[:status] == "pending" }
    end

    def incomplete?
      status.in?([ :incomplete, :unavailable, :loading, :error ])
    end

    def available_balance?
      status.in?([ :complete, :incomplete, :estimated ])
    end
  end
end
