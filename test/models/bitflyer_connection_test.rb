# typed: false

require "test_helper"
require "webmock/minitest"
require "jobs/sidekiq_test_case"

class BitflyerConnectionTest < SidekiqTestCase
  include MockOauth2Responses

  describe "Oauth2::AuthorizationCodeBase" do
    let(:klass) { BitflyerConnection }
    let(:conn) { bitflyer_connections(:enabled_bitflyer_connection) }

    describe "conn.class.oauth2_client" do
      it "should be truthy" do
        assert conn.class.oauth2_client
      end
    end

    # Today bitflyer only refreshes token on sync (so far as I can tell)
    describe "#sync_connection!!" do
      describe "when successful" do
        before do
          mock_refresh_token_success(klass.oauth2_client.token_url)
        end

        test "it should return expected outout" do
          inst = conn.refresh_authorization!
          assert_instance_of(klass, inst)
          inst.reload
          assert !conn.oauth_refresh_failed
        end
      end

      describe "when unsuccessful" do
        before do
          mock_token_failure(klass.oauth2_client.token_url)
        end

        test "it should return expected outout" do
          conn.refresh_authorization!
          conn.reload
          assert conn.oauth_refresh_failed
        end
      end
    end

    describe "#refresh_authorization!" do
      describe "when 403" do
        before do
          mock_unknown_failure(klass.oauth2_client.token_url, status: 403)
        end

        test "it should return expected outout" do
          inst = conn.refresh_authorization!
          assert_instance_of(Oauth2::Responses::ErrorResponse, inst)
          conn.reload
          assert conn.oauth_refresh_failed
        end
      end

      describe "when successful" do
        before do
          mock_refresh_token_success(klass.oauth2_client.token_url)
        end

        test "it should return expected outout" do
          inst = conn.refresh_authorization!
          assert_instance_of(klass, inst)
          inst.reload
          assert !conn.oauth_refresh_failed
        end
      end

      describe "when unsuccessful" do
        before do
          mock_token_failure(klass.oauth2_client.token_url)
        end

        test "it should return expected outout" do
          conn.refresh_authorization!
          conn.reload
          assert conn.oauth_refresh_failed
        end
      end
    end
  end
  describe ".create_new_connection!" do
    let(:account_hash) { "shared-bitflyer-account" }
    let(:publisher) { publishers(:completed) }
    let(:other_publisher) { publishers(:verified) }

    def token_response(hash = account_hash)
      Oauth2::Responses::BitflyerAccessTokenResponse.new("bearer", "access", 3600, "refresh", "create_deposit_id", hash)
    end

    def link(publisher, hash = account_hash)
      BitflyerConnection.create_new_connection!(publisher, token_response(hash))
    end

    test "links the account to the publisher" do
      link(publisher)

      conn = BitflyerConnection.find_by!(publisher: publisher)
      assert_equal account_hash, conn.display_name
      assert_equal conn, publisher.reload.selected_wallet_provider
    end

    test "rejects an account already linked to another active publisher" do
      link(other_publisher)

      assert_raises(BitflyerConnection::DuplicateConnectionError) { link(publisher) }
      assert_equal 1, BitflyerConnection.where(display_name: account_hash).count
      assert_nil BitflyerConnection.find_by(publisher: publisher)
    end

    test "rejects an account linked to a single suspended publisher (ban evasion)" do
      link(other_publisher)
      other_publisher.suspend!

      assert_raises(BitflyerConnection::DuplicateConnectionError) { link(publisher) }
      assert_nil BitflyerConnection.find_by(publisher: publisher)
    end

    test "lets the same publisher relink its own account" do
      link(publisher)
      link(publisher)

      assert_equal 1, BitflyerConnection.where(display_name: account_hash).count
    end

    test "allows an account previously linked to a deleted publisher" do
      link(other_publisher)
      other_publisher.update_columns(name: PublisherStatusUpdate::DELETED, email: nil, pending_email: nil)

      link(publisher)

      assert BitflyerConnection.find_by(publisher: publisher, display_name: account_hash)
    end

    test "links an account tied to repeatedly suspended publishers, but the new publisher is blocked" do
      # Pre-existing duplicates (as created before this check existed), each publisher since suspended.
      [publishers(:verified), publishers(:default)].each do |p|
        BitflyerConnection.where(publisher: p).delete_all
        BitflyerConnection.create!(publisher: p, display_name: account_hash)
        p.suspend!
      end

      assert_difference -> { PublisherNote.where(publisher: publisher).count }, 1 do
        link(publisher)
      end

      assert BitflyerConnection.find_by(publisher: publisher, display_name: account_hash)
      assert publisher.reload.is_associated_with_suspended_bitflyer_account?
      refute publisher.authorized_to_act?
      # Saved by the link itself, without a later authenticated request, so status-only checks see it too.
      assert publisher.suspended?
      refute publisher.brave_payable?
      assert_match(/Automated suspension/, PublisherNote.where(publisher: publisher).order(:created_at).last.note)
    end

    test "does not suspend a publisher linking a clean account" do
      link(publisher)

      refute publisher.reload.suspended?
    end

    # Transactional tests pin one shared AR connection, and advisory locks are re-entrant per session,
    # so simulate the concurrent request with a separate raw PostgreSQL session.
    def with_other_session
      cfg = ActiveRecord::Base.connection_db_config.configuration_hash
      session = PG.connect(host: cfg[:host], port: cfg[:port], dbname: cfg[:database], user: cfg[:username], password: cfg[:password])
      yield session
    ensure
      # close does not wait for the backend to exit, so release its advisory locks first.
      begin
        session&.exec("SELECT pg_advisory_unlock_all()")
      ensure
        session&.close
      end
    end

    def try_lock(session, lock_id)
      session.exec_params("SELECT pg_try_advisory_lock($1)", [lock_id]).getvalue(0, 0) == "t"
    end

    test "waits on a publisher row lock, so concurrent links for one publisher cannot both commit" do
      connection = ActiveRecord::Base.connection

      with_other_session do |other|
        # A concurrent callback for the same publisher (different account, so a different advisory lock).
        other.exec("BEGIN")
        other.exec_params("SELECT 1 FROM publishers WHERE id = $1 FOR UPDATE", [publisher.id])

        connection.execute("SET lock_timeout = '300ms'")
        error = assert_raises(ActiveRecord::LockWaitTimeout) { link(publisher, "another-bitflyer-account") }

        # It must wait on the publisher lock before deleting or inserting connection rows; later statements
        # (the FK check on INSERT, the publisher UPDATE) also block, but only after a duplicate row exists.
        assert_match(/FROM "publishers".*FOR UPDATE/m, error.sql)
      ensure
        connection.execute("SET lock_timeout = 0")
        other.exec("ROLLBACK")
      end

      assert_nil BitflyerConnection.find_by(publisher: publisher)
    end

    test "replacing a publisher's connection with a different account leaves one row matching the selected wallet" do
      link(publisher, "first-bitflyer-account")
      link(publisher, "second-bitflyer-account")

      connections = BitflyerConnection.where(publisher: publisher)
      assert_equal ["second-bitflyer-account"], connections.pluck(:display_name)
      assert_equal connections.first, publisher.reload.selected_wallet_provider
      assert_equal publisher.bitflyer_connection, publisher.selected_wallet_provider
    end

    test "refuses to link while another request is linking the same account, and holds the lock until the outermost transaction ends" do
      lock_id = Zlib.crc32("bitflyer_account:#{account_hash}")

      with_other_session do |other|
        assert try_lock(other, lock_id)

        assert_raises(Oauth2::Errors::ConnectionError) { link(publisher) }
        assert_nil BitflyerConnection.find_by(publisher: publisher)
      end

      link(publisher)
      assert BitflyerConnection.find_by(publisher: publisher, display_name: account_hash)

      # The test's own transaction is the outermost one and is still open, so the lock must still be held.
      # Release at the outermost commit/rollback is covered by BitflyerConnectionLockLifetimeTest.
      with_other_session do |other|
        refute try_lock(other, lock_id), "the lock must outlive the joined transaction until the outermost one ends"
      end
    end

    test "rejects a token response without an account hash" do
      assert_raises(BitflyerConnection::MissingAccountError) { link(publisher, nil) }
      assert_nil BitflyerConnection.find_by(publisher: publisher)
    end
  end
end

# Non-transactional so the test owns the outermost transaction and can observe the lock across its commit or rollback.
class BitflyerConnectionLockLifetimeTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  ACCOUNT_HASH = "lock-lifetime-bitflyer-account"

  def lock_id
    Zlib.crc32("bitflyer_account:#{ACCOUNT_HASH}")
  end

  def link(publisher)
    response = Oauth2::Responses::BitflyerAccessTokenResponse.new("bearer", "access", 3600, "refresh", "create_deposit_id", ACCOUNT_HASH)
    BitflyerConnection.create_new_connection!(publisher, response)
  end

  def lock_free_for_other_session?
    cfg = ActiveRecord::Base.connection_db_config.configuration_hash
    session = PG.connect(host: cfg[:host], port: cfg[:port], dbname: cfg[:database], user: cfg[:username], password: cfg[:password])
    session.exec_params("SELECT pg_try_advisory_lock($1)", [lock_id]).getvalue(0, 0) == "t"
  ensure
    begin
      session&.exec("SELECT pg_advisory_unlock_all()")
    ensure
      session&.close
    end
  end

  test "the account lock is held when the link joins an outer transaction, until that transaction commits" do
    publisher = publishers(:completed)
    original_wallet = publisher.slice(:selected_wallet_provider_id, :selected_wallet_provider_type)
    assert_nil BitflyerConnection.find_by(publisher: publisher), "fixture publisher must not already have a bitFlyer connection"

    PaperTrail.request(enabled: false) do
      ActiveRecord::Base.transaction do
        link(publisher)
        refute lock_free_for_other_session?, "lock released before the outer transaction committed"
      end
    end

    assert lock_free_for_other_session?, "lock should be released once the outermost transaction commits"
    assert BitflyerConnection.exists?(publisher: publisher, display_name: ACCOUNT_HASH)
  ensure
    BitflyerConnection.where(publisher_id: publisher.id).delete_all
    publisher.update_columns(original_wallet)
  end

  test "the account lock is held when the link joins an outer transaction, until that transaction rolls back" do
    publisher = publishers(:completed)

    ActiveRecord::Base.transaction do
      link(publisher)
      refute lock_free_for_other_session?, "lock released before the outer transaction rolled back"
      raise ActiveRecord::Rollback
    end

    assert lock_free_for_other_session?, "lock should be released once the outermost transaction rolls back"
    assert_nil BitflyerConnection.find_by(publisher: publisher, display_name: ACCOUNT_HASH)
  end
end
