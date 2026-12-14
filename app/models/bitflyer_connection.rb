# typed: ignore
# frozen_string_literal: true

class BitflyerConnection < Oauth2::AuthorizationCodeBase
  include WalletProviderProperties

  SUPPORTED_CURRENCIES = ["BAT", "USD"].freeze
  JAPAN = "JP"

  # Encrypted cookie carrying the per-flow PKCE code_verifier from the authorization request to the callback,
  # bound to the publisher and sign-in session that started the flow.
  PKCE_VERIFIER_COOKIE = "_bitflyer_code_verifier"

  def self.pkce_flow_cookie_value(publisher, code_verifier)
    {"verifier" => code_verifier, "publisher_id" => publisher.id, "session" => pkce_session_binding(publisher)}
  end

  # Returns the stored verifier only if the flow was started by this publisher in this sign-in session.
  # session_salt rotates on logout and current_sign_in_at changes on every sign-in.
  def self.pkce_verifier_for(publisher, cookie_value)
    return unless cookie_value.is_a?(Hash) && cookie_value["verifier"].present?
    return unless cookie_value["publisher_id"] == publisher.id
    return unless ActiveSupport::SecurityUtils.secure_compare(cookie_value["session"].to_s, pkce_session_binding(publisher))

    cookie_value["verifier"]
  end

  def self.pkce_session_binding(publisher)
    Digest::SHA256.hexdigest("bitflyer_pkce:#{publisher.id}:#{publisher.session_salt}:#{publisher.current_sign_in_at.to_i}")
  end

  class DuplicateConnectionError < Oauth2::Errors::ConnectionError; end

  class MissingAccountError < Oauth2::Errors::ConnectionError; end

  has_paper_trail

  belongs_to :publisher

  encrypts :access_token
  encrypts :refresh_token

  validates :recipient_id, uniqueness: true, allow_blank: true
  validates :default_currency, inclusion: {in: SUPPORTED_CURRENCIES}, allow_nil: true
  validates :recipient_id, prohibited_address: true

  # FIXME: This should be reused
  scope :with_expired_tokens, -> {
    where("access_expiration_time <= ?", Date.today)
  }

  scope :with_active_connection, -> {
    where(oauth_refresh_failed: false)
  }

  scope :refreshable, -> {
    with_active_connection.with_expired_tokens
  }

  scope :payable, -> {
    where(payout_failed: false)
  }

  def provider_sym
    :bitflyer
  end

  def prepare_state_token!
    update(state_token: SecureRandom.hex(64).to_s)
  end

  def payable?
    true
  end

  def valid_country?
    true
  end

  def verify_url
    ""
  end

  def is_valid_connection?
    access_expiration_time.present? && access_token.present? && refresh_token.present?
  end

  def access_token_expired?
    access_expiration_time.present? && Time.now > access_expiration_time
  end

  def fetch_refresh_token
    refresh_token
  end

  def update_access_tokens!(refresh_token_response)
    update!(
      access_token: refresh_token_response.access_token,
      refresh_token: refresh_token_response.refresh_token,
      expires_in: refresh_token_response.expires_in,
      access_expiration_time: refresh_token_response.expires_in.seconds.from_now
    )

    self
  end

  # is_valid_connection? is handling the fact that many otherwise functional
  # bitflyer connections were created without an access_expiration_time
  # and because of this the access_token_expired? check always returns false (because the nil value for the timestamp)

  # I'm moving all the wallet models to requiring this field and using it to ensure we only refresh connections
  # when we actually need to.  This cuts down on requests and also deals with possible race conditions
  # that I've encountered else where (Gemini).
  def refresh_authorization!
    return self if is_valid_connection? && !access_token_expired?

    # Bitflyer is returning 403 for bad tokens with HTML content
    # Every record that is throwing this has an expired access token or is very old.
    # Clearly a broken case.
    super do |failure_result|
      raise failure_result if failure_result.response.code != "403"
      record_refresh_failure!
      ErrorResponse.new(error: "invalid_grant", error_description: "bitflyer has returned a forbidden 403")
    end
  end

  # this is a hash of the account_id
  def wallet_provider_id
    display_name || ""
  end

  def sync_connection!
    refresh_authorization!
  end

  class << self
    def provider_name
      "Bitflyer"
    end

    def oauth2_config
      Oauth2::Config::Bitflyer
    end

    # Note: The logic implemented here is what I would usually go to a service for due to it's multi-model complexity
    # I.e. Service::Bitflyer::Create
    def create_new_connection!(publisher, access_token_response)
      # Oauth2::Responses::AccessTokenResponse: T.nilable(expires_in)
      access_expiration_time = access_token_response.expires_in.present? ? access_token_response.expires_in.seconds.from_now : nil

      # account_hash is bitFlyer's unique account identifier; without it we cannot enforce one account per publisher.
      account_hash = access_token_response.account_hash
      raise MissingAccountError.new(I18n.t("shared.error")) if account_hash.blank?

      create_connection_record!(publisher, access_token_response, account_hash, access_expiration_time)
    end

    def in_use?(account_hash)
      BitflyerConnection.where(display_name: account_hash).joins(:publisher).where.not(publisher: {name: PublisherStatusUpdate::DELETED, email: nil, pending_email: nil}).exists?
    end

    def is_suspended?(account_hash)
      # Count publishers, not joined rows: a suspended publisher with legacy duplicate rows for the account counts once.
      Publisher.suspended.joins(:bitflyer_connection).where(bitflyer_connection: {display_name: account_hash}).distinct.count(:id) >= ::Publisher::MAX_SUSPENSIONS
    end

    def encryption_key(key: Rails.configuration.pub_secrets[:attr_encrypted_key])
      [key].pack("H*")
    end

    private

    def create_connection_record!(publisher, access_token_response, account_hash, access_expiration_time)
      # Do everything in a transaction so hopefully we begin tamping down data artifacts
      ActiveRecord::Base.transaction do
        # Serializes concurrent links of the same account so the in_use? check below cannot race. The lock is
        # transaction-scoped: if this joins a caller's transaction it is held until the outermost commit or
        # rollback, so a competing session can't pass in_use? before this row is visible. Try-lock (fail fast)
        # avoids waiting while a caller may already hold the publisher row lock.
        lock_id = Zlib.crc32("bitflyer_account:#{account_hash}")
        unless connection.select_value(sanitize_sql_array(["SELECT pg_try_advisory_xact_lock(?)", lock_id]))
          raise Oauth2::Errors::ConnectionError.new(I18n.t("shared.error"))
        end

        # Row-lock the publisher so concurrent callbacks for it (possibly different accounts, hence different
        # advisory locks) replace the connection one at a time; publisher_id isn't unique on bitflyer_connections,
        # so without this both could commit a row and diverge from selected_wallet_provider.
        publisher.lock!

        # Cleanup artifacts in absence of any actual uniqueness verifications
        # We have so many empty connections
        BitflyerConnection.where(publisher_id: publisher.id).delete_all

        # Mirrors UpholdConnection#find_and_verify_uphold_user: an account tied to enough suspended publishers is
        # allowed through, and the new publisher is suspended below.
        flagged_account = is_suspended?(account_hash)
        if in_use?(account_hash) && !flagged_account
          raise DuplicateConnectionError.new(I18n.t("shared.error"))
        end

        conn = BitflyerConnection.create!(
          publisher_id: publisher.id,
          access_token: access_token_response.access_token,
          refresh_token: access_token_response.refresh_token,
          expires_in: access_token_response.expires_in,
          access_expiration_time: access_expiration_time,
          display_name: account_hash,
          default_currency: "BAT"
        )

        publisher.update!(selected_wallet_provider: conn)

        # Persist the suspension here rather than waiting for the next authenticated request: endpoints that
        # skip redirect_if_suspended (e.g. the public channel page) rely on the saved status to stop payouts.
        publisher.enforce_suspension! if flagged_account && !publisher.suspended?
      end
    end
  end
end
