class Api::Nextv1::ContributionPageController < Api::Nextv1::BaseController
  include PublishersHelper
  include ActiveStorage::SetCurrent

  MAX_IMAGE_SIZE = 10_000_000

  def index
    channel_list = current_publisher.channels.as_json(only: [:id, :details_type],
      include: {
        details: {only: [], methods: [:url, :publication_title]}
      })
    render(json: channel_list)
  end

  def show
    current_channel = current_publisher.channels.find(params[:id])

    SiteBanner.new_helper(current_publisher.id, current_channel.id) if !current_channel.site_banner

    channel_data = format_channel_data(current_channel.reload)
    render(json: channel_data)
  end

  def update
    begin
      current_channel = current_publisher.channels.find(params[:id])
      site_banner = current_channel.site_banner
    rescue ActiveRecord::RecordNotFound
      return render json: {}, status: 404
    end

    unless current_channel.verified?
      return render json: {errors: "channel must be verified before customizing the contribution page"}, status: :unprocessable_entity
    end

    permitted_params = params.permit(
      :contribution_page,
      :publicName,
      :id,
      :format,
      :description,
      :title,
      :logo,
      :cover,
      socialLinks: [:twitter, :reddit, :vimeo, :youtube, :twitch]
    )

    logo_length = permitted_params[:logo]&.length || 0
    cover_length = permitted_params[:cover]&.length || 0

    if (cover_length > MAX_IMAGE_SIZE) || (logo_length > MAX_IMAGE_SIZE)
      return render(json: {errors: I18n.t("banner.upload_too_big")}, status: 400)
    end

    # Validate and re-encode images before changing anything, so a bad upload leaves the banner untouched.
    begin
      logo = ContributionPageImage.from_data_uri(permitted_params[:logo]) if permitted_params[:logo]
      cover = ContributionPageImage.from_data_uri(permitted_params[:cover]) if permitted_params[:cover]
    rescue ContributionPageImage::InvalidImageError => e
      LogException.perform(e, publisher: current_publisher, expected: true)
      message_key = e.is_a?(ContributionPageImage::UnsupportedAnimationError) ? "banner.animated_png_unsupported" : "banner.invalid_image"
      return render(json: {errors: I18n.t(message_key)}, status: 400)
    end

    begin
      # don't erase old data, particularly other social links stored in the existing json string
      new_data = site_banner.read_only_react_property.deep_merge(permitted_params.except(:logo, :cover).to_hash.transform_keys(&:to_sym))
      # the 'sanatize' method in the update helper doesn't handle ruby hashes well
      site_banner.update_helper(new_data[:title], new_data[:description], new_data[:socialLinks].to_json)

      if logo
        site_banner.logo.attach(logo)
        site_banner.save!
      end

      if cover
        site_banner.background_image.attach(cover)
        site_banner.save!
      end
      site_banner.reload

      if permitted_params[:publicName]
        current_channel.update(public_name: permitted_params[:publicName])
      end

      if current_channel.errors.empty?
        channel_data = format_channel_data(current_channel)
        render(json: channel_data, status: 200)
      else
        render(json: {errors: current_channel.errors}, status: 400)
      end
    rescue => e
      LogException.perform(e, publisher: current_publisher)
      render(json: {errors: "channel banner could not be updated"}, status: 400)
    end
  end

  def destroy_attachment
    begin
      current_channel = current_publisher.channels.find(params[:id])
      site_banner = current_channel.site_banner
    rescue ActiveRecord::RecordNotFound
      return render json: {}, status: 404
    end

    permitted_params = params.permit(:logo, :cover)

    site_banner.logo.purge if permitted_params[:logo] && site_banner.logo.attached?
    site_banner.background_image.purge if permitted_params[:cover] && site_banner.background_image.attached?

    channel_data = format_channel_data(current_channel.reload)
    render(json: channel_data)
  end

  private

  def format_channel_data(channel)
    channel.as_json(only: [:details_type, :id, :public_identifier, :public_name, :public_name_changed_at],
      include: {
        details: {only: [], methods: [:url, :publication_title]},
        site_banner: {only: [], methods: [:read_only_react_property]}
      })
  end
end
