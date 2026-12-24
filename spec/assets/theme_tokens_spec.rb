# frozen_string_literal: true

require "rails_helper"

# The color tokens (@theme in app/assets/tailwind/application.css) hold a light and a dark value each,
# as light-dark(light, dark). Every other rule reads a token, so checking the tokens' contrast here
# covers the pages in both themes.
RSpec.describe "Theme tokens" do
  stylesheets = Rails.root.glob("app/assets/{stylesheets,tailwind}/**/*.css")
  without_comments = ->(css) { css.gsub(%r{/\*.*?\*/}m) { |comment| "\n" * comment.count("\n") } }
  theme = without_comments.call(Rails.root.join("app/assets/tailwind/application.css").read)[/@theme \{.*?^\}/m]
  tokens = theme.scan(/--color-ui-([a-z-]+):\s*([^;]+);/).to_h

  hex = /#\h{6}/
  colors = tokens.filter_map do |name, value|
    pair = value.match(/\Alight-dark\((#{hex}), (#{hex})\)\z/)
    [ name, { light: pair[1], dark: pair[2] } ] if pair
  end.to_h

  # WCAG 2 contrast ratio of two #rrggbb colors, 1.0 to 21.0.
  contrast = lambda do |one, other|
    luminance = [ one, other ].map do |color|
      channels = color.delete("#").scan(/../).map { |part| part.hex / 255.0 }
      linear = channels.map { |c| c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055)**2.4 }
      linear.zip([ 0.2126, 0.7152, 0.0722 ]).sum { |value, weight| value * weight }
    end
    (luminance.max + 0.05) / (luminance.min + 0.05)
  end

  # Text token => the surfaces it is drawn on. on-fill is the text on a filled button and on a canvas node.
  text_on = {
    "text" => %w[bg surface surface-muted accent-soft ok-soft warn-soft danger-soft],
    "text-muted" => %w[bg surface surface-muted accent-soft],
    "accent" => %w[bg surface surface-muted],
    "accent-strong" => %w[bg surface surface-muted accent-soft],
    "ok" => %w[surface ok-soft],
    "warn" => %w[surface warn-soft],
    "danger" => %w[surface surface-muted danger-soft],
    "on-fill" => %w[accent accent-strong danger warn text-muted],
    "surface" => %w[text]
  }

  it "gives every token a light and a dark value" do
    expect(tokens.keys).to include(*text_on.keys, *text_on.values.flatten)
    single = tokens.reject { |_, value| value.start_with?("light-dark(") }

    expect(single).to be_empty
  end

  text_on.each do |text, surfaces|
    surfaces.each do |surface|
      %i[light dark].each do |mode|
        it "reads #{text} on #{surface} at 4.5:1 or more in the #{mode} theme" do
          expect(contrast.call(colors.fetch(text)[mode], colors.fetch(surface)[mode])).to be >= 4.5
        end
      end
    end
  end

  it "keeps the raw colors in the tokens" do
    raw = /#\h{3,8}\b|\b(?:rgb|hsl)a?\(|(?<![\w-])(?:white|black)(?![\w-])/
    found = stylesheets.flat_map do |file|
      css = without_comments.call(file.read)
      css = css.sub(theme) { |block| "\n" * block.count("\n") }
      css.lines.each_with_index.filter_map { |line, index| "#{file.basename}:#{index + 1} #{line.strip}" if line.match?(raw) }
    end

    expect(found).to be_empty
  end

  it "uses no color utility outside the tokens in the views" do
    utility = /\b(?:bg|text|border|ring|divide|fill|stroke)-(?:white|black|(?:gray|slate|zinc|red|green|blue|yellow|amber|orange|indigo)-\d{2,3})\b/
    found = Rails.root.glob("app/{views,helpers,javascript}/**/*.{haml,erb,rb,js}").select { |file| file.read.match?(utility) }

    expect(found.map { |file| file.relative_path_from(Rails.root).to_s }).to be_empty
  end
end
