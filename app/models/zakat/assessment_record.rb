module Zakat
  class AssessmentRecord < ApplicationRecord
    self.table_name = "zakat_assessments"

    belongs_to :user
    def self.authorized_for(user, through: Date.current)
      allowed_ids = user.accessible_accounts.ids
      where(user: user, due_on: ..through).order(:due_on).select do |record|
        (record.breakdown.fetch("account_ids") - allowed_ids).empty?
      end
    end

    validates :period_started_on, :due_on, :rule_set_id, :currency, presence: true
    validates :amount, numericality: { greater_than: 0 }
    validates :due_on, uniqueness: { scope: :user_id }
  end
end
