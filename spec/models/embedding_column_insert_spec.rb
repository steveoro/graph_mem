# frozen_string_literal: true

require "rails_helper"

# 1.98.0 (step 4): a model INSERT leaves `embedding` out (EmbeddingColumn). db/structure.sql gives the
# column a zero-vector DEFAULT, but an install created before that DEFAULT existed has the column NOT
# NULL with no default and only the BEFORE INSERT trigger. MariaDB lets a BEFORE trigger set a NOT NULL
# column that has no default, so the INSERT still succeeds there. This runs on a scratch table shaped
# like that install, so CI checks it on its own MariaDB minor (the one production runs).
RSpec.describe "An INSERT that leaves the embedding column out" do
  self.use_transactional_tests = false # DDL commits implicitly

  let(:connection) { ActiveRecord::Base.connection }
  let(:table) { "gm_spec_embedding_no_default" }

  after do
    connection.execute("DROP TRIGGER IF EXISTS #{table}_bi")
    connection.execute("DROP TABLE IF EXISTS #{table}")
  end

  it "succeeds on a column with no default when the BEFORE INSERT trigger fills it, as on an older install" do
    connection.execute("CREATE TABLE #{table} (id BIGINT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(40) NOT NULL, embedding VECTOR(768) NOT NULL)")
    connection.execute("CREATE TRIGGER #{table}_bi BEFORE INSERT ON #{table} FOR EACH ROW " \
                       "SET NEW.embedding = IFNULL(NEW.embedding, VEC_FromText(CONCAT('[', REPEAT('0,', 767), '0]')))")
    expect(connection.select_rows("SHOW CREATE TABLE #{table}").first.last).not_to match(/`embedding`[^\n]*DEFAULT/)

    connection.execute("INSERT INTO #{table} (name) VALUES ('SynthEntity1')")

    expect(connection.select_value("SELECT embedding FROM #{table} WHERE name = 'SynthEntity1'").to_s.unpack("e*")).to eq(Array.new(768, 0.0))
  end
end
