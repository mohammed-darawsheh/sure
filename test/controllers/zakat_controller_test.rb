require "test_helper"

class ZakatControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
    sign_in @user
    ensure_tailwind_build
  end

  test "renders each tab without presenting missing results as zero" do
    %w[overview assets hawl review payments].each do |tab|
      get zakat_path(tab: tab)

      assert_response :success
      assert_select "h1", text: "Zakat Lens"
      assert_select "nav[aria-label='Zakat sections'] a[aria-current='true']", count: 1
      assert_select "main", text: /Zakat data will appear here/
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

  test "renders the brief's supplied figures, explanations and mixed status filters" do
    Zakat::Snapshot.stubs(:for_family).returns(brief_snapshot)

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
        currency: "USD", status: :incomplete, assets: assets,
        nisab_groups: [ { id: "cash", name: "Cash and bank accounts", status: "met", balance: 17000, threshold: 8500, gold_price: 100, gold_weight: 85 } ],
        lots: [
          { asset_id: "checking", source: "existing_balance", original: 8000, remaining: 8000, status: "completed", identified: 200 },
          { asset_id: "savings", source: "existing_balance", original: 2000, remaining: 2000, status: "completed", identified: 50 },
          { asset_id: "checking", source: "unknown", original: 4000, remaining: 4000, status: "pending", potential: 100 },
          { asset_id: "savings", source: "unknown", original: 3000, remaining: 3000, status: "pending", potential: 75 }
        ],
        reviews: [ { id: "gold", asset_id: "gold", title: "Missing gold weight or purity", explanation: "Provide gold weight and purity.", amount: 4000, fields: [ { name: :weight, label: "Weight in grams" } ] } ],
        obligations: [
          { id: "identified", amount: 500, contributions: [
            { asset_id: "checking", included: 8000, zakat: 200 },
            { asset_id: "savings", included: 2000, zakat: 50 },
            { asset_id: "trade", included: 10000, zakat: 250 }
          ] }
        ]
      )
    end
end
