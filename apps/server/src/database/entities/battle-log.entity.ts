import { Column, Entity, Index, PrimaryColumn } from 'typeorm';

@Entity('battle_logs')
@Index('idx_user_id_timestamp', { synchronize: false })
export class BattleLogEntity {
  @PrimaryColumn('uuid')
  id!: string;

  @Column('uuid')
  userId!: string;

  @Column('text')
  type!: 'ATTACK' | 'SCOUT';

  @Column('text')
  h3Index!: string;

  @Column('text')
  result!: 'VICTORY' | 'DEFEAT' | 'SUCCESS' | 'JAMMED' | 'ESTIMATE' | 'EXACT';

  @Column('integer', { nullable: true })
  myDead!: number | null;

  @Column('integer', { nullable: true })
  mySurvivors!: number | null;

  @Column('integer', { nullable: true })
  revealedBs!: number | null;

  @Column('integer', { nullable: true })
  revealedCount!: number | null;

  @Column('integer', { nullable: true })
  minCount!: number | null;

  @Column('integer', { nullable: true })
  maxCount!: number | null;

  @Column('integer', { nullable: true })
  errorMarginPercent!: number | null;

  @Column('integer', { nullable: true })
  burnedSupportCount!: number | null;

  @Column('jsonb', { nullable: true })
  revealedComposition!: Array<{ type: string; count: number }> | null;

  @Column('timestamp', { default: () => 'CURRENT_TIMESTAMP' })
  timestamp!: Date;
}