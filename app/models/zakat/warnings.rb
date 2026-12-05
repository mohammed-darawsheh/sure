module Zakat
  class Warnings
    NON_BLOCKING = {
      zakat_schema_required: :info,
      excluded_from_estimate: :assumption,
      unsupported_excluded_from_estimate: :assumption
    }.freeze

    def initialize
      @warnings = {}
      @by_account = {}
    end

    def add(code, account_id = nil, date = nil)
      severity = NON_BLOCKING.fetch(code, :blocking)
      @by_account[account_id] ||= code if account_id
      @warnings[[ code, account_id ]] ||= { code: code, severity: severity, account_id: account_id, date: date }
      nil
    end

    def list
      @warnings.values
    end

    def for_account(account_id)
      @by_account[account_id]
    end

    def status
      return :pending_sync if list.any? { |warning| warning[:code] == :pending_sync }
      return :incomplete if list.any? { |warning| warning[:severity] == :blocking }

      list.any? { |warning| warning[:severity] == :assumption } ? :estimated : :complete
    end
  end
end
