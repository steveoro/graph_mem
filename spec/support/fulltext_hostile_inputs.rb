# frozen_string_literal: true

# Hostile search text for the FULLTEXT channels (steps 6b and 6c of docs/plans/done/mariadb-vector-search-plan.md):
# both build their boolean string with FulltextQuery, and each spec runs every input through its own query.
#
#   FulltextHostileInputs::INPUTS.each { |label, text| FulltextQuery.boolean_query(text) }
module FulltextHostileInputs
  # The only shape a boolean string may have: tokens of word characters, each with `*`, `+` when required.
  SAFE_BOOLEAN = /\A\+?[[:word:]]{3,84}\*( \+?[[:word:]]{3,84}\*){0,7}\z/

  INPUTS = {
    "operators" => "+synth -order <cache >ledger (gateway) ~report *builder* \"exact phrase\" @8 order** ++--",
    "operators only" => "+ - < > ( ) ~ * \" @ ++ -- <> () ~* \"\" @@ +-<>()~*\"@",
    "1-2 letter words only" => "a ui gm to x9 ab",
    "stopwords only" => "the for with this that from about",
    "a proximity search" => "\"synth order\" @3",
    "a distance operator alone" => "@distance @100",
    "quotes and SQL" => "o'brien\\' \" ; DROP TABLE memory_entities; -- ' OR 1=1 #",
    "backslashes and NUL" => "synth\\\\order\\0cache\u0000ledger",
    "a MATCH inside the text" => "') AGAINST('x') OR MATCH(name) AGAINST('",
    "very long" => Array.new(20_000) { |i| "tok#{i}" }.join(" "),
    "one huge word" => "x" * 100_000,
    "non-Latin" => "Città привет 東京駅 مرحبا Ελλάδα",
    "full-width operators" => "＋synth －order （cache） ＊",
    "emoji and symbols" => "synth 🚀🚀🚀 order ™®© ∑∏∫",
    "invalid UTF-8" => (+"synth \xff\xfe order \xc3").force_encoding(Encoding::UTF_8),
    "binary" => (+"synth\xe9order caf\xe9").force_encoding(Encoding::BINARY),
    "nil" => nil
  }.freeze
end
