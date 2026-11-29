class CreatePayments < ActiveRecord::Migration[8.1]
  def change
    create_table :payments do |t|
      t.bigint :payer_firm_id, null: false
      t.bigint :payee_firm_id, null: false
      # Deviation from docs/challenge.md, which writes INTEGER. FR-004a.
      t.bigint :amount_cents, null: false
      # Nullable on purpose. data-model.md records `description NOT NULL` as
      # deliberately absent: the contract already requires the field with at
      # least one non-whitespace character, so NOT NULL would restate a
      # guarantee twice over. Stored exactly as submitted (FR-002b).
      t.text :description
      # Deviation — added by FR-018c. The request that created this row.
      t.uuid :batch_id, null: false
    end

    # No index on either firm reference: data-model.md names only the batch_id
    # index, and PostgreSQL does not require one to enforce a foreign key.
    add_foreign_key :payments, :firms, column: :payer_firm_id
    add_foreign_key :payments, :firms, column: :payee_firm_id

    # The reconciliation lookup FR-018c exists for: after an indeterminate
    # outcome, find every row of one request together.
    add_index :payments, :batch_id

    # Both of these restate an invariant receipt-time validation already
    # guarantees (data-model.md). They are kept as the table documenting what it
    # may hold, and are expected never to fire.
    add_check_constraint :payments, 'amount_cents > 0',
                         name: 'payments_amount_cents_positive'
    add_check_constraint :payments, 'payer_firm_id <> payee_firm_id',
                         name: 'payments_payer_is_not_payee'
  end
end
