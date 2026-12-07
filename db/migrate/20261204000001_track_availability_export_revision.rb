# frozen_string_literal: true

# Record committed changes to the data read by the availability workbook.
class TrackAvailabilityExportRevision < ActiveRecord::Migration[7.0]
  SOURCES = {
    availabilities: %w[available_type start_at end_at slot_duration nb_total_places],
    slots: %w[availability_id start_at],
    slots_reservations: %w[slot_id reservation_id canceled_at],
    reservations: %w[reservable_type reservable_id nb_reserve_places],
    machines_availabilities: %w[availability_id machine_id],
    trainings_availabilities: %w[availability_id training_id],
    spaces_availabilities: %w[availability_id space_id],
    machines: %w[name],
    trainings: %w[name],
    spaces: %w[name],
    events: %w[availability_id title],
    settings: %w[name],
    history_values: %w[setting_id value created_at]
  }.freeze

  def up
    change_table :exports, bulk: true do |t|
      t.bigint :availability_revision
      t.datetime :availability_generated_at
    end
    create_table :availability_export_revisions, id: false do |t| # rubocop:disable Rails/CreateTableWithTimestamps
      t.integer :id, primary_key: true
      t.bigint :revision, default: 0, null: false
    end

    create_revision_function
    SOURCES.each do |table, columns|
      # Defer the shared row lock to commit, after changes to business records.
      execute <<~SQL.squish
        CREATE CONSTRAINT TRIGGER availability_export_changed
        AFTER INSERT OR DELETE OR UPDATE OF #{columns.join(', ')} ON #{table}
        DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
        EXECUTE PROCEDURE advance_availability_export_revision()
      SQL
      execute <<~SQL.squish
        CREATE TRIGGER availability_export_truncated AFTER TRUNCATE ON #{table}
        FOR EACH STATEMENT EXECUTE PROCEDURE advance_availability_export_revision()
      SQL
    end
  end

  def down
    SOURCES.each_key do |table|
      execute "DROP TRIGGER availability_export_changed ON #{table}"
      execute "DROP TRIGGER availability_export_truncated ON #{table}"
    end
    execute 'DROP FUNCTION advance_availability_export_revision()'
    drop_table :availability_export_revisions
    change_table :exports, bulk: true do |t|
      t.remove :availability_generated_at, :availability_revision
    end
  end

  private

  def create_revision_function
    execute <<~SQL # rubocop:disable Rails/SquishedSQLHeredocs -- Preserve SQL comments in the function body.
      CREATE FUNCTION advance_availability_export_revision() RETURNS trigger AS $$
      BEGIN
        IF TG_OP <> 'TRUNCATE' THEN
          IF TG_TABLE_NAME = 'settings' THEN
            IF NOT (
              (TG_OP <> 'DELETE' AND NEW.name IN ('slot_duration', 'spaces_module', 'main_color')) OR
              (TG_OP <> 'INSERT' AND OLD.name IN ('slot_duration', 'spaces_module', 'main_color'))
            ) THEN
              RETURN NULL;
            END IF;
          ELSIF TG_TABLE_NAME = 'history_values' THEN
            IF NOT EXISTS (
              SELECT 1 FROM settings
              WHERE name IN ('slot_duration', 'spaces_module', 'main_color')
              AND ((TG_OP <> 'DELETE' AND id = NEW.setting_id) OR (TG_OP <> 'INSERT' AND id = OLD.setting_id))
            ) THEN
              RETURN NULL;
            END IF;
          END IF;
        END IF;

        -- Deferred triggers in one commit share a statement timestamp. Update the
        -- revision row only once, even when many rows or input tables changed.
        IF current_setting('fabmanager.availability_export_statement', true) = statement_timestamp()::text THEN
          RETURN NULL;
        END IF;
        PERFORM set_config('fabmanager.availability_export_statement', statement_timestamp()::text, true);

        INSERT INTO availability_export_revisions (id, revision) VALUES (1, 1)
        ON CONFLICT (id) DO UPDATE SET revision = availability_export_revisions.revision + 1;
        RETURN NULL;
      END;
      $$ LANGUAGE plpgsql;
    SQL
  end
end
