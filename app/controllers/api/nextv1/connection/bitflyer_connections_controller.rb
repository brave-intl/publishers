require "uri"
require "net/http"
require "json"
require "digest"
require "base64"

class Api::Nextv1::Connection::BitflyerConnectionsController < Api::Nextv1::Oauth2Controller
  before_action :set_code_verifier, only: [:create]

  def destroy
    # You can't remove your connection if you've been banned/suspended; this prevents reusing it elsewhere.
    # redirect_if_suspended normally halts these requests first, so this guards against that filter being skipped.
    if !current_publisher.authorized_to_act?
      head :unauthorized and return
    end

    I18n.locale = :ja
    bitflyer_connection = current_publisher.bitflyer_connection
    return render(json: {}, status: 200) if bitflyer_connection.nil?

    # Destroy our database records
    if bitflyer_connection.destroy
      render(json: {}, status: 200)
    else
      render(json: {errors: I18n.t(
        "publishers.bitflyer_connections.destroy.error",
        errors: bitflyer_connection.errors.full_messages.join(", ")
      )}, status: 417)
    end
  end

  private

  # 1.) Set required state for Oauth2 Implementation
  # @debug is an optional flag that will return a json response from the callback
  # Helpful for explicit debugging and introspection of access token request response values.
  def set_controller_state
    @klass = BitflyerConnection
    @access_token_response = Oauth2::Responses::BitflyerAccessTokenResponse
  end

  # 2.) Bitflyer uses PKCE: https://datatracker.ietf.org/doc/html/rfc7636#section-4.1
  # A fresh high-entropy verifier per authorization request (86 URL-safe chars, within the 43-128 RFC range),
  # kept in a short-lived encrypted cookie for Payment::Connection::BitflyerConnectionsController's token exchange.
  def set_code_verifier
    @code_verifier = SecureRandom.urlsafe_base64(64)
    cookies.encrypted[BitflyerConnection::PKCE_VERIFIER_COOKIE] = {
      value: BitflyerConnection.pkce_flow_cookie_value(current_publisher, @code_verifier),
      expires: 90.seconds.from_now,
      httponly: true,
      same_site: :lax,
      secure: Rails.env.production? || Rails.env.staging?
    }
  end

  # S256: BASE64URL(SHA256(verifier)) without padding.
  def code_challenge
    Digest::SHA256.base64digest(@code_verifier).chomp("=").tr("+", "-").tr("/", "_")
  end

  # 3.) Generate auth_url using code_challange verification
  def authorization_url
    @_authorization_url ||= client.authorization_code_url(
      state: @state,
      scope: @klass.oauth2_config.scope,
      code_challenge: code_challenge,
      code_challenge_method: "S256"
    )
  end
end
