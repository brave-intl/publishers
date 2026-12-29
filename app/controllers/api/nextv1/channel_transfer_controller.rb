# The contest token is the credential: the owner may follow the emailed link while signed out.
class Api::Nextv1::ChannelTransferController < Api::Nextv1::BaseController
  allow_non_uuid_path_params :token_id

  skip_before_action :authenticate_publisher!
  before_action :verify_token

  # Read-only so that scanners and prefetchers following the emailed link can't reject the transfer.
  def show
    render(json: {channel_name: @channel.publication_title})
  end

  def reject_transfer
    Channels::RejectChannelTransfer.new(channel: @channel).perform
    render(json: {})
  end

  private

  def verify_token
    @channel = Channel.find_by(id: params[:id])
    valid = @channel&.contest_token.present? && ActiveSupport::SecurityUtils.secure_compare(
      ::Digest::SHA256.hexdigest(@channel.contest_token),
      ::Digest::SHA256.hexdigest(params[:token_id].to_s)
    )
    head(:not_found) unless valid
  end
end
