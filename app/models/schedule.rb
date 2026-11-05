# One agent's working day: a shift, with the breaks, lunches, meetings and time off planned inside it.
# A schedule belongs to the day its shift starts. A shift that ends earlier on the clock than it starts
# (10 PM to 6 AM) is an overnight shift and ends the next day; breaks inside it are plain clock times.
class Schedule < ApplicationRecord
  MINUTES_PER_DAY = 24 * 60

  # The times are wall-clock times in the organization's zone, so don't shift them by the request's zone.
  self.skip_time_zone_conversion_for_attributes = %i[shift_start shift_end]

  belongs_to :user
  # The layout checks below cover the blocks, so the blocks aren't validated a second time.
  has_many :blocks, -> { order(:start_time, :id) }, class_name: "ScheduleBlock", inverse_of: :schedule,
                                                     dependent: :destroy, autosave: true, validate: false

  validates :date, presence: true
  validates :date, uniqueness: { scope: :user_id }
  validate :layout_is_valid

  scope :between, ->(range) { where(date: range) }

  # Minutes since midnight on the clock, and the minutes that pass going forward from one clock time to another.
  def self.minutes(time) = time.hour * 60 + time.min
  def self.minutes_after(from, to) = (minutes(to) - minutes(from)) % MINUTES_PER_DAY

  # Everything wrong with a shift and its blocks, as sentences. Class-level so a shift can be checked once
  # before it is copied onto many agents and days. blocks are unsaved or saved ScheduleBlocks.
  def self.layout_problems(shift_start, shift_end, blocks)
    return [ "Enter when the shift starts and ends." ] if shift_start.blank? || shift_end.blank?
    return [ "The shift needs a start and an end that are different times." ] if minutes(shift_start) == minutes(shift_end)

    overnight = minutes(shift_end) < minutes(shift_start)
    length = minutes_after(shift_start, shift_end)
    problems = []
    placed = []   # [minutes into the shift it starts, minutes into the shift it ends, block]
    blocks.each do |block|
      if ScheduleBlock::CATEGORIES.exclude?(block.category)
        problems << "Pick a type for every row."
      elsif block.start_time.blank? || block.end_time.blank?
        problems << "#{block.label} needs a start and an end time."
      elsif minutes(block.end_time) == minutes(block.start_time) || (!overnight && minutes(block.end_time) < minutes(block.start_time))
        problems << "#{block.label} #{block.span_text} must end after it starts."
      else
        from = minutes_after(shift_start, block.start_time)
        to = from + minutes_after(block.start_time, block.end_time)
        to > length ? problems << "#{block.label} #{block.span_text} falls outside the shift." : placed << [ from, to, block ]
      end
    end
    placed.sort_by(&:first).each_cons(2) do |(_, a_end, a), (b_start, _, b)|
      problems << "#{a.label} #{a.span_text} overlaps #{b.label} #{b.span_text}." if b_start < a_end
    end
    problems.uniq
  end

  def overnight? = shift_start.present? && shift_end.present? && self.class.minutes(shift_end) < self.class.minutes(shift_start)

  # Blocks in the order they happen during the shift (an overnight shift's 1 AM lunch comes after its 11 PM break).
  def ordered_blocks
    live = blocks.reject(&:marked_for_destruction?)
    shift_start ? live.sort_by { |b| [ self.class.minutes_after(shift_start, b.start_time), b.id.to_i ] } : live
  end

  # "9:00 AM–5:30 PM", or "10:00 PM–6:00 AM +1" when it ends the next day.
  def shift_text = "#{ScheduleBlock.clock(shift_start)}–#{ScheduleBlock.clock(shift_end)}#{' +1' if overnight?}"

  private

  def layout_is_valid
    self.class.layout_problems(shift_start, shift_end, blocks.reject(&:marked_for_destruction?)).each { |problem| errors.add(:base, problem) }
  end
end
