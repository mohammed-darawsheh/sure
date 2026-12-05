class ZakatController < ApplicationController
  TABS = %w[overview assets hawl monthly review payments].freeze
  GROUPS = %w[maturity account status source].freeze
  LOT_STATUSES = %w[completed pending waiting interrupted review].freeze

  before_action :require_preview_features!
  before_action :require_non_guest!, only: %i[update save_profile save_position save_quote save_assessment recalculate_assessment record_payment]
  before_action :require_zakat_schema!, only: %i[update save_profile save_position save_quote save_assessment recalculate_assessment record_payment]
  before_action :load_snapshot, only: %i[show payment]

  def show
    render_dashboard(status: @invalid_assessment_date ? :unprocessable_entity : :ok)
  end

  def payment
    @tab = "payments"
    @obligation_id = params[:obligation_id]
    @show_payment = true
    load_payment_assessments
    status = @invalid_assessment_date ? :unprocessable_entity : :ok

    if turbo_frame_request?
      render partial: "payment_dialog", status: status
    else
      render_dashboard(status: status)
    end
  end

  def update
    attributes = params.expect(zakat_account_setting: %i[account_id included category ownership_fraction])
    id = attributes.require(:account_id)
    saved = Current.user.with_lock do
      account = Current.user.accessible_accounts.find(id)
      @zakat_account_setting = Current.user.zakat_account_settings.find_or_initialize_by(account: account)
      settings = attributes.except(:account_id)
      settings[:category] = nil if settings[:category] == ""
      @zakat_account_setting.update(settings)
    end
    return redirect_to(zakat_path, status: :see_other) if saved

    render_configuration_errors(@zakat_account_setting)
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def save_profile
    attributes = params.expect(zakat_profile: %i[currency history_from confirmed_start debt_policy metal_policy])
    saved = Current.user.with_lock do
      @profile = Zakat::Profile.find_or_initialize_by(user: Current.user)
      @profile.update(attributes.merge(nisab_standard: "gold", debt_policy: attributes[:debt_policy].presence || "next_lunar_year", metal_policy: attributes[:metal_policy].presence || "pure_content"))
    end
    return configuration_saved if saved

    render_configuration_errors(@profile)
  end

  def save_position
    attributes = params.expect(zakat_position: [ :account_id, :effective_on, :category, :ownership_fraction, { facts: Zakat::Position::FACT_FIELDS } ])
    saved = Current.user.with_lock do
      account = Current.user.accessible_accounts.find(attributes.require(:account_id))
      @position = Zakat::Position.find_or_initialize_by(user: Current.user, account: account, effective_on: attributes[:effective_on].presence || account.balances.minimum(:date) || Date.current)
      @position.update(attributes.slice(:category, :ownership_fraction).merge(facts: attributes[:facts]&.to_h || {}))
    end
    return redirect_to(zakat_path(tab: "assets", asset: @position.account_id), notice: t("zakat.configuration.saved"), status: :see_other) if saved

    render_configuration_errors(@position, tab: "assets", asset: @position.account_id)
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def save_quote
    attributes = params.expect(zakat_metal_quote: %i[metal priced_on currency price_per_gram source])
    saved = Current.user.with_lock do
      @metal_quote = Zakat::MetalQuote.find_or_initialize_by(user: Current.user, metal: attributes[:metal], priced_on: attributes[:priced_on])
      @metal_quote.update(attributes)
    end
    return configuration_saved if saved

    render_configuration_errors(@metal_quote)
  end

  def save_assessment
    @assessment_date = assessment_date_param
    return head :unprocessable_entity if @invalid_assessment_date

    saved = Current.user.with_lock do
      result = Zakat::Assessment.new(Current.user, @assessment_date).call
      if result.record
        Zakat::AssessmentRecord.active.find_or_create_by!(user: Current.user, due_on: result.record.fetch(:due_on)) do |record|
          record.assign_attributes(result.record)
        end
      end
    end
    return redirect_to(zakat_path(tab: "payments", valuation_date: @assessment_date), notice: t("zakat.configuration.assessment_saved"), status: :see_other) if saved

    flash.now[:alert] = t("zakat.configuration.assessment_unavailable")
    load_snapshot
    render_dashboard(status: :unprocessable_entity)
  end

  def recalculate_assessment
    saved = Current.user.with_lock do
      record = Zakat::AssessmentRecord.authorized_for(Current.user).active.find(params[:obligation_id])
      result = Zakat::Assessment.new(Current.user, record.due_on).call
      displayed = result.snapshot.obligations.find { |row| row[:id] == record.id }
      next unless displayed&.fetch(:stale)

      attributes = result.snapshot.completed_years.find { |year| year[:due_on] == record.due_on }
      attributes ||= { period_started_on: record.period_started_on, due_on: record.due_on, currency: record.currency,
        amount: 0, rule_set_id: Zakat::HanafiRules::ID, breakdown: { account_ids: [], contributions: [] }, inputs_digest: "withdrawn" }
      record.replace_with!(attributes)
    end
    return head :unprocessable_entity unless saved

    redirect_to zakat_path(tab: "payments"), status: :see_other
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def record_payment
    attributes = params.expect(zakat_payment: %i[obligation_id request_id paid_on amount note])
    recorded = Current.user.with_lock do
      assessment = Zakat::AssessmentRecord.authorized_for(Current.user).active.find(attributes[:obligation_id])
      values = attributes.except(:obligation_id)
      @payment = Zakat::Payment.find_by(zakat_assessment_id: assessment.id, request_id: values[:request_id])
      @payment ||= Zakat::Payment.new(values.merge(assessment_record: assessment))
      @payment.persisted? || @payment.save
    end
    return redirect_to(zakat_path(tab: "payments"), notice: t("zakat.configuration.payment_saved"), status: :see_other) if recorded

    load_snapshot
    @tab = "payments"
    @show_payment = true
    @obligation_id = attributes[:obligation_id]
    load_payment_assessments
    render_dashboard(status: :unprocessable_entity)
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  private
    def require_zakat_schema!
      head :service_unavailable unless Zakat::Assessment.ready?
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
      load_configuration if Zakat::Assessment.ready?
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

    def load_payment_assessments
      return unless Zakat::Assessment.ready?

      @payment_assessments = Zakat::AssessmentRecord.authorized_for(Current.user).active.index_by(&:id)
    end

    def load_configuration
      @profile ||= Zakat::Profile.find_by(user: Current.user) || Zakat::Profile.new(currency: Current.family.primary_currency_code)
      quote_date = parse_quote_date(params[:price_date])
      @metal_quote ||= Zakat::MetalQuote.new(currency: @profile.currency, priced_on: quote_date || Date.current,
        metal: params[:metal].presence_in(%w[gold silver]) || "gold")
      @positions = Zakat::Position.accessible_to(Current.user).where(effective_on: ..Date.current)
        .order(:effective_on).index_by(&:account_id)
      @configurable_accounts = Current.user.accessible_accounts.includes(:accountable).index_by(&:id)
      @legacy_settings = Zakat::AccountSetting.accessible_to(Current.user).index_by(&:account_id)
    end

    def parse_quote_date(value)
      Date.iso8601(value) if value.is_a?(String)
    rescue Date::Error
      nil
    end

    def configuration_saved
      redirect_to zakat_path(panel: "settings"), notice: t("zakat.configuration.saved"), status: :see_other
    end

    def render_configuration_errors(record, tab: "overview", asset: nil)
      @snapshot = Zakat::Snapshot.new(currency: Current.family.primary_currency_code)
      @group_by = "maturity"
      @tab = tab
      @asset = asset
      @configuration_errors = record.errors.full_messages
      @show_configuration = true
      load_configuration
      render_dashboard(status: :unprocessable_entity)
    end

    def render_dashboard(status:)
      if lookup_context.exists?("show", [ "zakat" ], false, [], formats: [ :html ])
        render "zakat/show", formats: [ :html ], status: status
      else
        head(status == :ok ? :service_unavailable : status)
      end
    end
end
