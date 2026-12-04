class ZakatController < ApplicationController
  before_action :require_non_guest!, only: :update

  def show
    load_accounts
    calculate
    render_dashboard
  end

  def update
    attributes = params.expect(zakat_account_setting: [ :account_id, :included, :category, :ownership_fraction ])
    id = attributes.require(:account_id)
    attributes = attributes.except(:account_id)
    attributes[:category] = nil if attributes[:category] == ""

    # Serialize first-time saves for this user before looking up the setting.
    saved = Current.user.with_lock do
      account = Current.user.accessible_accounts.find(id)
      @zakat_account_setting = Current.user.zakat_account_settings.find_or_initialize_by(account: account)
      @zakat_account_setting.update(attributes)
    end

    if saved
      redirect_to zakat_path, status: :see_other
    else
      load_accounts
      render_dashboard(status: :unprocessable_entity)
    end
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  private
    def load_accounts
      settings = Zakat::AccountSetting.accessible_to(Current.user).index_by(&:account_id)
      @zakat_accounts = Current.user.accessible_accounts.order(:name, :id).pluck(:id, :name).map do |id, name|
        setting = settings[id]
        { account_id: id, name: name, included: setting&.included? || false,
          category: setting&.category, ownership_fraction: setting&.ownership_fraction&.to_s("F") }
      end
    end

    def calculate
      engine = calculator
      unless engine
        @zakat_unavailable_reason = :calculator_unavailable
        return
      end

      context = assessment_context
      unless context
        @zakat_unavailable_reason = :assessment_context_unavailable
        return
      end

      input = Zakat::FinancialData.call(**context, user: Current.user)
      @zakat_result = engine.call(input)
    rescue Zakat::FinancialData::Unavailable => error
      @zakat_unavailable_reason = error.reason
    end

    def calculator
      Zakat::Calculator if defined?(Zakat::Calculator)
    end

    def assessment_context
      # The approved rule supplies the assessment dates, currency and rule-set ID.
      Rails.configuration.x.zakat.assessment_context&.call(Current.user)
    end

    def render_dashboard(status: :ok)
      if lookup_context.exists?("show", [ "zakat" ], false, [], formats: [ :html ])
        render "zakat/show", formats: [ :html ], status: status
      else
        head(status == :ok ? :service_unavailable : status)
      end
    end
end
