# typed: false

require "test_helper"
require "shared/mailer_test_helper"
require "webmock/minitest"

class UpholdConnectionTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper
  include Oauth2::Responses
  include MailerTestHelper
  include PromosHelper
  include MockOauth2Responses
  include MockUpholdResponses
  include MockRewardsResponses

  describe "class_methods" do
    describe "in_use?" do
      let(:publisher) { publishers(:default) }
      let(:other) { publishers(:default) }

      before do
        publisher.uphold_connection.update!(uphold_id: publisher.id)
      end

      describe "when deleted" do
        before do
          PublisherRemovalJob.perform_now(other.id)
          other.reload
        end

        it "should be false" do
          refute UpholdConnection.in_use?(publisher.id)
        end
      end

      describe "when !deleted" do
        before do
          other.uphold_connection.update!(uphold_id: publisher.id)
        end

        it "should be true" do
          assert UpholdConnection.in_use?(publisher.id)
        end
      end
    end
  end

  describe "#create_new_connection!" do
    let(:publisher) { publishers(:default) }
    let(:scope) { Oauth2::Config::Uphold.scope }
    let(:access_token_response) {
      AccessTokenResponse.new(
        access_token: "derp",
        refresh_token: "derp",
        expires_in: 36000,
        token_type: "bearer",
        scope: scope
      )
    }

    before do
      stub_rewards_parameters
    end

    describe "when not deposits capbility" do
      before do
        stub_get_user_deposits_capability(http_status: 404)
      end

      it "should raise an error" do
        assert_raises(UpholdConnection::CapabilityError) { UpholdConnection.create_new_connection!(publisher, access_token_response) }
      end
    end

    describe "when not verified" do
      before do
        stub_get_user_deposits_capability
        stub_get_user(member_at: nil)
      end

      it "should raise an error" do
        err = assert_raises(UpholdConnection::UnverifiedConnectionError) { UpholdConnection.create_new_connection!(publisher, access_token_response) }
        assert_equal err.message, I18n.t(".publishers.uphold.create.no_kyc")
      end
    end

    describe "when incapable" do
      before do
        stub_get_user_deposits_capability_incapable
      end

      it "should raise an error" do
        err = assert_raises(UpholdConnection::CapabilityError) { UpholdConnection.create_new_connection!(publisher, access_token_response) }
        assert_equal err.message, I18n.t(".publishers.uphold.create.limited_functionality")
      end
    end

    describe "when wallet already exists" do
      before do
        conn = UpholdConnection.where.not(uphold_id: nil).select(:uphold_id).first
        stub_get_user_deposits_capability
        stub_get_user(id: conn.uphold_id)
      end

      it "should raise an error" do
        assert_raises(UpholdConnection::DuplicateConnectionError) { UpholdConnection.create_new_connection!(publisher, access_token_response) }
      end
    end

    describe "when verified" do
      before do
        stub_get_user
      end

      describe "when wallet is new" do
        let(:status) { "blocked" }

        before do
          stub_get_user_deposits_capability
          stub_get_user(id: "any unique value", user_status: status)
        end

        describe "if it is not ok" do
          it "it should raise an exception" do
            assert_raises(UpholdConnection::FlaggedConnectionError) { UpholdConnection.create_new_connection!(publisher, access_token_response) }
          end
        end

        describe "if it is ok" do
          let(:status) { "ok" }

          describe "if has insufficient permissions" do
            let(:scope) { "" }

            it "it should raise an exception" do
              assert_raises(UpholdConnection::InsufficientScopeError) { UpholdConnection.create_new_connection!(publisher, access_token_response) }
            end
          end

          describe "if has sufficient permissions" do
            let(:http_status) { 200 }

            before do
              stub_list_cards
              stub_get_card
              stub_create_card(http_status: http_status)
            end

            describe "if api requests are !successful" do
              let(:http_status) { 400 }

              before do
                mock_token_failure(UpholdConnection.oauth2_config.token_url)
              end

              it "it should raise an error" do
                assert_raises(UpholdConnection::UnknownWalletCreationError) { UpholdConnection.create_new_connection!(publisher, access_token_response) }
              end
            end

            describe "if api requests are successful" do
              before do
                mock_refresh_token_success(UpholdConnection.oauth2_config.token_url)
              end

              it "it should create a connection" do
                assert_instance_of(UpholdConnection, UpholdConnection.create_new_connection!(publisher, access_token_response))
              end

              describe "if connection is from a blocked country" do
                before do
                  stub_get_user(country: "AQ")
                end

                it "sets a blocked country status" do
                  conn = UpholdConnection.create_new_connection!(publisher, access_token_response)
                  assert_equal :blocked_country, conn.uphold_status
                end
              end
            end
          end
        end
      end
    end
  end

  describe "#connection_client" do
    let(:conn) { uphold_connections(:google_connection) }

    it "should initialize" do
      assert_instance_of(Uphold::ConnectionClient, conn.connection_client)
    end

    it "should have cards" do
      assert_instance_of(Uphold::Cards, conn.connection_client.cards)
    end
  end

  describe "Oauth2::AuthorizationCodeBase" do
    let(:klass) { UpholdConnection }
    let(:conn) { uphold_connections(:google_connection) }

    describe "conn.class.oauth2_client" do
      it "should be truthy" do
        assert conn.class.oauth2_client
      end
    end

    describe "#refresh_authorization!" do
      describe "when successful" do
        before do
          mock_refresh_token_success(klass.oauth2_client.token_url)
        end

        test "it should return expected outout" do
          assert_instance_of(klass, conn.refresh_authorization!)
        end
      end
    end
  end

  describe "#default_currency" do
    let(:conn) { uphold_connections(:google_connection) }

    describe "should only ever be BAT or USD" do
      before do
        assert conn.default_currency == "BAT"

        conn.default_currency = "USD"
        conn.save!
        conn.reload!
        assert conn.default_currency == "USD"

        conn.default_currency = "BTC"
        assert_raises(ActiveRecord::RecordInvalid) { conn.save! }
      end
    end
  end

  describe ".create_new_connection! account locking" do
    let(:publisher) { publishers(:default) }
    let(:uphold_id) { SecureRandom.uuid }
    let(:lock_id) { Zlib.crc32("uphold_account:#{uphold_id}") }
    let(:access_token_response) {
      AccessTokenResponse.new(access_token: "derp", refresh_token: "derp", expires_in: 36000, token_type: "bearer", scope: Oauth2::Config::Uphold.scope)
    }

    before do
      stub_rewards_parameters
      stub_get_user_deposits_capability
      stub_get_user(id: uphold_id)
      stub_list_cards
      stub_get_card
      stub_create_card
      mock_refresh_token_success(UpholdConnection.oauth2_config.token_url)
    end

    def link
      UpholdConnection.create_new_connection!(publisher, access_token_response)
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

    def try_lock(session)
      session.exec_params("SELECT pg_try_advisory_lock($1)", [lock_id]).getvalue(0, 0) == "t"
    end

    it "lets a publisher relink its own Uphold account" do
      link
      link

      assert_equal 1, UpholdConnection.where(uphold_id: uphold_id).count
      assert_equal uphold_id, publisher.reload.uphold_connection.uphold_id
    end

    it "refuses to link while another request is linking the same account, and holds the lock until the outermost transaction ends" do
      with_other_session do |other|
        assert try_lock(other)

        assert_raises(UpholdConnection::WalletCreationError) { link }
        assert_equal 0, UpholdConnection.where(uphold_id: uphold_id).count
      end

      assert_equal uphold_id, link.uphold_id

      # The test's own transaction is the outermost one and is still open, so the lock must still be held.
      # Release at the outermost commit/rollback is covered by UpholdConnectionLockLifetimeTest.
      with_other_session do |other|
        refute try_lock(other), "the lock must outlive the joined transaction until the outermost one ends"
      end
    end

    # The failed link's work runs in a savepoint inside the test transaction; rolling that back releases the lock.
    it "releases the lock when the link fails" do
      publishers(:verified).uphold_connection.update_columns(uphold_id: uphold_id)

      assert_raises(UpholdConnection::DuplicateConnectionError) { link }

      with_other_session do |other|
        assert try_lock(other), "a failed link must not leave the account locked"
      end
    end
  end

  describe "prepare_uphold_state" do
    let(:verified_connection) { uphold_connections(:verified_connection) }
    let(:subject) { verified_connection.prepare_uphold_state_token! }

    before do
      verified_connection.uphold_state_token = nil
      subject
    end

    it "is valid" do
      assert verified_connection.valid?
    end

    it "generates a new state token" do
      assert verified_connection.uphold_state_token
    end

    describe "when it is previously set" do
      existing_value = nil

      before do
        existing_value = verified_connection.uphold_state_token
        subject
      end

      it "does not change" do
        assert_equal existing_value, verified_connection.uphold_state_token
      end
    end
  end

  describe "#sync_connection" do
    let(:conn) { uphold_connections(:google_connection) }

    before do
      mock_refresh_token_success(UpholdConnection.oauth2_client.token_url)
      stub_rewards_parameters
      stub_get_user(country: "AQ")
      stub_get_card(id: conn.address)
    end

    it "sets a blocked_country status when connection is from blocked country" do
      conn.sync_connection!
      assert_equal :blocked_country, conn.uphold_status
    end
  end

  describe "verify_uphold_status" do
    uphold_connection = nil

    before do
      uphold_connection = uphold_connections(:verified_connection)
      stub_rewards_parameters
    end

    describe "when from a blocked region" do
      let(:blocked) { uphold_connections(:verified_blocked_country_connection) }
      let(:exception) { uphold_connections(:verified_blocked_country_exemption_connection) }

      it "valid_country? returns false" do
        refute blocked.valid_country?
        refute blocked.payable?

        assert_equal blocked.uphold_status, :blocked_country
      end

      it "valid_country? returns true if the publisher has an exception flag" do
        assert exception.valid_country?
      end
    end

    describe "when uphold_code, access_parameters, and uphold_verified are nil" do
      before do
        uphold_connection.uphold_access_parameters = nil
        uphold_connection.uphold_verified = false
      end

      it "sets the status to unconnected" do
        assert_equal :unconnected, uphold_connection.uphold_status
      end
    end

    describe "record_refresh_failure!" do
      let(:verified_connection) { uphold_connections(:verified_connection) }

      before do
        assert !verified_connection.oauth_refresh_failed
        verified_connection.record_refresh_failure!
        verified_connection.reload
      end

      it "should update" do
        assert verified_connection.oauth_refresh_failed
      end
    end

    describe "when status is OLD_ACCESS_CREDENTIALS" do
      before do
        uphold_connection.status = UpholdConnection::UpholdAccountState::OLD_ACCESS_CREDENTIALS
        uphold_connection.uphold_access_parameters = JSON.dump({a: 1})
        uphold_connection.uphold_verified = true
      end

      it "returns reauthorize" do
        assert_equal :verified, uphold_connection.uphold_status
      end
    end
  end
end

# Non-transactional so the test owns the outermost transaction and can observe the lock across its commit or rollback.
class UpholdConnectionLockLifetimeTest < ActiveSupport::TestCase
  include Oauth2::Responses
  include MockOauth2Responses
  include MockUpholdResponses
  include MockRewardsResponses

  self.use_transactional_tests = false

  UPHOLD_ID = "6f0c2a9e-4d11-4b8e-9a51-1b2c3d4e5f60"

  def lock_id
    Zlib.crc32("uphold_account:#{UPHOLD_ID}")
  end

  def publisher
    publishers(:fake1)
  end

  def link
    response = AccessTokenResponse.new(access_token: "derp", refresh_token: "derp", expires_in: 36000, token_type: "bearer", scope: Oauth2::Config::Uphold.scope)
    UpholdConnection.create_new_connection!(publisher, response)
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

  before do
    stub_rewards_parameters
    stub_get_user_deposits_capability
    stub_get_user(id: UPHOLD_ID)
    stub_list_cards
    stub_get_card
    stub_create_card
    mock_refresh_token_success(UpholdConnection.oauth2_config.token_url)
    assert_nil UpholdConnection.find_by(publisher_id: publisher.id), "fixture publisher must not already have an Uphold connection"
  end

  test "the account lock is held when the link joins an outer transaction, until that transaction commits" do
    original_wallet = publisher.slice(:selected_wallet_provider_id, :selected_wallet_provider_type)

    PaperTrail.request(enabled: false) do
      ActiveRecord::Base.transaction do
        link
        refute lock_free_for_other_session?, "lock released before the outer transaction committed"
      end
    end

    assert lock_free_for_other_session?, "lock should be released once the outermost transaction commits"
    assert UpholdConnection.exists?(publisher_id: publisher.id, uphold_id: UPHOLD_ID)
  ensure
    UpholdStatusReport.where(publisher_id: publisher.id).delete_all
    UpholdConnection.where(publisher_id: publisher.id).delete_all
    publisher.update_columns(original_wallet) if original_wallet
  end

  test "the account lock is held when the link joins an outer transaction, until that transaction rolls back" do
    ActiveRecord::Base.transaction do
      link
      refute lock_free_for_other_session?, "lock released before the outer transaction rolled back"
      raise ActiveRecord::Rollback
    end

    assert lock_free_for_other_session?, "lock should be released once the outermost transaction rolls back"
    assert_nil UpholdConnection.find_by(publisher_id: publisher.id)
  end
end
