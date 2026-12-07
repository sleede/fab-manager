# frozen_string_literal: true

# The rich-text contract for machine, space, training and event descriptions.
class ResourceDescriptionSanitizer < Rails::HTML::PermitScrubber
  ATTRIBUTES = { 'a' => %w[href target], 'img' => %w[src alt title], 'ol' => %w[start] }.freeze
  PRUNED = %w[script style iframe object embed template noscript].freeze

  def self.clean(html)
    return if html.nil?

    text = html.to_s
    Rails::HTML5::SafeListSanitizer.new.sanitize(text, scrubber: new)
  rescue ArgumentError
    # Preserve unparseable legacy descriptions as literal text within the HTML5 parser limits.
    Nokogiri::XML::Text.new(text, Nokogiri::HTML5::Document.new).to_html
  end

  def initialize
    super
    self.tags = %w[p div span br hr h1 h2 h3 h4 h5 h6 ul ol li blockquote pre code b strong i em u s strike a img]
    self.attributes = ATTRIBUTES.values.flatten
  end

  protected

  def allowed_node?(node)
    !node.namespace && super
  end

  def scrub_node(node)
    return keep_player_address(node) if node.name == 'iframe' && !node.namespace
    return node.remove if PRUNED.include?(node.name)

    super
  end

  def scrub_attribute(node, attr)
    return attr.remove unless ATTRIBUTES.fetch(node.name, []).include?(attr.name) && !attr.namespace
    return attr.remove if %w[href src].include?(attr.name) && !allowed_url?(attr.value, node.name)
    return attr.remove if attr.name == 'target' && attr.value != '_blank'

    super
  end

  def scrub_attributes(node)
    super
    node['rel'] = 'noopener noreferrer' if node.name == 'a' && node['href'] && node['target'] == '_blank'
    node.remove if node.name == 'img' && !node['src']
  end

  private

  # Descriptions written before this policy may embed a video player. The player is not kept,
  # but its address stays available as an ordinary link instead of disappearing on the next edit.
  def keep_player_address(node)
    source = node['src'].to_s.strip
    return node.remove unless allowed_url?(source, 'img')
    return node.replace(node.document.create_text_node(source)) if node.ancestors('a').any?

    link = node.document.create_element('a', source, 'href' => source, 'target' => '_blank')
    scrub_attributes(link)
    node.replace(link)
  end

  def allowed_url?(value, tag)
    return false if value.blank? || value.match?(/[[:cntrl:]\\]/)

    # Some readers ignore Unicode spaces and invisible characters, so they cannot hide a scheme.
    scheme = value.gsub(/[[:space:]\p{Cf}]/, '')[/\A([a-z][a-z0-9+.\-]*):/i, 1]&.downcase
    scheme.nil? || %w[http https].include?(scheme) || (tag == 'a' && %w[mailto tel].include?(scheme))
  end
end
