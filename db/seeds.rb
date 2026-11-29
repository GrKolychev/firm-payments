# The three firms of docs/challenge.md.
#
# The identifiers are written exactly as the challenge writes them, in lower
# case. research.md §6: the stored text is not normalized — folding belongs to
# the functional unique index and to the lookup, not to storage.
#
# The ids are left to the bigserial sequence rather than set explicitly as the
# challenge's INSERT does. Inserted in the challenge's own order they come out
# as 1, 2 and 3 on a fresh database, and leaving the sequence to assign them
# keeps it in step with the table for every later insert.
challenge_firms = [
  { name: 'Pinecrest CPA Group', balance_cents: 5_000_000, uuid: '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41' },
  { name: 'Lopez Bookkeeping',   balance_cents:    50_000, uuid: '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10' },
  { name: 'Nair Tax Services',   balance_cents:   200_000, uuid: 'e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25' }
].freeze

challenge_firms.each do |firm|
  ActiveRecord::Base.connection.exec_query(
    'INSERT INTO firms (name, balance_cents, uuid) VALUES ($1, $2, $3)',
    'seed firm',
    [ firm[:name], firm[:balance_cents], firm[:uuid] ]
  )
end
