# typed: false

require "test_helper"
require "shared/mailer_test_helper"
require "webmock/minitest"

class Api::Nextv1::ChannelTransferControllerTest < ActionDispatch::IntegrationTest
  include ActionMailer::TestHelper
  include MailerTestHelper

  let(:channel) { channels(:fraudulently_verified_site) }
  let(:contested_by_channel) { channels(:locked_out_site) }
  let(:owner) { channel.publisher }
  let(:contester) { contested_by_channel.publisher }
  let(:internal_email) { ApplicationMailer::INTERNAL_EMAIL }

  before do
    ActionMailer::Base.deliveries.clear
  end

  def contest_channel
    perform_enqueued_jobs(only: ActionMailer::MailDeliveryJob) do
      Channels::ContestChannel.new(channel: channel, contested_by: contested_by_channel).perform
    end
    channel.reload
  end

  def deliveries_to(address)
    ActionMailer::Base.deliveries.select { |mail| mail.to.include?(address) }
  end

  def reject_link_in(mail)
    html = Nokogiri::HTML(mail.html_part.body.decoded)
    links = html.css("a[href*='reject-transfer']").map { |a| a["href"] }
    assert_equal 1, links.length, "expected exactly one reject link, got #{links.inspect}"
    links.first
  end

  def api_path(channel_id, token)
    api_nextv1_token_reject_transfer_path(channel_id, token)
  end

  # The API calls the Next.js page at the emailed link makes: a read-only GET on load, a POST on confirm.
  def api_path_for_link(link)
    query = Rack::Utils.parse_query(URI(link).query)
    api_path(query.fetch("channel"), query.fetch("token"))
  end

  def open_page(link)
    get api_path_for_link(link)
  end

  # Sends the CSRF cookie back as a header, as the page's axios request does.
  def post_with_csrf(path)
    get tos_links_api_nextv1_registrations_path if cookies["CSRF-TOKEN"].blank?
    post path, headers: {"X-CSRF-Token" => cookies["CSRF-TOKEN"]}
  end

  def click(link)
    open_page(link)
    return unless response.ok?

    perform_enqueued_jobs(only: ActionMailer::MailDeliveryJob) { post_with_csrf(api_path_for_link(link)) }
  end

  def assert_contest_intact
    channel.reload
    assert_equal contested_by_channel.id, channel.contested_by_channel_id
    assert channel.contest_token.present?
    assert Channel.exists?(contested_by_channel.id)
  end

  def run_scheduled_transfers
    perform_enqueued_jobs(only: [Channels::ApproveChannelTransferJob, ActionMailer::MailDeliveryJob]) do
      Channels::TransferChannelsJob.perform_now
    end
  end

  test "POST with a valid contest token rejects the transfer without signing in" do
    Channels::ContestChannel.new(channel: channel, contested_by: contested_by_channel).perform

    get tos_links_api_nextv1_registrations_path
    assert_enqueued_jobs(4) do
      post_with_csrf(api_path(channel.id, channel.contest_token))
    end

    assert_response :ok
    assert_nil channel.reload.contest_token
  end

  test "a fake contest token is rejected for both GET and POST" do
    contest_channel

    get api_path(channel.id, "fake token")
    assert_response :not_found
    post_with_csrf(api_path(channel.id, "fake token"))
    assert_response :not_found
    assert_contest_intact
  end

  test "an uncontested channel is not found" do
    get api_path(channels(:verified).id, SecureRandom.hex(32))

    assert_response :not_found
  end

  test "GET only returns the channel name" do
    contest_channel
    ActionMailer::Base.deliveries.clear

    assert_no_enqueued_jobs do
      get api_path(channel.id, channel.contest_token)
    end

    assert_response :ok
    assert_equal({"channel_name" => channel.publication_title}, response.parsed_body)
    assert_contest_intact
    assert_empty ActionMailer::Base.deliveries
  end

  test "contesting a channel emails the owner a link to the Next.js confirmation page and a redacted internal copy" do
    contest_channel

    assert_equal 2, ActionMailer::Base.deliveries.length

    owner_mails = deliveries_to(owner.email)
    assert_equal 1, owner_mails.length
    owner_mail = owner_mails.first
    assert_equal I18n.t("publisher_mailer.channel_contested.subject"), owner_mail.subject

    link = reject_link_in(owner_mail)
    uri = URI(link)
    assert_equal "/reject-transfer", uri.path
    assert_equal({"channel" => channel.id, "token" => channel.contest_token}, Rack::Utils.parse_query(uri.query))
    assert_includes owner_mail.text_part.body.decoded, link

    internal_mails = deliveries_to(internal_email)
    assert_equal 1, internal_mails.length
    internal_mail = internal_mails.first
    assert_equal "<Internal> #{I18n.t("publisher_mailer.channel_contested.subject")}", internal_mail.subject
    assert_equal [owner.email], internal_mail.reply_to
    assert_email_body_matches(matcher: /\{redacted\}/, email: internal_mail)
    %w[html text].each do |part|
      refute_includes internal_mail.send(:"#{part}_part").body.decoded, channel.contest_token, "internal #{part} email leaks the contest token"
    end

    refute_includes ActionMailer::Base.deliveries.flat_map(&:to), contester.email
  end

  test "confirming from the emailed link cancels the transfer and sends the rejection emails" do
    contest_channel
    link = reject_link_in(deliveries_to(owner.email).first)
    ActionMailer::Base.deliveries.clear

    click(link)

    assert_response :ok
    channel.reload
    assert_nil channel.contested_by_channel_id
    assert_nil channel.contest_token
    assert_nil channel.contest_timesout_at
    assert channel.verified?
    assert_equal owner, channel.publisher
    refute Channel.exists?(contested_by_channel.id), "contesting channel should be deleted"

    channel_name = channel.publication_title
    mails = ActionMailer::Base.deliveries
    assert_equal 4, mails.length

    primary = deliveries_to(owner.email)
    assert_equal [I18n.t("publisher_mailer.channel_transfer_rejected_primary.subject", channel_name: channel_name)], primary.map(&:subject)

    secondary = deliveries_to(contester.email)
    assert_equal [I18n.t("publisher_mailer.channel_transfer_rejected_secondary.subject", channel_name: channel_name)], secondary.map(&:subject)

    internal = deliveries_to(internal_email)
    assert_equal 2, internal.length
    assert internal.all? { |mail| mail.subject.start_with?("<Internal>") }
    assert_equal [[contester.email], [owner.email]].sort, internal.map(&:reply_to).sort
  end

  test "a scanner or prefetcher loading the page does not cancel the transfer" do
    contest_channel
    link = reject_link_in(deliveries_to(owner.email).first)
    ActionMailer::Base.deliveries.clear

    perform_enqueued_jobs do
      3.times { open_page(link) }
      head api_path_for_link(link)
    end

    assert_contest_intact
    assert_empty ActionMailer::Base.deliveries
  end

  test "the CSRF cookie set by the page's GET lets the signed-out owner POST, and nothing else does" do
    original_forgery_protection = Api::Nextv1::ChannelTransferController.allow_forgery_protection
    Api::Nextv1::ChannelTransferController.allow_forgery_protection = true
    contest_channel

    assert_raises(ActionController::InvalidAuthenticityToken) do
      post api_path(channel.id, channel.contest_token)
    end
    assert_contest_intact

    get api_path(channel.id, channel.contest_token)
    csrf_token = cookies["CSRF-TOKEN"]
    assert csrf_token.present?

    post api_path(channel.id, channel.contest_token), headers: {"X-CSRF-Token" => csrf_token}
    assert_response :ok
    assert_nil channel.reload.contest_token
  ensure
    Api::Nextv1::ChannelTransferController.allow_forgery_protection = original_forgery_protection
  end

  test "a transfer cancelled from the emailed link is not completed after the contest times out" do
    contest_channel
    click(reject_link_in(deliveries_to(owner.email).first))
    ActionMailer::Base.deliveries.clear

    travel(Channel::CONTEST_TIMEOUT + 1.day) do
      assert_no_enqueued_jobs(only: Channels::ApproveChannelTransferJob) do
        Channels::TransferChannelsJob.perform_now
      end
    end

    channel.reload
    assert channel.verified?
    assert_equal owner, channel.publisher
    assert_empty ActionMailer::Base.deliveries
  end

  test "an unrejected contest is transferred after the timeout and the emailed link stops working" do
    contest_channel
    link = reject_link_in(deliveries_to(owner.email).first)
    channel_name = channel.publication_title
    ActionMailer::Base.deliveries.clear

    travel(Channel::CONTEST_TIMEOUT + 1.day) { run_scheduled_transfers }

    refute Channel.exists?(channel.id), "original channel should be removed after transfer"
    assert contested_by_channel.reload.verified?
    assert_equal [I18n.t("publisher_mailer.channel_transfer_approved_primary.subject", channel_name: channel_name)],
      deliveries_to(owner.email).map(&:subject)
    assert_equal [I18n.t("publisher_mailer.channel_transfer_approved_secondary.subject", channel_name: contested_by_channel.publication_title)],
      deliveries_to(contester.email).map(&:subject)
    ActionMailer::Base.deliveries.clear

    click(link)

    assert_response :not_found
    assert contested_by_channel.reload.verified?
    assert_empty ActionMailer::Base.deliveries
  end

  test "the emailed link only works once" do
    contest_channel
    link = reject_link_in(deliveries_to(owner.email).first)
    click(link)
    assert_response :ok
    ActionMailer::Base.deliveries.clear

    click(link)

    assert_response :not_found
    assert_empty ActionMailer::Base.deliveries
  end

  test "a contest token for a different channel does not cancel the transfer" do
    contest_channel
    token = channel.contest_token

    post_with_csrf(api_path(channels(:verified).id, token))

    assert_response :not_found
    assert_contest_intact
    assert_equal token, channel.contest_token
  end
end
