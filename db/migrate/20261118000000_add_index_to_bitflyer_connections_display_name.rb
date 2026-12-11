class AddIndexToBitflyerConnectionsDisplayName < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Non-unique: deleted publishers keep their rows, and accounts tied to suspended publishers may be relinked
  # (then auto-suspended). Uniqueness is enforced in BitflyerConnection.create_new_connection!.
  def change
    add_index :bitflyer_connections, :display_name, algorithm: :concurrently
  end
end
