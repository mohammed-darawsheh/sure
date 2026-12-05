class AccountTypeReviewsController < ApplicationController
  include AiFeatureGuard

  before_action :no_store, :require_preview_features!
  before_action :set_account
  requires_ai :suggest_account_type, only: :suggest

  def show
    render_review
  end

  def suggest
    @review = persisted_review
    @description = params[:review_description].to_s.first(300)
    @review.request_suggestion!(actor: Current.user, expected: params[:fingerprint], locale: I18n.locale, description: @description)
    render_review
  end

  def update
    @review = AccountTypeReview.confirm(account: @account, actor: Current.user, expected: params[:fingerprint],
      choice: params[:choice], confirmation_id: params[:confirmation_id])
    redirect_to account_path(@account), notice: t("account_type_reviews.messages.#{@review.state}"), status: :see_other
  end

  rescue_from AccountTypeReview::Forbidden do
    head :forbidden
  end

  rescue_from AccountTypeReview::Stale do
    @review = @account.reload.account_type_review
    @error = t("account_type_reviews.messages.stale")
    render_review(status: :conflict)
  end

  rescue_from AccountTypeReview::Unsupported, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotDestroyed do
    @error = t("account_type_reviews.messages.unsupported")
    render_review(status: :unprocessable_entity)
  end

  private
    def set_account
      @account = Current.user.accessible_accounts.find(params[:account_id])
      raise AccountTypeReview::Forbidden unless AccountTypeReview.manageable?(@account, Current.user)
    end

    def persisted_review
      @account.with_lock do
        raise AccountTypeReview::Forbidden unless AccountTypeReview.manageable?(@account, Current.user)
        @account.account_type_review || @account.create_account_type_review!(
          actor: Current.user, state: "pending", fingerprint: AccountTypeReview.fingerprint(@account))
      end
    end

    def render_review(status: :ok)
      @review ||= @account.account_type_review
      @fingerprint = AccountTypeReview.fingerprint(@account)
      @targets = AccountTypeReview.targets(@account).keys
      @confirmation_id = SecureRandom.uuid
      render :show, status: status
    end
end
