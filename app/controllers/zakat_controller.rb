class ZakatController < ApplicationController
  TABS = %w[overview assets hawl review payments].freeze
  GROUPS = %w[maturity account status source].freeze
  LOT_STATUSES = %w[completed pending waiting interrupted review].freeze

  before_action :require_local_preview!, :require_preview_features!, :load_snapshot

  def show
    render :show, status: :unprocessable_entity if @invalid_assessment_date
  end

  def payment
    @tab = "payments"
    @obligation_id = params[:obligation_id]
    @show_payment = true
    status = @invalid_assessment_date ? :unprocessable_entity : :ok

    if turbo_frame_request?
      render partial: "payment_dialog", status: status
    else
      render :show, status: status
    end
  end

  private
    def require_local_preview!
      head :not_found unless Zakat::Snapshot.available?
    end

    def load_snapshot
      @assessment_date = assessment_date_param
      @snapshot = snapshot_for_assessment
      @tab = params[:tab].presence_in(TABS) || "overview"
      @asset = params[:asset].presence
      @query = params[:q].to_s.first(100)
      @asset_type = params[:type].presence_in(@snapshot.assets.pluck(:type).uniq)
      @asset_status = params[:status].presence_in(@snapshot.assets.flat_map { |asset| asset[:statuses] }.uniq)
      @lot_status = params[:lot_status].presence_in(LOT_STATUSES)
      @group_by = params[:group].presence_in(GROUPS) || "maturity"
    end

    def snapshot_for_assessment
      unavailable = -> { Zakat::Snapshot.new(currency: Current.family.primary_currency_code) }
      return unavailable.call if @invalid_assessment_date

      snapshot = Zakat::Snapshot.for_viewer(Current.user, assessment_date: @assessment_date)
      return unavailable.call if @assessment_date && !snapshot.historical_assessments?

      snapshot
    end

    def assessment_date_param
      requested = params[:valuation_date]
      return if requested.nil? || requested == ""

      date = Date.iso8601(requested) if requested.is_a?(String) && requested.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      return date if date && date.year.positive? && date <= Date.current

      @invalid_assessment_date = true
      nil
    rescue Date::Error
      @invalid_assessment_date = true
      nil
    end
end
