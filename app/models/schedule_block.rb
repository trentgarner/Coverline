# A planned stretch inside a shift. PTO and VTO are time off: a full day off is a block spanning the shift.
class ScheduleBlock < ApplicationRecord
  self.skip_time_zone_conversion_for_attributes = %i[start_time end_time]

  CATEGORIES = %w[break lunch meeting pto vto].freeze
  TIME_OFF = %w[pto vto].freeze
  LABELS = { "break" => "Break", "lunch" => "Lunch", "meeting" => "Meeting", "pto" => "PTO", "vto" => "VTO" }.freeze

  belongs_to :schedule, inverse_of: :blocks

  validates :category, inclusion: { in: CATEGORIES }
  validates :start_time, :end_time, presence: true

  def self.clock(time) = time&.strftime("%-I:%M %p")

  def label = LABELS.fetch(category.to_s, category.to_s.humanize.presence || "Block")
  def time_off? = TIME_OFF.include?(category)
  def span_text = "#{self.class.clock(start_time)}–#{self.class.clock(end_time)}"
  # Minutes long; a block can cross midnight inside an overnight shift.
  def minutes = Schedule.minutes_after(start_time, end_time)

  def full_day? = schedule.present? && start_time == schedule.shift_start && end_time == schedule.shift_end
end
