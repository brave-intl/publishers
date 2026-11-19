# typed: ignore
# frozen_string_literal: true

# Serves the OAuth2 redirect_uri registered with bitFlyer. The flow is started
# by Api::Nextv1::Connection::BitflyerConnectionsController#create.
module Payment
  module Connection
    class BitflyerConnectionsController < Oauth2Controller
      private

      def set_controller_state
        @klass = BitflyerConnection
        @access_token_response = Oauth2::Responses::BitflyerAccessTokenResponse
      end

      # Uses the per-flow PKCE verifier stored by Api::Nextv1::Connection::BitflyerConnectionsController#create,
      # deleting it so it can only be used once. A flow started by another publisher or an earlier sign-in
      # session (e.g. A starts, logs out, B signs in) is rejected before the code is exchanged.
      def access_token_request
        flow = cookies.encrypted[BitflyerConnection::PKCE_VERIFIER_COOKIE]
        cookies.delete(BitflyerConnection::PKCE_VERIFIER_COOKIE)
        code_verifier = BitflyerConnection.pkce_verifier_for(current_publisher, flow)
        if code_verifier.blank?
          return Oauth2::Responses::ErrorResponse.new(error: "invalid_request", error_description: "PKCE flow missing or not started by this publisher session")
        end

        client.access_token(params.require(:code), code_verifier: code_verifier)
      end
    end
  end
end
