require "test_helper"
require "rake"

class Zakat::DemoTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  test "the development example is idempotent and reconciles real entries to JOD 302.500" do
    user = users(:empty)
    user.family.update!(auto_sync_on_login: false)
    Rails.application.load_tasks unless Rake::Task.task_defined?("zakat:demo")
    task = Rake::Task["zakat:demo"]
    Rails.env.stubs(:development?).returns(true)
    2.times do
      task.reenable
      capture_io { task.invoke(user.email) }
      perform_enqueued_jobs(only: SyncJob)
    end

    assert_equal 4, user.accessible_accounts.where("name LIKE ?", "Zakat demo%").count
    snapshot = Zakat::Assessment.new(user, Date.new(2026, 6, 16)).call.snapshot
    assert_equal BigDecimal("302.500"), snapshot.zakat_due, snapshot.warnings.inspect
    assert_includes snapshot.warnings.pluck(:code), :transfer_in_transit
  end
end
