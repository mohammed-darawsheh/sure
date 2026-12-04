module ZakatHelper
  def zakat_tab_path(tab = @tab, **options)
    zakat_path(tab: (tab unless tab == "overview"), **options)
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

  def zakat_asset_path(id)
    zakat_tab_path("assets", asset: id, anchor: "asset-#{id}")
  end

  def zakat_status_pill(status)
    tone = case status
    when "met", "completed", "included", "paid" then :indigo
    when "review", "waiting", "pending", "partial", "interrupted", "uncertain", "deferred", "stale_gold", "partial_payment", "overdue" then :amber
    else :gray
    end
    render DS::Pill.new(label: t("zakat.statuses.#{status}"), tone: tone)
  end

  def zakat_assets
    @snapshot.assets.select do |asset|
      (@asset_type.nil? || asset[:type] == @asset_type) &&
        (@asset_status.nil? || asset[:statuses].include?(@asset_status)) &&
        (@query.blank? || asset[:name].downcase.include?(@query.downcase))
    end
  end

  def zakat_totals
    %i[value eligible included pending excluded review waiting].index_with do |field|
      values = @snapshot.assets.map { |asset| asset[field] }
      values.sum if @snapshot.available_balance? && values.none?(&:nil?)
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
    if @snapshot.incomplete? && @snapshot.obligations.empty?
      t("zakat.overview.unknown_due")
    elsif @snapshot.status == :estimated
      t("zakat.overview.estimated_due")
    elsif @snapshot.obligations.any?
      t("zakat.overview.identified_unpaid")
    else
      t("zakat.overview.no_due")
    end
  end

  def zakat_obligation_status(obligation)
    return "paid" if @snapshot.outstanding(obligation).zero?
    return "overdue" if obligation[:overdue]
    return "partial_payment" if @snapshot.paid_for(obligation).positive?

    "unpaid"
  end
end
