# One agent's working day: a shift, with the breaks, lunches, meetings and time off planned inside it.
class Schedule < ApplicationRecord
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

  # Everything wrong with a shift and its blocks, as sentences. Class-level so a shift can be checked once
  # before it is copied onto many agents and days. blocks are unsaved or saved ScheduleBlocks.
  def self.layout_problems(shift_start, shift_end, blocks)
    return [ "Enter when the shift starts and ends." ] if shift_start.blank? || shift_end.blank?
    return [ "The shift must end after it starts." ] if shift_end <= shift_start

    problems = []
    usable = []
    blocks.each do |block|
      if ScheduleBlock::CATEGORIES.exclude?(block.category)
        problems << "Pick a type for every row."
      elsif block.start_time.blank? || block.end_time.blank?
        problems << "#{block.label} needs a start and an end time."
      elsif block.end_time <= block.start_time
        problems << "#{block.label} #{block.span_text} must end after it starts."
      elsif block.start_time < shift_start || block.end_time > shift_end
        problems << "#{block.label} #{block.span_text} falls outside the shift."
      else
        usable << block
      end
    end
    usable.sort_by(&:start_time).each_cons(2) do |a, b|
      problems << "#{a.label} #{a.span_text} overlaps #{b.label} #{b.span_text}." if b.start_time < a.end_time
    end
    problems.uniq
  end

  def shift_text = "#{ScheduleBlock.clock(shift_start)}–#{ScheduleBlock.clock(shift_end)}"

  private

  def layout_is_valid
    self.class.layout_problems(shift_start, shift_end, blocks.reject(&:marked_for_destruction?)).each { |problem| errors.add(:base, problem) }
  end
end
