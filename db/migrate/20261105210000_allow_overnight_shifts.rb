class AllowOvernightShifts < ActiveRecord::Migration[8.1]
  def change
    # A shift (or a block inside one) may now run past midnight, so an end time earlier than the start
    # time means "the next day". The only thing the database insists on is a non-zero length.
    remove_check_constraint :schedules, "shift_end > shift_start", name: "schedules_shift_ends_after_start"
    add_check_constraint :schedules, "shift_end <> shift_start", name: "schedules_shift_has_length"
    remove_check_constraint :schedule_blocks, "end_time > start_time", name: "schedule_blocks_end_after_start"
    add_check_constraint :schedule_blocks, "end_time <> start_time", name: "schedule_blocks_have_length"
  end
end
