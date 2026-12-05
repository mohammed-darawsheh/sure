class VersionZakatAssessments < ActiveRecord::Migration[8.1]
  def change
    add_column :zakat_assessments, :inputs_digest, :string
    add_column :zakat_assessments, :superseded_at, :datetime
    add_reference :zakat_assessments, :superseded_by, type: :uuid, foreign_key: { to_table: :zakat_assessments, on_delete: :nullify }
    remove_index :zakat_assessments, %i[user_id due_on], unique: true
    add_index :zakat_assessments, %i[user_id due_on], unique: true, where: "superseded_at IS NULL", name: "index_active_zakat_assessments"
    remove_check_constraint :zakat_assessments, "amount > 0", name: "zakat_assessment_amount_positive"
    add_check_constraint :zakat_assessments, "amount >= 0", name: "zakat_assessment_nonnegative"
    reversible do |dir|
      dir.up do
        execute "UPDATE zakat_profiles SET nisab_standard = 'gold' WHERE nisab_standard <> 'gold'"
        execute "UPDATE zakat_profiles SET debt_policy = 'next_lunar_year' WHERE debt_policy = 'currently_due'"
      end
    end
  end
end
