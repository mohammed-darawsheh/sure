require "test_helper"
require "action_view/testing/resolvers"

class ZakatBackendControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_member)
    @account = accounts(:depository)
    [@user, users(:empty)].each do |user|
      user.update!(preferences: user.preferences.merge("preview_features_enabled" => true))
    end
    @original_paths = ZakatController.view_paths
    ZakatController.prepend_view_path ActionView::FixtureResolver.new(
      "zakat/show.html.erb" => "<%= @snapshot.assets.size %>",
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
    get zakat_path
    assert_response :success
    assert_equal @user.accessible_accounts.ids.sort, assigns_for_view.fetch("configurable_accounts").keys.sort
    assert_empty assigns_for_view.fetch("positions")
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
    assert_not_includes assigns_for_view.fetch("configurable_accounts").keys, @account.id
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

  private
    def assigns_for_view
      @controller.view_assigns
    end

    def update_setting(**overrides)
      attributes = { account_id: @account.id, included: true, category: "cash" }.merge(overrides)
      patch zakat_path, params: { zakat_account_setting: attributes }
    end
end
