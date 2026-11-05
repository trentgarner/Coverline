class CreateSchedules < ActiveRecord::Migration[8.1]
  def change
    # One working day for one agent. shift_start / shift_end are wall-clock times in the
    # organization's time zone (same-day shifts only: the shift must end after it starts).
    create_table :schedules do |t|
      t.references :user, null: false, foreign_key: true
      t.date :date, null: false
      t.time :shift_start, null: false
      t.time :shift_end, null: false
      t.timestamps
    end
    add_index :schedules, [ :user_id, :date ], unique: true
    add_index :schedules, :date
    add_check_constraint :schedules, "shift_end > shift_start", name: "schedules_shift_ends_after_start"
  end
end
