module SchedulesHelper
  BLOCK_BADGES = { "break" => "text-bg-warning", "lunch" => "text-bg-info", "meeting" => "text-bg-secondary",
                   "pto" => "text-bg-success", "vto" => "text-bg-dark" }.freeze

  # "10:30am" for the small chips in the week grid.
  def short_clock(time) = time.strftime("%-I:%M%P")

  def block_badge_class(block) = BLOCK_BADGES.fetch(block.category, "text-bg-light")

  # "Break 10:30am", "PTO full day", "VTO 1:00pm–3:00pm"
  def block_chip_text(block)
    return "#{block.label} full day" if block.time_off? && block.full_day?
    return "#{block.label} #{short_clock(block.start_time)}–#{short_clock(block.end_time)}" if block.time_off?
    "#{block.label} #{short_clock(block.start_time)}"
  end

  # What the form fields start with: the saved day, or a blank one.
  def schedule_form_values(schedule)
    return { shift_start: nil, shift_end: nil, blocks: [] } unless schedule
    { shift_start: schedule.shift_start.strftime("%H:%M"), shift_end: schedule.shift_end.strftime("%H:%M"),
      blocks: schedule.ordered_blocks.map { |b| { category: b.category, start_time: b.start_time.strftime("%H:%M"),
                                          end_time: b.end_time.strftime("%H:%M"), full_day: b.time_off? && b.full_day? } } }
  end

  # The same, from what was submitted (so a failed save keeps what was typed).
  def submitted_form_values
    rows = params.permit(blocks: %i[category start_time end_time full_day]).fetch(:blocks, {}).values
    { shift_start: params[:shift_start], shift_end: params[:shift_end],
      blocks: rows.map { |b| { category: b[:category], start_time: b[:start_time], end_time: b[:end_time], full_day: b[:full_day] == "1" } } }
  end
end
