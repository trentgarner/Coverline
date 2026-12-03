# One agent missing one day. Automatic ones are made (and removed again) by the system; manual ones by a
# manager or admin, with an optional reason.
class Absence < ApplicationRecord
  SOURCES = %w[auto manual].freeze

  belongs_to :user
  belongs_to :created_by, class_name: "User", optional: true

  normalizes :reason, with: ->(reason) { reason.to_s.strip.presence }

  validates :date, presence: true, uniqueness: { scope: :user_id }
  validates :source, inclusion: { in: SOURCES }
  validates :reason, length: { maximum: 200 }

  scope :on, ->(date) { where(date: date) }

  def auto? = source == "auto"
  def manual? = source == "manual"
end
