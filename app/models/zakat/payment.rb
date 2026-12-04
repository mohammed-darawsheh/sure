module Zakat
  class Payment < ApplicationRecord
    self.table_name = "zakat_payments"

    belongs_to :assessment_record, class_name: "Zakat::AssessmentRecord", foreign_key: :zakat_assessment_id

    validates :request_id, presence: true, uniqueness: { scope: :zakat_assessment_id },
      format: { with: /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i }
    validates :paid_on, presence: true, comparison: { less_than_or_equal_to: -> { Date.current } }
    validates :amount, numericality: { greater_than: 0 }
    validates :note, length: { maximum: 140 }
    validate :within_assessment

    private
      def within_assessment
        return unless assessment_record && amount&.finite?

        precision = Money::Currency.new(assessment_record.currency).default_precision
        errors.add(:amount, :invalid) if amount.round(precision) != amount
        paid = self.class.where(zakat_assessment_id: zakat_assessment_id).sum(:amount)
        errors.add(:amount, :less_than_or_equal_to, count: assessment_record.amount - paid) if amount > assessment_record.amount - paid
        errors.add(:paid_on, :invalid) if paid_on && paid_on < assessment_record.due_on
      end
  end
end
