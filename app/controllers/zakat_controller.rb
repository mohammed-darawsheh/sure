class ZakatController < ApplicationController
  TABS = %w[overview assets hawl review payments].freeze
  GROUPS = %w[maturity account status source].freeze
  LOT_STATUSES = %w[completed pending waiting interrupted review].freeze

  before_action :require_local_preview!, :require_preview_features!, :load_snapshot

  def show
  end

  def payment
    @tab = "payments"
    @obligation_id = params[:obligation_id]
    @show_payment = true

    if turbo_frame_request?
      render partial: "payment_dialog"
    else
      render :show
    end
  end

  private
    def require_local_preview!
      head :not_found unless Zakat::Snapshot.available?
    end

    def load_snapshot
      @snapshot = Zakat::Snapshot.for_family(Current.family)
      @tab = params[:tab].presence_in(TABS) || "overview"
      @asset = params[:asset].presence
      @query = params[:q].to_s.first(100)
      @asset_type = params[:type].presence_in(@snapshot.assets.pluck(:type).uniq)
      @asset_status = params[:status].presence_in(@snapshot.assets.flat_map { |asset| asset[:statuses] }.uniq)
      @lot_status = params[:lot_status].presence_in(LOT_STATUSES)
      @group_by = params[:group].presence_in(GROUPS) || "maturity"
    end
end
