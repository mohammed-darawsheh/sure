module Zakat
  class AssessmentRecord < ApplicationRecord
    self.table_name = "zakat_assessments"

    belongs_to :user
    def self.authorized_for(user, through: Date.current)
      allowed_ids = user.accessible_accounts.ids
      where(user: user, due_on: ..through).order(:due_on).select do |record|
        next false unless record.breakdown.is_a?(Hash)

        account_ids = record.breakdown["account_ids"]
        account_ids.is_a?(Array) && account_ids.any? && (account_ids - allowed_ids).empty?
      end
    end

    def matches_calculation?(attributes)
      period_started_on == attributes.fetch(:period_started_on) &&
        rule_set_id == attributes.fetch(:rule_set_id) && currency == attributes.fetch(:currency) &&
        amount == attributes.fetch(:amount) && comparable_breakdown(breakdown) == comparable_breakdown(attributes.fetch(:breakdown).as_json)
    end

    validates :period_started_on, :due_on, :rule_set_id, :currency, presence: true
    validates :amount, numericality: { greater_than: 0 }
    validates :due_on, uniqueness: { scope: :user_id }

    private
      def comparable_breakdown(data)
        data.merge("account_ids" => Array(data["account_ids"]).sort,
          "contributions" => Array(data["contributions"]).sort_by { |row| row.fetch("asset_id") })
      end
  end
end
