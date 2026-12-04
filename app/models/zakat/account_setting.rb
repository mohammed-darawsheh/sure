class Zakat::AccountSetting < ApplicationRecord
  self.table_name = "zakat_account_settings"

  belongs_to :user
  belongs_to :account

  scope :accessible_to, ->(user) { where(user: user, account_id: user.accessible_accounts.select(:id)) }

  validates :account_id, uniqueness: { scope: :user_id }
  validates :category, inclusion: { in: %w[cash] }, allow_nil: true
  validates :category, presence: true, if: :included?
  validate :valid_inclusion_value
  validate :valid_ownership_fraction
  validate :account_access

  private
    def valid_inclusion_value
      unless [ true, false, "true", "false", "1", "0", 1, 0 ].include?(included_before_type_cast)
        errors.add(:included, :invalid)
      end
    end

    def valid_ownership_fraction
      raw = ownership_fraction_before_type_cast
      return if raw.nil? || raw == ""

      decimal = BigDecimal(raw.to_s, exception: false) if raw.is_a?(String) || raw.is_a?(Integer) || raw.is_a?(BigDecimal)
      unless decimal&.finite? && decimal.between?(0, 1)
        errors.add(:ownership_fraction, :invalid)
      end
    end

    def account_access
      return unless user && account

      if account.family_id != user.family_id
        errors.add(:account, "must belong to the same family")
      elsif !user.accessible_accounts.exists?(id: account.id)
        errors.add(:account, "must be accessible to the user")
      end
    end
end
