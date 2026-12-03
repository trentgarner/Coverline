# Something worth noticing about an agent's day. Rows are written by Flags::Sync from Flags::Evaluator's findings.
class Flag < ApplicationRecord
  KINDS = %w[late_login early_logout long_break long_lunch unscheduled_logout out_of_adherence].freeze

  belongs_to :user
  belongs_to :status_event, optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :occurred_at, presence: true

  scope :between, ->(from, to) { where(occurred_at: from...to) }
end
