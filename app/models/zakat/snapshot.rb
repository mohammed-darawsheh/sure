module Zakat
  class Snapshot
    attr_reader :currency, :assets, :nisab_groups, :lots, :reviews, :obligations,
                :payments, :nisab_history, :as_of, :status, :warnings, :methodology,
                :zakat_due

    def initialize(currency:, assets: [], nisab_groups: [], lots: [], reviews: [],
                   obligations: [], payments: nil, nisab_history: [], as_of: nil, status: :unavailable,
                   warnings: [], methodology: {}, zakat_due: nil, historical_assessments: false)
      @currency = currency
      @assets = assets
      @nisab_groups = nisab_groups
      @lots = lots
      @reviews = reviews
      @nisab_history = nisab_history
      @as_of = as_of
      @status = status
      @warnings = warnings
      @methodology = methodology
      @zakat_due = zakat_due
      @historical_assessments = historical_assessments
      @obligations = obligations.select { |obligation| confirmed_obligation?(obligation) }
      @payment_history_available = !payments.nil?
      @payments = Array(payments).select { |payment| @obligations.any? { |obligation| obligation[:id] == payment[:obligation_id] } }
    end

    def self.available?
      Rails.env.local?
    end

    def self.for_viewer(viewer, assessment_date:)
      # The integration must use this scope before calculating any aggregate.
      accounts = viewer.accessible_accounts
      status = accounts.exists? ? :unavailable : :empty
      new(currency: viewer.family.primary_currency_code, status: status)
    end

    def historical_assessments?
      @historical_assessments
    end

    def payment_history_available?
      @payment_history_available
    end

    def paid_for(obligation)
      return unless payment_history_available?

      confirmed = payments.select do |payment|
        payment[:obligation_id] == obligation[:id] && payment[:status].in?([ nil, "confirmed" ])
      end
      sum_known_amounts(confirmed.pluck(:amount))
    end

    def outstanding(obligation)
      paid = paid_for(obligation)
      obligation[:amount] - paid if obligation[:amount] && paid
    end

    def identified_total
      sum_known_amounts(obligations.pluck(:amount)) if payment_totals_available?
    end

    def paid_total
      sum_known_amounts(obligations.map { |obligation| paid_for(obligation) }) if payment_totals_available?
    end

    def outstanding_total
      sum_known_amounts(obligations.map { |obligation| outstanding(obligation) }) if payment_totals_available?
    end

    def headline_amount
      if obligations.any?
        outstanding_total || identified_total
      elsif status.in?([ :complete, :estimated ])
        zakat_due
      end
    end

    def pending_reviews
      reviews.reject { |review| review[:status].in?([ "pending", "pending_review", "resolved" ]) }
    end

    def empty?
      status == :empty && obligations.empty?
    end

    def available_balance?
      status.in?([ :complete, :incomplete, :estimated ])
    end

    def completed_hawl_total
      completed = lots.select { |lot| lot[:status] == "completed" }
      sum_known_amounts(completed.pluck(:remaining)) if completed.any?
    end

    private
      def confirmed_obligation?(obligation)
        obligation[:confirmed] == true || (status == :complete && !obligation.key?(:confirmed))
      end

      def payment_totals_available?
        obligations.any?
      end

      def sum_known_amounts(amounts)
        amounts.sum if amounts.none?(&:nil?)
      end
  end
end
