# frozen_string_literal: true

# NULL retains the original UTC selection and footprint of existing closures.
class AddBoundaryTimeZoneToAccountingPeriods < ActiveRecord::Migration[7.0]
  def up
    add_column :accounting_periods, :boundary_time_zone, :string
    execute <<~SQL.squish
      CREATE RULE accounting_periods_zone_protect AS ON UPDATE TO accounting_periods
      WHERE NEW.boundary_time_zone IS DISTINCT FROM OLD.boundary_time_zone DO INSTEAD NOTHING
    SQL
  end

  def down
    if connection.select_value('SELECT 1 FROM accounting_periods WHERE boundary_time_zone IS NOT NULL LIMIT 1')
      raise ActiveRecord::IrreversibleMigration, 'Existing closures use the stored accounting time zone'
    end

    execute 'DROP RULE IF EXISTS accounting_periods_zone_protect ON accounting_periods'
    remove_column :accounting_periods, :boundary_time_zone
  end
end
