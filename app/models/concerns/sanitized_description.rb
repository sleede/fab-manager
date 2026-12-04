# frozen_string_literal: true

# Apply the same HTML policy to submitted descriptions and records saved before it existed.
module SanitizedDescription
  def description=(html)
    super(ResourceDescriptionSanitizer.clean(html))
  end

  def description
    ResourceDescriptionSanitizer.clean(super)
  end
end
