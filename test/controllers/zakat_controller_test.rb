require "test_helper"

class ZakatControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
    sign_in @user
    ensure_tailwind_build
  end

  test "renders each tab without presenting missing results as zero" do
    %w[overview assets hawl review monthly payments].each do |tab|
      get zakat_path(tab: tab)

      assert_response :success
      assert_select "h1", text: "Zakat Lens"
      assert_select "nav[aria-label='Zakat sections'] a[aria-current='true']", count: 1
      assert_select "main", text: /Set the assessment dates and policies/
      assert_select "main", text: /\$0\.00/, count: 0
    end
  end

  test "protects the preview entry point and payment dialog" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => false))

    [ zakat_path, payment_zakat_path ].each do |path|
      get path
      assert_redirected_to root_path
    end
  end

  test "production uses the signed-in user's preview preference for navigation and access" do
    Rails.env.stubs(:local?).returns(false)

    get zakat_path
    assert_response :success
    assert_select "a[href=?]", zakat_path, text: /Zakat/
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    assert_equal "no-referrer", response.headers["Referrer-Policy"]

    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))
    get zakat_path
    assert_redirected_to root_path
    assert_no_difference("Zakat::Profile.count") do
      patch save_profile_zakat_path, params: { zakat_profile: { currency: "JOD" } }
      assert_redirected_to root_path
    end
  end

  test "renders the brief's supplied figures, explanations and mixed status filters" do
    Zakat::Snapshot.stubs(:for_viewer).returns(brief_snapshot)

    get zakat_path
    assert_response :success
    assert_select "[data-testid='zakat-outstanding']", text: "$500.00"
    assert_select "main", text: /\$17,000\.00/
    assert_select "main", text: /\$27,000\.00/
    assert_select "a[href*='asset=checking']", text: /Checking account/

    get zakat_path(tab: "assets", q: "checking", status: "pending", asset: "checking")
    assert_response :success
    assert_select "details#asset-checking[open]"
    assert_select "details#asset-savings", count: 0
    assert_select "main", text: /Partially included/
    assert_select "main", text: /\$200\.00/
    assert_select "main", text: /\$4,000\.00/

    get zakat_path(tab: "hawl", group: "account", lot_status: "pending")
    assert_response :success
    assert_select "h3", text: "Checking account"

    get zakat_path(tab: "review")
    assert_response :success
    assert_select "main", text: /Missing gold weight or purity/
    assert_select "button[disabled]", text: "Save response"

    get zakat_path(tab: "payments")
    assert_response :success
    assert_select "main", text: /\$500\.00/

    get payment_zakat_path, headers: { "Turbo-Frame" => "modal" }
    assert_response :success
    assert_select "turbo-frame#modal dialog"
    assert_select "button[disabled]", text: "Record payment"
  end

  test "separates confirmed zero, missing values and an estimate from obligations" do
    Zakat::Snapshot.stubs(:for_viewer).returns(
      Zakat::Snapshot.new(currency: "USD", status: :complete, zakat_due: 0),
      Zakat::Snapshot.new(currency: "USD", status: :incomplete, zakat_due: nil),
      Zakat::Snapshot.new(currency: "USD", status: :estimated, zakat_due: 75)
    )

    get zakat_path
    assert_select "[data-testid='zakat-outstanding']", text: "$0.00"

    get zakat_path
    assert_select "[data-testid='zakat-outstanding']", text: "Unavailable"

    get zakat_path
    assert_select "h2", text: "Estimated Zakat"
    assert_select "[data-testid='zakat-outstanding']", text: "$75.00"
  end

  test "only confirmed historical obligations and payments affect the outstanding amount" do
    snapshot = Zakat::Snapshot.new(
      currency: "USD", status: :incomplete,
      obligations: [
        { id: "confirmed", date: Date.new(2025, 12, 4), amount: 200, confirmed: true },
        { id: "unconfirmed", date: Date.current, amount: 999 },
        { id: "estimated", date: Date.current, amount: 777, confirmed: false }
      ],
      payments: [
        { id: "recorded", obligation_id: "confirmed", date: Date.current, amount: 50, status: "confirmed" },
        { id: "pending", obligation_id: "confirmed", date: Date.current, amount: 25, status: "pending_confirmation" },
        { id: "unrelated", obligation_id: "unconfirmed", date: Date.current, amount: 199, status: "confirmed" }
      ]
    )
    Zakat::Snapshot.stubs(:for_viewer).returns(snapshot)

    get zakat_path
    assert_response :success
    assert_select "[data-testid='zakat-outstanding']", text: "$150.00"
    assert_select "main", text: /No assets to review/, count: 0
    assert_select "#zakat-breakdown", text: /No breakdown is available yet/

    get zakat_path(tab: "payments")
    assert_select "details#zakat-obligation-confirmed"
    assert_select "details#zakat-obligation-unconfirmed", count: 0
    assert_select "details#zakat-obligation-estimated", count: 0
    assert_select "tr#zakat-payment-pending", text: /Pending confirmation/
    assert_select "tr#zakat-payment-unrelated", count: 0
  end

  test "shows confirmed obligations without treating missing payment history as zero" do
    snapshot = Zakat::Snapshot.new(
      currency: "USD", status: :incomplete,
      obligations: [ { id: "confirmed", amount: 250, confirmed: true } ]
    )
    Zakat::Snapshot.stubs(:for_viewer).returns(snapshot)

    get zakat_path
    assert_select "h2", text: "Identified Zakat"
    assert_select "[data-testid='zakat-outstanding']", text: "$250.00"
    assert_select "dl", text: /Amount paid\s*Unavailable/

    get zakat_path(tab: "payments")
    assert_select "main", text: /Payment history is unavailable/
    assert_select "dl", text: /Outstanding Zakat\s*Unavailable/
  end

  test "shows warnings and all available gold reference and methodology fields" do
    snapshot = Zakat::Snapshot.new(
      currency: "USD", status: :incomplete,
      methodology: { name: "Shafi'i", nisab_basis: "Gold", calendar: "Hijri" },
      nisab_groups: [
        { id: "cash", name: "Cash", status: "not_met", threshold: 8500,
          gold_price: 100, source: "Reference feed", priced_at: Date.new(2026, 12, 4) }
      ],
      warnings: [ { code: "missing_history" }, { code: "missing_fx_rate" }, { code: "missing_gold_price" } ]
    )
    Zakat::Snapshot.stubs(:for_viewer).returns(snapshot)

    get zakat_path
    assert_response :success
    assert_select "main", text: /Account history is incomplete/
    assert_select "main", text: /An exchange rate is unavailable/
    assert_select "main", text: /A gold price is unavailable/
    assert_select "main", text: /Shafi'i/
    assert_select "main", text: /Gold price per gram.*\$100\.00/m
    assert_select "dd", text: I18n.l(Date.new(2026, 12, 4), format: :long)
    assert_select "main", text: /Reference feed/
    assert_select "#zakat-nisab_group-cash", text: /Below threshold/
  end

  test "uses account access for the signed-in viewer within the same family" do
    member = users(:family_member)
    member.update!(preferences: member.preferences.merge("preview_features_enabled" => true))
    AccountShare.where(user: member).destroy_all
    assert member.family.accounts.exists?
    assert_empty member.accessible_accounts
    sign_in member

    get zakat_path
    assert_response :success
    assert_select "main", text: /No assets to review/
    assert_select "main", text: /Checking Account/, count: 0
  end

  test "rejects invalid or future dates without asking for a snapshot" do
    Zakat::Snapshot.expects(:for_viewer).never

    [ "2025-02-30", Date.tomorrow.iso8601, "0000-01-01" ].each do |date|
      get zakat_path(valuation_date: date)

      assert_response :unprocessable_entity
      assert_select "[role='alert']", text: /Enter a valid assessment date/
    end
  end

  test "historical requests never display an unsupported latest assessment" do
    requested_date = Date.current - 7
    Zakat::Snapshot.expects(:for_viewer).with(@user, assessment_date: requested_date).returns(
      Zakat::Snapshot.new(currency: "USD", status: :complete, zakat_due: 275)
    )

    get zakat_path(valuation_date: requested_date)

    assert_response :success
    assert_select "[data-testid='zakat-outstanding']", text: "Unavailable"
    assert_select "main", text: /Historical assessments are currently unavailable/
    assert_select "a[href=?]", zakat_path, text: "Latest assessment"
  end

  test "renders loading and synchronization as distinct states" do
    Zakat::Snapshot.stubs(:for_viewer).returns(
      Zakat::Snapshot.new(currency: "USD", status: :loading),
      Zakat::Snapshot.new(currency: "USD", status: :pending_sync)
    )

    get zakat_path
    assert_select "[role='status']", text: /Zakat information is loading/

    get zakat_path
    assert_select "[role='status']", text: /waiting for account synchronization/
    assert_select "[data-testid='zakat-outstanding']", text: "Unavailable"
  end

  private
    def brief_snapshot
      assets = [
        { id: "checking", name: "Checking account", type: "depository", icon: "landmark", value: 13000, eligible: 12000, included: 8000, pending: 4000, review: 1000, zakat: 200, statuses: %w[partial included pending review], group_id: "cash" },
        { id: "savings", name: "Savings account", type: "depository", icon: "piggy-bank", value: 5000, eligible: 5000, included: 2000, pending: 3000, zakat: 50, statuses: %w[partial included pending], group_id: "cash" },
        { id: "trade", name: "Property held for trade", type: "property", icon: "building-2", value: 10000, eligible: 10000, included: 10000, zakat: 250, statuses: %w[included] },
        { id: "residence", name: "Personal residence", type: "property", icon: "house", value: 150000, excluded: 150000, zakat: 0, statuses: %w[excluded] },
        { id: "vehicle", name: "Personal vehicle", type: "vehicle", icon: "car", value: 18000, excluded: 18000, zakat: 0, statuses: %w[excluded] },
        { id: "gold", name: "Gold holdings", type: "precious_metals", icon: "coins", value: 4000, review: 4000, zakat: nil, statuses: %w[review] }
      ].map { |asset| { eligible: 0, included: 0, pending: 0, review: 0, excluded: 0, waiting: 0 }.merge(asset) }

      Zakat::Snapshot.new(
        currency: "USD", status: :incomplete, assets: assets, payments: [],
        nisab_groups: [ { id: "cash", name: "Cash and bank accounts", status: "met", balance: 17000, threshold: 8500, gold_price: 100, gold_weight: 85 } ],
        lots: [
          { asset_id: "checking", source: "existing_balance", original: 8000, remaining: 8000, status: "completed", identified: 200 },
          { asset_id: "savings", source: "existing_balance", original: 2000, remaining: 2000, status: "completed", identified: 50 },
          { asset_id: "checking", source: "unknown", original: 4000, remaining: 4000, status: "pending", potential: 100 },
          { asset_id: "savings", source: "unknown", original: 3000, remaining: 3000, status: "pending", potential: 75 }
        ],
        reviews: [ { id: "gold", asset_id: "gold", title: "Missing gold weight or purity", explanation: "Provide gold weight and purity.", amount: 4000, fields: [ { name: :weight, label: "Weight in grams" } ] } ],
        obligations: [
          { id: "identified", amount: 500, confirmed: true, contributions: [
            { asset_id: "checking", included: 8000, zakat: 200 },
            { asset_id: "savings", included: 2000, zakat: 50 },
            { asset_id: "trade", included: 10000, zakat: 250 }
          ] }
        ]
      )
    end
end
