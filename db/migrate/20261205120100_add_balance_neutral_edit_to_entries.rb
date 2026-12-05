class AddBalanceNeutralEditToEntries < ActiveRecord::Migration[8.1]
  def change
    add_column :entries, :balance_neutral_edited_at, :datetime
    add_column :entries, :balance_neutral_previous_at, :datetime
  end
end
