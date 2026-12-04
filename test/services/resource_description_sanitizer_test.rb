# frozen_string_literal: true

require 'test_helper'

class ResourceDescriptionSanitizerTest < ActiveSupport::TestCase
  test 'preserves authoring links and images with attributes specific to their elements' do
    html = '<ol start="3"><li><a href="mailto:help@example.test" src="/ignored">Email</a>' \
           '<a href="tel:123" target="_blank" rel="opener">Call</a></li></ol>' \
           '<img src="https://example.test/photo.png" alt="Photo" href="/ignored">' \
           '<img src="mailto:help@example.test"><p title="unused">Text</p>'
    clean = ResourceDescriptionSanitizer.clean(html)
    fragment = Nokogiri::HTML5.fragment(clean)
    assert_equal '3', fragment.at_css('ol')['start']
    assert_equal %w[mailto:help@example.test tel:123], fragment.css('li a').pluck('href')
    assert_equal 'noopener noreferrer', fragment.css('a').last['rel']
    assert_equal ['https://example.test/photo.png'], fragment.css('img').pluck('src')
    assert_empty fragment.css('a[src], img[href], p[title]')
    assert_equal clean, ResourceDescriptionSanitizer.clean(clean)
  end

  test 'a link may only open a new tab, and that tab cannot reach its opener' do
    html = %w[_self _top _parent workshop].map { |target| "<a href=\"/help\" target=\"#{target}\">#{target}</a>" }.join
    fragment = Nokogiri::HTML5.fragment(ResourceDescriptionSanitizer.clean(html))
    assert_equal 4, fragment.css('a[href="/help"]').size
    assert_empty fragment.css('a[target], a[rel]')
  end

  test 'removes embedded documents and foreign markup while preserving adjacent text' do
    html = '<p>Before</p><object><p>Object fallback</p></object><style>p { color: red }</style>' \
           '<svg><title>SVG fixture</title></svg><math><mi>x</mi></math><p>After</p>'
    assert_equal '<p>Before</p><p>After</p>', ResourceDescriptionSanitizer.clean(html)
  end

  test 'replaces an embedded video player with an ordinary link to its address' do
    editor = '<div class="fab-text-editor-video"><iframe src="https://www.youtube.com/embed/fixture" frameborder="0" ' \
             'allowfullscreen="true" onload="void 0"></iframe></div>'
    clean = ResourceDescriptionSanitizer.clean(editor)
    assert_equal '<div><a href="https://www.youtube.com/embed/fixture" target="_blank" rel="noopener noreferrer">' \
                 'https://www.youtube.com/embed/fixture</a></div>', clean
    assert_equal clean, ResourceDescriptionSanitizer.clean(clean)

    relative = ResourceDescriptionSanitizer.clean('<p><iframe src="//player.example.test/video/1"></iframe></p>')
    assert_equal '//player.example.test/video/1', Nokogiri::HTML5.fragment(relative).at_css('p > a')['href']
    quoted = ResourceDescriptionSanitizer.clean('<iframe src="https://player.example.test/?q=&quot;&lt;b&gt; c"></iframe>')
    assert_empty Nokogiri::HTML5.fragment(quoted).css('b')
    assert_equal quoted, ResourceDescriptionSanitizer.clean(quoted)
    nested = ResourceDescriptionSanitizer.clean('<a href="/help"><iframe src="https://player.example.test/1"></iframe></a>')
    assert_equal '<a href="/help">https://player.example.test/1</a>', nested

    ['', 'javascript:void(0)', 'data:text/html,fixture', 'mailto:help@example.test'].each do |source|
      assert_equal '<p>Text</p>', ResourceDescriptionSanitizer.clean("<p>Text<iframe src=\"#{source}\">fallback</iframe></p>"), source
    end
  end

  test 'Unicode spaces and invisible characters cannot hide a link scheme' do
    ["\u2028", "\u00a0", "\ufeff", "\u200b"].each do |hidden|
      fragment = Nokogiri::HTML5.fragment(ResourceDescriptionSanitizer.clean("<a href=\"#{hidden}javascript:void(0)\">Link</a>" \
                                                                             "<img src=\"java#{hidden}script:void(0)\">"))
      assert_nil fragment.at_css('a')['href'], hidden.inspect
      assert_empty fragment.css('img'), hidden.inspect
    end
    image = Nokogiri::HTML5.fragment(ResourceDescriptionSanitizer.clean('<img src="/uploads/workshop photo.png" alt="Photo">'))
    assert_equal '/uploads/workshop%20photo.png', image.at_css('img')['src']
  end

  test 'keeps descriptions beyond the HTML5 nesting limit readable as literal text' do
    html = "#{'<div>' * 600}Workshop &amp; tools#{'</div>' * 600}"
    clean = ResourceDescriptionSanitizer.clean(html)
    fragment = Nokogiri::HTML5.fragment(clean)
    assert_empty fragment.css('*')
    assert_equal html, fragment.text
    assert_equal clean, ResourceDescriptionSanitizer.clean(clean)
  end

  test 'preserves empty descriptions and the usual string conversion of scalar fields' do
    assert_nil ResourceDescriptionSanitizer.clean(nil)
    assert_equal '', ResourceDescriptionSanitizer.clean('')
    assert_equal '42', ResourceDescriptionSanitizer.clean(42)
  end
end
