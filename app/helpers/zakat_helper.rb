module ZakatHelper
  def zakat_currency_options
    Money::Currency.as_options.map { |currency| [ "#{currency.iso_code} · #{currency.name}", currency.iso_code ] }
  end

  def zakat_options(section, keys)
    keys.map { |key| [ t("zakat.configuration.#{section}.#{key}"), key ] }
  end

  def zakat_scheduled_principal(account, position)
    return unless account.accountable_type == "Loan" && position.effective_on && position.facts["policy"]

    schedule = Loan::AmortizationSchedule.for(account.accountable)
    return unless schedule

    date = position.effective_on
    ends_on = position.facts["policy"] == "currently_due" ? date : Zakat::UmmAlQura.anniversary(date)
    return unless ends_on

    amounts = schedule.payments.select { |payment| (date..ends_on).cover?(payment.date) }.map(&:principal)
    amounts.reduce(:+)
  end

  def zakat_tab_path(tab = @tab, valuation_date: @assessment_date, **options)
    zakat_path(tab: (tab unless tab == "overview"), valuation_date: valuation_date, **options)
  end

  def zakat_payment_dialog_path(**options)
    payment_zakat_path(valuation_date: @assessment_date, **options)
  end

  def zakat_money(value, currency: @snapshot.currency)
    value.nil? ? t("zakat.labels.unknown") : format_money(Money.new(value, currency))
  end

  def zakat_date(value, format: :long)
    value ? l(value, format: format) : t("zakat.labels.unknown")
  end

  def zakat_asset_name(id)
    asset = @snapshot.assets.find { |item| item[:id] == id }
    asset&.fetch(:name, nil) || t("zakat.assets.unavailable_asset")
  end

  def zakat_contributions(obligation)
    Array(obligation[:contributions]).filter_map do |contribution|
      asset = @snapshot.assets.find { |item| item[:id] == contribution[:asset_id] }
      [ contribution, asset ] if asset
    end
  end

  def zakat_asset_path(id)
    zakat_tab_path("assets", asset: id, anchor: "asset-#{id}")
  end

  def zakat_record_id(type, record)
    "zakat-#{type}-#{record[:id]}" if record[:id].present?
  end

  def zakat_status_pill(status)
    tone = case status
    when "met", "completed", "included", "paid" then :indigo
    when "review", "waiting", "pending", "partial", "interrupted", "uncertain", "deferred", "stale_gold", "partial_payment", "overdue" then :amber
    else :gray
    end
    label = t("zakat.statuses.#{status.presence || 'unknown'}", default: t("zakat.statuses.unknown"))
    render DS::Pill.new(label: label, tone: tone)
  end

  def zakat_warning_path(warning)
    if %i[missing_nisab missing_silver_price stale_metal_price].include?(warning[:code])
      zakat_tab_path(panel: "settings", price_date: warning[:date], metal: (warning[:code] == :missing_silver_price ? "silver" : "gold"), anchor: "zakat-support")
    elsif warning[:account_id] && %i[missing_fx_rate no_balance_data pending_sync].include?(warning[:code])
      account_path(warning[:account_id])
    elsif warning[:account_id]
      zakat_asset_path(warning[:account_id])
    else
      zakat_tab_path(panel: "settings", anchor: "zakat-support")
    end
  end

  def zakat_warning_text(warning)
    message = t("zakat.warnings.codes.#{warning[:code]}", default: t("zakat.warnings.other"))
    asset = @snapshot.assets.find { |item| item[:id] == warning[:account_id] }
    date = zakat_date(warning[:date]) if warning[:date]
    [ message, asset&.fetch(:name, nil), date ].compact.join(" · ")
  end

  def zakat_assets
    @snapshot.assets.select do |asset|
      (@asset_type.nil? || asset[:type] == @asset_type) &&
        (@asset_status.nil? || asset[:statuses].include?(@asset_status)) &&
        (@query.blank? || asset[:name].downcase.include?(@query.downcase))
    end
  end

  def zakat_totals
    balances_available = @snapshot.available_balance? && @snapshot.assets.any?
    %i[value eligible included pending excluded review waiting].index_with do |field|
      values = @snapshot.assets.map { |asset| asset[field] }
      values.sum if balances_available && values.none?(&:nil?)
    end
  end

  def zakat_breakdown_stats
    zakat_totals.slice(:included, :pending, :waiting, :excluded, :review).select { |_, amount| amount&.positive? }
  end

  def zakat_lot_groups
    @snapshot.lots
      .select { |lot| @lot_status.nil? || lot[:status] == @lot_status }
      .sort_by { |lot| lot[:maturity] || Date.new(9999) }
      .group_by do |lot|
        case @group_by
        when "account" then zakat_asset_name(lot[:asset_id])
        when "status" then t("zakat.statuses.#{lot[:status]}")
        when "source" then t("zakat.sources.#{lot[:source]}")
        else
          lot[:maturity] ? l(lot[:maturity], format: :short_month_year) : t("zakat.labels.unknown_date")
        end
      end
  end

  def zakat_upcoming
    @snapshot.lots.select { |lot| lot[:maturity] && @snapshot.as_of && lot[:maturity] > @snapshot.as_of && lot[:potential] }.sort_by { |lot| lot[:maturity] }
  end

  def zakat_due_heading
    key = if @snapshot.outstanding_total
      :identified_unpaid
    elsif @snapshot.identified_total
      :identified_due
    elsif @snapshot.headline_amount.nil?
      :unknown_due
    elsif @snapshot.status == :estimated
      :estimated_due
    elsif @snapshot.headline_amount.zero?
      :no_due
    else
      :assessed_due
    end
    t("zakat.overview.#{key}")
  end

  def zakat_obligation_status(obligation)
    remaining = @snapshot.outstanding(obligation)
    return "unknown" if remaining.nil?
    return "paid" if remaining.zero?
    return "overdue" if obligation[:overdue]
    return "partial_payment" if @snapshot.paid_for(obligation).positive?

    "unpaid"
  end
end
