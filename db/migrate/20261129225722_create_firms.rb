class CreateFirms < ActiveRecord::Migration[8.1]
  def change
    # `id` is bigserial, which also fixes the global lock order of FR-016a.
    create_table :firms do |t|
      t.text :name, null: false
      # Deviation from docs/challenge.md, which writes INTEGER. FR-004a widens
      # it to 64-bit.
      t.bigint :balance_cents, null: false
      # Stays TEXT per the challenge (research.md §6): a native `uuid` column
      # would turn a malformed identifier into a database error, which is a
      # caller-triggered 500.
      t.text :uuid, null: false
    end

    # Load-bearing (data-model.md). FR-001a. A plain UNIQUE (uuid) would be
    # wrong: the column is text, so `3F1C9A2E-…` and `3f1c9a2e-…` are distinct
    # values and a plain index would admit them as two firms sharing one public
    # identity. The lookup is written `WHERE lower(uuid) = ANY($1)` so it uses
    # this index rather than falling back to a scan. `lower()` is deterministic
    # here because a UUID's textual form is ASCII hex.
    add_index :firms, 'lower(uuid)', unique: true, name: 'index_firms_on_lower_uuid'

    # Load-bearing (data-model.md). FR-016, enforced where it is true for every
    # instance at once. Defence in depth behind the lock, not a substitute for
    # it; if it ever fires, a bug exists and the request becomes an error rather
    # than a silent overdraft.
    add_check_constraint :firms, 'balance_cents >= 0',
                         name: 'firms_balance_cents_non_negative'
  end
end
