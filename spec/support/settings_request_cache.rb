# frozen_string_literal: true

# rails-settings-cached keeps the settings of a request in a cache its middleware switches on, and off again only when
# the request doesn't raise. After a request spec that ends in an exception (a 404, a missing CSRF token) it stays on
# for the thread, and later examples read a setting that was deleted since. Each example starts with it off and empty.
RSpec.configure do |config|
  config.before do
    RailsSettings::RequestCache.disable!
    RailsSettings::RequestCache.reset
  end
end
