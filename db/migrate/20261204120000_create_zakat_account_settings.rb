class CreateZakatAccountSettings < ActiveRecord::Migration[8.1]
  def change
    create_table :zakat_account_settings, id: :uuid do |t|
      t.references :user, type: :uuid, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :account, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.boolean :included, null: false, default: false
      t.string :category
      t.decimal :ownership_fraction
      t.timestamps

      t.index [ :user_id, :account_id ], unique: true
      t.check_constraint "ownership_fraction IS NULL OR ownership_fraction BETWEEN 0 AND 1",
                         name: "zakat_ownership_fraction_in_range"
      t.check_constraint "category IS NULL OR category ~ '[^[:space:]]'",
                         name: "zakat_category_not_blank"
    end
  end
end
