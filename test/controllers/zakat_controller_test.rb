require "test_helper"
require "action_view/testing/resolvers"

class ZakatControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_member)
    @account = accounts(:depository)
    @original_paths = ZakatController.view_paths
    ZakatController.prepend_view_path ActionView::FixtureResolver.new(
      "zakat/show.html.erb" => "<%= @zakat_accounts.size %>",
      "layouts/zakat.html.erb" => "<%= yield %>"
    )
  end

  teardown do
    ZakatController.view_paths = @original_paths
  end

  test "both routes require a signed-in session" do
    get zakat_path
    assert_response :redirect
    assert_no_difference("Zakat::AccountSetting.count") do
      update_setting
      assert_response :redirect
    end
  end

  test "dashboard lists only accessible accounts with personal settings" do
    users(:family_admin).zakat_account_settings.create!(account: @account, included: true, category: "cash", ownership_fraction: 1)
    sign_in @user
    ZakatController.any_instance.stubs(:calculator).returns(nil)
    get zakat_path
    assert_response :success
    rows = assigns_for_view.fetch("zakat_accounts")
    assert_equal @user.accessible_accounts.ids.sort, rows.pluck(:account_id).sort
    assert_includes rows, { account_id: @account.id, name: @account.name, included: false, category: nil, ownership_fraction: nil }
    assert_equal :calculator_unavailable, assigns_for_view["zakat_unavailable_reason"]
    assert_nil assigns_for_view["zakat_result"]
  end

  test "creates and edits the current user's setting without altering the owner's setting" do
    owner_setting = users(:family_admin).zakat_account_settings.create!(account: @account)
    sign_in @user
    assert_difference("Zakat::AccountSetting.count", 1) do
      update_setting(user_id: owner_setting.user_id, family_id: users(:empty).family_id, ownership_fraction: "0")
    end
    assert_response :see_other
    assert_redirected_to zakat_path
    personal = @user.zakat_account_settings.find_by!(account: @account)
    assert_equal BigDecimal("0"), personal.ownership_fraction
    assert_not owner_setting.reload.included?
    assert_no_difference("Zakat::AccountSetting.count") { update_setting(ownership_fraction: "") }
    assert_response :see_other
    assert_nil personal.reload.ownership_fraction
  end

  test "validation errors render the dashboard without saving or calculating" do
    sign_in @user
    Zakat::FinancialData.expects(:call).never
    [ { ownership_fraction: "oops" }, { category: "other" } ].each do |invalid|
      assert_no_difference("Zakat::AccountSetting.count") { update_setting(**invalid) }
      assert_response :unprocessable_entity
      assert assigns_for_view.fetch("zakat_account_setting").errors[invalid.keys.sole].present?
      assert_nil assigns_for_view["zakat_result"]
    end
  end

  test "private nonexistent and revoked accounts have the same empty not-found response" do
    sign_in @user
    update_setting
    assert_response :see_other
    account_shares(:depository_shared_with_member).destroy!
    [ accounts(:investment).id, SecureRandom.uuid, @account.id ].each do |id|
      update_setting(account_id: id, included: false)
      assert_response :not_found
      assert_empty response.body
    end
    assert @user.zakat_account_settings.find_by!(account: @account).included?
    get zakat_path
    assert_not_includes assigns_for_view.fetch("zakat_accounts").pluck(:account_id), @account.id
  end

  test "a different family cannot create a setting for the account" do
    outsider = users(:empty)
    sign_in outsider
    assert_no_difference("Zakat::AccountSetting.count") { update_setting }
    assert_response :not_found
    assert_empty response.body
  end

  test "missing dashboard template returns 503 for show and preserves validation status" do
    ZakatController.view_paths = []
    sign_in @user
    get zakat_path
    assert_response :service_unavailable
    update_setting(ownership_fraction: "invalid")
    assert_response :unprocessable_entity
  end

  test "missing assessment context prevents calculation" do
    sign_in @user
    ZakatController.any_instance.stubs(:calculator).returns(mock("unused calculator"))
    ZakatController.any_instance.stubs(:assessment_context).returns(nil)
    Zakat::FinancialData.expects(:call).never
    get zakat_path
    assert_response :success
    assert_equal :assessment_context_unavailable, assigns_for_view["zakat_unavailable_reason"]
    assert_nil assigns_for_view["zakat_result"]
  end

  test "passes provider input and calculator result through for every supported result status" do
    sign_in @user
    engine = configure_engine
    input = { **context, accounts: [], data_issues: [] }
    %w[complete incomplete estimated].each do |status|
      result = { status: status, zakat_due: status == "incomplete" ? nil : "1.25" }
      Zakat::FinancialData.expects(:call).with(**context, user: @user).returns(input)
      engine.expects(:call).with(input).returns(result)
      get zakat_path
      assert_response :success
      assert_equal result, assigns_for_view["zakat_result"]
    end
  end

  test "pending failed and unreliable financial data leave the result unavailable" do
    sign_in @user
    engine = configure_engine
    engine.expects(:call).never
    %i[pending_sync unverified_sync unverified_source unsupported_account].each do |reason|
      Zakat::FinancialData.expects(:call).raises(Zakat::FinancialData::Unavailable.new(reason))
      get zakat_path
      assert_response :success
      assert_equal reason, assigns_for_view["zakat_unavailable_reason"]
      assert_nil assigns_for_view["zakat_result"]
    end
  end

  test "the redirected request reads saved settings through the real financial provider" do
    @user.family.update!(auto_sync_on_login: false)
    sign_in @user
    engine = configure_engine
    %w[0.25 0.75].each do |ownership|
      update_setting(ownership_fraction: ownership)
      assert_response :see_other
      engine.expects(:call).with { |input|
        account = input.fetch(:accounts).sole
        account[:account_id] == @account.id && account[:ownership_fraction] == ownership
      }.returns({ status: "incomplete", zakat_due: nil })
      follow_redirect!
      assert_response :success
    end
  end

  private
    def assigns_for_view
      @controller.view_assigns
    end

    def update_setting(**overrides)
      attributes = { account_id: @account.id, included: true, category: "cash" }.merge(overrides)
      patch zakat_path, params: { zakat_account_setting: attributes }
    end

    def context
      { valuation_date: "2020-01-02", history_from: "2020-01-01", currency: "USD", rule_set_id: "test_cash" }
    end

    def configure_engine
      engine = mock("calculator")
      ZakatController.any_instance.stubs(:calculator).returns(engine)
      ZakatController.any_instance.stubs(:assessment_context).returns(context)
      engine
    end
end
