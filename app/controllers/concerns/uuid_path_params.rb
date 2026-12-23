# Rejects requests whose :id or :*_id path params aren't UUIDs, so a malformed id can't fall through to an action
# that ignores it.
module UuidPathParams
  extend ActiveSupport::Concern

  UUID_FORMAT = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  included do
    class_attribute :non_uuid_path_params, instance_writer: false, default: [].freeze
    prepend_before_action :require_uuid_path_params
  end

  class_methods do
    def allow_non_uuid_path_params(*names)
      self.non_uuid_path_params = (non_uuid_path_params + names.map(&:to_s)).freeze
    end
  end

  private

  def require_uuid_path_params
    invalid = request.path_parameters.any? do |name, value|
      name = name.to_s
      (name == "id" || name.end_with?("_id")) &&
        !non_uuid_path_params.include?(name) &&
        !UUID_FORMAT.match?(value.to_s)
    end

    head(:not_found) if invalid
  end
end
