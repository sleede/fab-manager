# frozen_string_literal: true

require 'test_helper'

class ResourceDescriptionsTest < ActionDispatch::IntegrationTest
  RICH = '<h3>Workshop</h3><p>Café &amp; tools <strong>today</strong></p>' \
         '<ul><li><a href="/help?x=1&amp;y=2" target="_blank">Help</a></li></ul>' \
         '<img src="/uploads/workshop.png" alt="Workshop" title="Photo">'
  # Inert markers exercise the policy without running a script.
  UNWANTED = '<p onclick="void 0" style="color:red" ng-click="noop()">Marker</p>' \
             '<script type="application/json">{}</script><iframe title="fixture"></iframe>' \
             '<a href="javascript:void(0)">Unsupported</a><img src="data:text/plain,fixture">'
  # Video player inserted by the former editor option, and the link that replaces it.
  PLAYER = '<div class="fab-text-editor-video"><iframe src="https://player.example.test/embed/1" frameborder="0" ' \
           'allowfullscreen="true"></iframe></div>'
  PLAYER_LINK = '<div><a href="https://player.example.test/embed/1" target="_blank" rel="noopener noreferrer">' \
                'https://player.example.test/embed/1</a></div>'

  [Machine, Space, Event, Training].each do |model|
    test "#{model} sanitizes API writes and legacy reads and preserves an edited description" do
      login_as(users(:user1), scope: :user)
      key = model.model_name.param_key
      collection = "/api/#{model.model_name.route_key}"
      attributes = attributes_for_resource(model)
      post collection, params: { key => attributes.merge(description: RICH + UNWANTED) }, as: :json
      assert_response :created
      record = model.find(response.parsed_body.fetch('id'))
      path = "#{collection}/#{record.id}"
      canonical = response.parsed_body.fetch('description')
      assert_rich_description(canonical)
      assert_equal canonical, stored_description(record)

      put path, params: { key => attributes.merge(description: "#{RICH}#{UNWANTED}<p>Updated</p>") }, as: :json
      assert_response :ok
      assert_equal "#{canonical}<p>Updated</p>", stored_description(record)

      legacy = "#{RICH}#{UNWANTED}#{PLAYER}<p>Legacy</p>"
      record.update_column(:description, legacy) # rubocop:disable Rails/SkipsModelValidations -- simulate a pre-deployment row
      get path, as: :json
      assert_response :ok
      editable = response.parsed_body.fetch('description')
      assert_equal "#{canonical}#{PLAYER_LINK}<p>Legacy</p>", editable
      assert_equal legacy, stored_description(record)

      edited = "#{editable}<p>Edited &amp; saved</p>"
      put path, params: { key => attributes.merge(description: edited) }, as: :json
      assert_response :ok
      get path, as: :json
      assert_response :ok
      assert_equal edited, response.parsed_body.fetch('description')
      assert_equal edited, stored_description(record)
    end
  end

  private

  def stored_description(record)
    record.reload.read_attribute_before_type_cast(:description)
  end

  def attributes_for_resource(model)
    case model.name
    when 'Machine' then { name: 'Workshop machine', machine_category_id: 1, spec: 'Test' }
    when 'Space' then { name: 'Workshop space', default_places: 6 }
    when 'Training' then { name: 'Workshop training', nb_total_places: 10, public_page: true }
    when 'Event'
      day = 1.week.from_now.utc
      { title: 'Workshop event', start_date: day, end_date: day, start_time: day.change(hour: 14), end_time: day.change(hour: 17),
        category_id: Category.first.id, event_type: 'standard', amount: 0 }
    end
  end

  def assert_rich_description(html)
    fragment = Nokogiri::HTML5.fragment(html)
    assert_empty fragment.css('script, iframe, [onclick], [style], [ng-click]')
    assert_equal 'Café & tools today', fragment.at_css('p').text
    assert_equal 'today', fragment.at_css('p strong').text
    link = fragment.at_css('ul li a')
    assert_equal '/help?x=1&y=2', link['href']
    assert_equal '_blank', link['target']
    assert_includes link['rel'].to_s.split, 'noopener'
    assert_equal ['/uploads/workshop.png'], fragment.css('img[src]').pluck('src')
    assert_equal 'Workshop', fragment.at_css('img')['alt']
    assert_nil fragment.css('a').last['href']
  end
end
