class ZakatController < ApplicationController
  TABS = %w[overview assets hawl review monthly payments].freeze
  GROUPS = %w[maturity account status source].freeze
  LOT_STATUSES = %w[completed pending waiting interrupted review].freeze

  before_action :require_preview_features!
  before_action :protect_financial_response
  before_action :require_non_guest!, only: %i[update save_profile save_position save_quote save_assessment record_payment]
  before_action :require_zakat_schema!, only: %i[update save_profile save_position save_quote save_assessment record_payment]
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
    attributes = params.expect(zakat_profile: %i[currency nisab_standard history_from confirmed_start debt_policy metal_policy])
    attributes[:currency] = "JOD" if attributes[:nisab_standard] == "palestinian"
    saved = Current.user.with_lock do
      @profile = Zakat::Profile.find_or_initialize_by(user: Current.user)
      @profile.update(attributes.merge(debt_policy: attributes[:debt_policy].presence, metal_policy: attributes[:metal_policy].presence))
    end
    return configuration_saved if saved

    render_configuration_errors(@profile)
  end

  def save_position
    @assessment_date = assessment_date_param
    return head :unprocessable_entity if @invalid_assessment_date

    attributes = params.expect(zakat_position: [ :account_id, :effective_on, :category, :ownership_fraction, { facts: Zakat::Position::FACT_FIELDS } ])
    saved = Current.user.with_lock do
      account = Current.user.accessible_accounts.find(attributes.require(:account_id))
      @position = Zakat::Position.find_or_initialize_by(user: Current.user, account: account, effective_on: attributes[:effective_on])
      @position.update(attributes.slice(:category, :ownership_fraction).merge(facts: attributes[:facts]&.to_h || {}))
    end
    if saved
      return redirect_to(zakat_path(tab: "assets", asset: @position.account_id, valuation_date: @assessment_date),
        notice: t("zakat.configuration.saved"), status: :see_other)
    end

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
      next :changed if result.snapshot.history_requires_review?

      if result.record
        record = Zakat::AssessmentRecord.find_or_initialize_by(user: Current.user, due_on: result.record.fetch(:due_on))
        if record.new_record?
          record.update!(result.record)
        elsif !Zakat::AssessmentRecord.authorized_for(Current.user, through: record.due_on).include?(record)
          :inaccessible
        elsif record.matches_calculation?(result.record)
          true
        else
          :changed
        end
      end
    end
    return head :not_found if saved == :inaccessible
    if saved == :changed
      flash.now[:alert] = t("zakat.configuration.assessment_changed")
      load_snapshot
      return render_dashboard(status: :conflict)
    end

    return redirect_to(zakat_path(tab: "payments", valuation_date: @assessment_date), notice: t("zakat.configuration.assessment_saved"), status: :see_other) if saved

    flash.now[:alert] = t("zakat.configuration.assessment_unavailable")
    load_snapshot
    render_dashboard(status: :unprocessable_entity)
  end

  def record_payment
    attributes = params.expect(zakat_payment: %i[obligation_id request_id paid_on amount note])
    assessment = Zakat::AssessmentRecord.authorized_for(Current.user).find { |record| record.id == attributes[:obligation_id] }
    return head :not_found unless assessment

    recorded = assessment.with_lock do
      values = attributes.except(:obligation_id)
      @payment = Zakat::Payment.find_by(zakat_assessment_id: assessment.id, request_id: values[:request_id])
      @payment ||= Zakat::Payment.new(values.merge(assessment_record: assessment))
      @payment.persisted? || @payment.save
    end
    return redirect_to(zakat_path(tab: "payments"), notice: t("zakat.configuration.payment_saved"), status: :see_other) if recorded

    load_snapshot
    @tab = "payments"
    @show_payment = true
    @obligation_id = assessment.id
    load_payment_assessments
    render_dashboard(status: :unprocessable_entity)
  end

  private
    def protect_financial_response
      no_store
      response.set_header("Referrer-Policy", "no-referrer")
    end

    def require_zakat_schema!
      head :service_unavailable unless Zakat::Assessment.ready?
    end

    def load_snapshot
      @assessment_date = assessment_date_param
      @tab = params[:tab].presence_in(TABS) || "overview"
      @snapshot = snapshot_for_assessment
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

      options = { assessment_date: @assessment_date }
      options[:monthly] = true if @tab == "monthly"
      snapshot = Zakat::Snapshot.for_viewer(Current.user, **options)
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

      @payment_assessments = Zakat::AssessmentRecord.authorized_for(Current.user).index_by(&:id)
    end

    def load_configuration
      @profile ||= Zakat::Profile.find_by(user: Current.user) || Zakat::Profile.new(currency: Current.family.primary_currency_code)
      @metal_quote ||= Zakat::MetalQuote.new(currency: @profile.currency, priced_on: Date.current)
      @positions = Zakat::Position.accessible_to(Current.user).where(effective_on: ..(@assessment_date || Date.current))
        .order(:effective_on).index_by(&:account_id)
      @configurable_accounts = Current.user.accessible_accounts.includes(:accountable, :account_type_review, :account_shares).index_by(&:id)
      @type_review_accounts = @configurable_accounts.values.select do |account|
        !@positions[account.id]&.metal_details_confirmed? && AccountTypeReview.pending_for?(account, Current.user)
      end
      @legacy_settings = Zakat::AccountSetting.accessible_to(Current.user).index_by(&:account_id)
    end

    def configuration_saved
      redirect_to zakat_path(panel: "settings"), notice: t("zakat.configuration.saved"), status: :see_other
    end

    def render_configuration_errors(record, tab: "overview", asset: nil)
      @tab = tab
      @snapshot = asset ? snapshot_for_assessment : Zakat::Snapshot.new(currency: Current.family.primary_currency_code)
      @group_by = "maturity"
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
