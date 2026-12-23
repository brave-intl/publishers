# typed: ignore

# Static pages
class StaticController < ApplicationController
  include PublishersHelper

  before_action :redirect_if_current_publisher, only: :index

  def index
    @verified_channels_count = Rails.cache.fetch("channel_count", expires_in: 1.hour) do
      Channel.verified.count
    end
  end

  private

  def redirect_if_current_publisher
    return if !current_publisher || current_publisher.deleted?
    redirect_to publisher_next_step_path(current_publisher)
  end
end
