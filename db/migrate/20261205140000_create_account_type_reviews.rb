class CreateAccountTypeReviews < ActiveRecord::Migration[8.1]
  def change
    create_table :account_type_reviews, id: :uuid do |t|
      t.references :account, type: :uuid, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.references :actor, type: :uuid, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :fingerprint, null: false
      t.string :state, null: false
      t.string :decision
      t.string :target
      t.string :reason
      t.string :question
      t.uuid :request_id
      t.datetime :confirmed_at
      t.date :effective_on
      t.timestamps
    end
  end
end
