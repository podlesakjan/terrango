import { MigrationInterface, QueryRunner } from 'typeorm';

export class AddRevealedCountToBattleLogs1723000000001 implements MigrationInterface {
  name = 'AddRevealedCountToBattleLogs1723000000001';

  public async up(queryRunner: QueryRunner): Promise<void> {
    await queryRunner.query(`
      ALTER TABLE "battle_logs"
      ADD COLUMN IF NOT EXISTS "revealedCount" integer
    `);
  }

  public async down(queryRunner: QueryRunner): Promise<void> {
    await queryRunner.query(`
      ALTER TABLE "battle_logs"
      DROP COLUMN IF EXISTS "revealedCount"
    `);
  }
}
