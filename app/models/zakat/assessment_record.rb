module Zakat
  class AssessmentRecord < ApplicationRecord
    self.table_name = "zakat_assessments"

    belongs_to :user
    scope :active, -> { where(superseded_at: nil) }
    scope :authorized_for, ->(user, through: Date.current) { where(user: user, due_on: ..through).order(:due_on, :created_at) }

    validates :period_started_on, :due_on, :rule_set_id, :currency, presence: true
    validates :amount, numericality: { greater_than_or_equal_to: 0 }
    validates :due_on, uniqueness: { scope: :user_id, conditions: -> { active } }, if: -> { superseded_at.nil? }

    def replace_with!(attributes)
      update!(superseded_at: Time.current)
      replacement = self.class.create!(attributes.merge(user: user))
      update!(superseded_by_id: replacement.id)
      Payment.where(zakat_assessment_id: id).update_all(zakat_assessment_id: replacement.id)
      replacement
    end
  end
end
