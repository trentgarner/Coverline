class CreateScheduleBlocks < ActiveRecord::Migration[8.1]
  def change
    # A planned break, lunch, meeting, or PTO / VTO inside a shift. A full day off is a block
    # that spans the whole shift.
    create_table :schedule_blocks do |t|
      t.references :schedule, null: false, foreign_key: { on_delete: :cascade }
      t.string :category, null: false
      t.time :start_time, null: false
      t.time :end_time, null: false
      t.timestamps
    end
    add_check_constraint :schedule_blocks, "end_time > start_time", name: "schedule_blocks_end_after_start"
  end
end
