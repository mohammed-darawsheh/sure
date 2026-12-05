module Zakat
  class Warnings
    CODES = {
      blocking: %i[missing_nisab missing_fx_rate no_balance_data unresolved_anniversary pending_sync],
      assumption: %i[default_classification shared_account_not_counted restricted_funds review_other_asset
                     loan_schedule_unavailable stale_manual_metal_value estimated_start_price stale_metal_price
                     missing_silver_price stale_balance anchor_below_nisab assumed_hawl_start balances_may_be_outdated
                     low_purity_metal restricted_retirement crypto_assumption precautionary_full_value missing_zakat_profile
                     unknown_purpose unsupported_category unknown_ownership missing_metal_type missing_metal_valuation],
      info: %i[default_debt_policy transfer_in_transit classification_applied_retroactively fx_rate_from_earlier_date
               earlier_metal_price account_history_starts last_sync_failed zakat_schema_required missing_history]
    }.flat_map { |severity, codes| codes.map { |code| [ code, severity ] } }.to_h.freeze

    def initialize
      @warnings = {}
    end

    def add(code, account_id, date)
      @warnings[[ code, account_id ]] ||= { code: code, severity: CODES.fetch(code), account_id: account_id,
        date: date, message: I18n.t("zakat.warnings.codes.#{code}") }
      nil
    end

    def list
      @warnings.values
    end

    def separately
      original = @warnings
      @warnings = {}
      value = yield
      [ value, status ]
    ensure
      @warnings = original
    end

    def status
      return :pending_sync if list.any? { |warning| warning[:code] == :pending_sync }
      return :incomplete if list.any? { |warning| warning[:severity] == :blocking }
      return :estimated if list.any? { |warning| warning[:severity] == :assumption }

      :complete
    end
  end
end
