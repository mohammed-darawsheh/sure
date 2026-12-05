namespace :zakat do
  desc "Populate a development user's family with a JOD zakat example"
  task :demo, [ :email ] => :environment do |_, args|
    abort "Run this task in development." unless Rails.env.development?
    user = User.find_by!(email: args.fetch(:email))
    opening = Date.new(2025, 6, 26)
    due = Date.new(2026, 6, 16)
    user.with_lock do
      user.update!(preferences: user.preferences.merge("preview_features_enabled" => true))
      profile = Zakat::Profile.find_or_initialize_by(user: user)
      profile.update!(history_from: opening, currency: "JOD", confirmed_start: true, nisab_standard: "gold",
        metal_policy: "pure_content", debt_policy: "next_lunar_year")
      [ opening, due ].each do |date|
        Zakat::MetalQuote.find_or_initialize_by(user: user, metal: "gold", priced_on: date)
          .update!(currency: "JOD", source: "Demonstration quote", price_per_gram: 70)
      end

      examples = [
        [ "Checking", "Depository", 2000, "cash", { ineligible_cash: "100" } ],
        [ "Savings", "Depository", 4000, "cash", {} ],
        [ "Card", "CreditCard", 2000, "debt", {} ],
        [ "Jewellery", "OtherAsset", 4200, "metals", { metal: "gold", weight: "80", unit: "g", karat: "18" } ]
      ]
      accounts = examples.map do |name, type, amount, category, facts|
        title = "Zakat demo · #{name}"
        account = user.family.accounts.find_by(owner: user, name: title, accountable_type: type) ||
          Account.create_and_sync({ family: user.family, owner: user, name: title, accountable_type: type,
            balance: amount, currency: "JOD" }, opening_balance_date: opening, skip_initial_sync: true)
        Zakat::Position.find_or_initialize_by(user: user, account: account, effective_on: opening)
          .update!(category: category, ownership_fraction: 1, facts: facts)
        account
      end
      checking, savings = accounts
      salary = checking.entries.find_or_initialize_by(name: "Zakat demo salary", date: Date.new(2026, 6, 1))
      salary.update!(amount: -4000, currency: "JOD", entryable: salary.entryable || Transaction.new)
      outflow = savings.entries.find_or_initialize_by(name: "Zakat demo transfer out", date: due - 1)
      outflow.update!(amount: 4000, currency: "JOD", entryable: outflow.entryable || Transaction.new)
      inflow = checking.entries.find_or_initialize_by(name: "Zakat demo transfer in", date: due + 1)
      inflow.update!(amount: -4000, currency: "JOD", entryable: inflow.entryable || Transaction.new)
      Transfer.find_or_create_by!(outflow_transaction: outflow.entryable, inflow_transaction: inflow.entryable) { |row| row.status = "confirmed" }
      accounts.each(&:sync_later)
    end
    puts "After sync, open Zakat for #{due}. Demo accounts contribute JOD 10,000 cash + 4,200 gold − 100 interest − 2,000 debt."
    puts "Expected demo base JOD 12,100.000 and zakat JOD 302.500. Other included family accounts can change the total."
  end
end
