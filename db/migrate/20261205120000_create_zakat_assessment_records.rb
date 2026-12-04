class CreateZakatAssessmentRecords < ActiveRecord::Migration[8.1]
  def change
    create_table :zakat_profiles, id: :uuid do |t|
      t.references :user, type: :uuid, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :currency, null: false
      t.string :nisab_standard, null: false
      t.string :debt_policy
      t.string :metal_policy
      t.date :history_from, null: false
      t.boolean :confirmed_start, default: false, null: false
      t.timestamps
    end

    create_table :zakat_positions, id: :uuid do |t|
      t.references :user, type: :uuid, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :account, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.date :effective_on, null: false
      t.string :category, null: false
      t.decimal :ownership_fraction
      t.jsonb :facts, default: {}, null: false
      t.timestamps

      t.index %i[user_id account_id effective_on], unique: true, name: "index_zakat_positions_by_user_account_date"
      t.check_constraint "ownership_fraction IS NULL OR ownership_fraction BETWEEN 0 AND 1",
                         name: "zakat_position_ownership_in_range"
    end

    create_table :zakat_metal_quotes, id: :uuid do |t|
      t.references :user, type: :uuid, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :metal, null: false
      t.string :currency, null: false
      t.date :priced_on, null: false
      t.decimal :price_per_gram, null: false
      t.string :source, null: false
      t.timestamps

      t.index %i[user_id metal priced_on], unique: true
      t.check_constraint "price_per_gram > 0", name: "zakat_metal_quote_positive"
    end

    create_table :zakat_assessments, id: :uuid do |t|
      t.references :user, type: :uuid, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.date :period_started_on, null: false
      t.date :due_on, null: false
      t.string :rule_set_id, null: false
      t.string :currency, null: false
      t.decimal :amount, null: false
      t.jsonb :breakdown, default: {}, null: false
      t.timestamps

      t.index %i[user_id due_on], unique: true
      t.check_constraint "amount > 0", name: "zakat_assessment_amount_positive"
    end

    create_table :zakat_payments, id: :uuid do |t|
      t.references :zakat_assessment, type: :uuid, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.uuid :request_id, null: false
      t.date :paid_on, null: false
      t.decimal :amount, null: false
      t.string :note, limit: 140
      t.timestamps

      t.index %i[zakat_assessment_id request_id], unique: true
      t.check_constraint "amount > 0", name: "zakat_payment_amount_positive"
    end
  end
end
