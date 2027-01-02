import { MigrationInterface, QueryRunner } from 'typeorm';

export class AddScoutFieldsToBattleLogs1723000000002 implements MigrationInterface {
  name = 'AddScoutFieldsToBattleLogs1723000000002';

  public async up(queryRunner: QueryRunner): Promise<void> {
    await queryRunner.query(`
      ALTER TABLE "battle_logs"
      ADD COLUMN IF NOT EXISTS "minCount" integer,
      ADD COLUMN IF NOT EXISTS "maxCount" integer,
      ADD COLUMN IF NOT EXISTS "errorMarginPercent" integer,
      ADD COLUMN IF NOT EXISTS "burnedSupportCount" integer,
      ADD COLUMN IF NOT EXISTS "revealedComposition" jsonb
    `);
  }

  public async down(queryRunner: QueryRunner): Promise<void> {
    await queryRunner.query(`
      ALTER TABLE "battle_logs"
      DROP COLUMN IF EXISTS "minCount",
      DROP COLUMN IF EXISTS "maxCount",
      DROP COLUMN IF EXISTS "errorMarginPercent",
      DROP COLUMN IF EXISTS "burnedSupportCount",
      DROP COLUMN IF EXISTS "revealedComposition"
    `);
  }
}