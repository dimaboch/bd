BEGIN;

ALTER TABLE legal_entity ADD COLUMN IF NOT EXISTS inn VARCHAR(10);
CREATE UNIQUE INDEX IF NOT EXISTS legal_entity_inn_unique ON legal_entity (inn);
CREATE UNIQUE INDEX IF NOT EXISTS renter_passport_unique ON renter (passport_data);
CREATE UNIQUE INDEX IF NOT EXISTS renter_license_unique ON renter (license);

COMMIT;
