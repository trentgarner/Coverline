class CreateAbsencesAndFlags < ActiveRecord::Migration[8.1]
  def change
    # One absence per agent per day. auto = nobody logged in by the absence threshold (removed again if they
    # do log in, when it becomes a late login); manual = a manager or admin marked it, with an optional reason.
    create_table :absences do |t|
      t.references :user, null: false, foreign_key: true
      t.date :date, null: false
      t.string :source, null: false
      t.string :reason
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
    end
    add_index :absences, [ :user_id, :date ], unique: true
    add_index :absences, :date

    # Things that happened on the floor, kept so a later infraction tracker can build on them. The board itself
    # works from the same calculation, so these are a record, not a second source of truth.
    create_table :flags do |t|
      t.references :user, null: false, foreign_key: true
      t.string :kind, null: false
      t.datetime :occurred_at, null: false
      t.integer :minutes
      t.references :status_event, foreign_key: { on_delete: :nullify }
      t.timestamps
    end
    add_index :flags, [ :user_id, :kind, :occurred_at ], unique: true
    add_index :flags, :occurred_at
  end
end
