export const ENEMY_COLOR = '#E53935';
export const H3_RESOLUTION = 9;
export const HOME_COLOR = '#2196F3';
export const LOCATION_TTL_MS = 5 * 60_000;
export const MAX_SPEED_KMH = 300;

export const SCOUT_COST_SUPPORT = 1;
export const COUNTER_SCOUT_REQUIRED_SUPPORT = 5; // Kept for reference / backward compat
export const OUTPOST_TRANSMISSION_TAX = 0.2;

export const JAMMING_LEVELS = [
  { minRatio: 0.0, level: 0, errorPercent: 0 },
  { minRatio: 0.01, level: 1, errorPercent: 15 },
  { minRatio: 0.11, level: 2, errorPercent: 30 },
  { minRatio: 0.21, level: 3, errorPercent: 45 },
  { minRatio: 0.31, level: 4, errorPercent: 60 },
] as const;

export type SoldierType = 'WARRIOR' | 'SUPPORT';
export type TerritoryType = 'HOME' | 'OUTPOST';
export type GarrisonAction = 'DEPLOY' | 'WITHDRAW';
export type RecruitStatus = 'SUCCESS' | 'SKIPPED';
export type ScoutStatus = 'SUCCESS' | 'JAMMED' | 'ESTIMATE' | 'EXACT';
export type BattleResult = 'VICTORY' | 'DEFEAT';

// Kept for backward compatibility during transition
export type SoldierRarity = 'STANDARD' | 'ADVANCED' | 'PROTOTYPE';
export type SoldierSkill = 'SCOUT' | 'JAMMER' | 'DECOY' | null;

export interface AuthenticatedPlayer {
  id: string;
  nickname: string;
}

export interface PlayerLocation {
  latitude: number;
  longitude: number;
  h3Index: string;
  updatedAt: string;
  isMocked: boolean;
}

export interface PlayerStats {
  biggestBattleBs: number;
  hexesClaimed: number;
  scannedDevices: number;
}

export interface UserState extends AuthenticatedPlayer {
  createdAt: string;
  email: string;
  homeCenterH3Index: string | null;
  lastLocation: PlayerLocation | null;
  providerId: string;
  scannedBluetoothIds: Set<string>;
  stats: PlayerStats;
}

// Aggregated bucket representing counts of identical soldiers
export interface SoldierBucket {
  type: SoldierType;
  count: number;
  // Optional fields kept for backward compatibility with existing clients/data
  rarity?: SoldierRarity;
  skill?: SoldierSkill;
  totalBs?: number;
}

export interface HexRecord {
  changedAt: string;
  garrisonComposition: SoldierBucket[];
  h3Index: string;
  ownerId: string | null;
  territoryId: string | null;
}

export interface TerritoryRecord {
  centerH3Index: string | null;
  createdAt: string;
  hexIndexes: Set<string>;
  id: string;
  name: string;
  ownerId: string;
  representativeH3Index: string;
  type: TerritoryType;
  updatedAt: string;
}

export interface AttackLogEntry {
  h3Index: string;
  id: string;
  myDead: number;
  mySurvivors: number;
  result: BattleResult;
  timestamp: string;
  type: 'ATTACK';
}

export interface ScoutLogEntry {
  burnedSupportCount?: number;
  errorMarginPercent?: number;
  h3Index: string;
  id: string;
  maxCount?: number;
  minCount?: number;
  result: ScoutStatus;
  revealedBs?: number;
  revealedComposition?: SoldierBucket[];
  revealedCount: number;
  timestamp: string;
  type: 'SCOUT';
}

export type BattleLogEntry = AttackLogEntry | ScoutLogEntry;

export interface PendingBattle {
  attackerComposition: SoldierBucket[];
  attackerUserId: string;
  createdAt: string;
  defenderUserId: string;
  id: string;
  targetH3Index: string;
}

export interface MapHexagonView {
  color: string | null;
  hasGarrison: boolean;
  h3Index: string;
  isCenter: boolean;
  ownerName: string | null;
}

export interface ArmyUpdatePayload {
  patrolCount: number;
  reserveBs?: number;
  reserveCount: number;
}

export interface TerritoryUpdatePayload {
  home: {
    centerH3Index: string;
    hexCount: number;
    id: string;
  } | null;
  outposts: Array<{
    hexCount: number;
    id: string;
    name: string;
  }>;
}

export interface RecruitResultPayload {
  bluetoothId: string;
  message: string;
  status: RecruitStatus;
  soldierType?: SoldierType;
}

export interface ScoutResultPayload {
  burnedSupportCount: number;
  composition?: SoldierBucket[];
  effectiveJammingLevel: number;
  errorMarginPercent: number;
  maxCount?: number;
  minCount?: number;
  revealedBs?: number;
  revealedCount: number;
  status: ScoutStatus;
  targetH3Index: string;
}

export interface BattleResultPayload {
  battleId: string;
  h3Index: string;
  myDeadCount: number;
  mySurvivors: SoldierBucket[];
  result: BattleResult;
}

export interface HexGarrisonPayload {
  soldierCount: number;
  composition: SoldierBucket[];
  totalBs?: number;
}

export interface HexDetailFreePayload {
  canOccupy: boolean;
  h3Index: string;
  state: 'FREE';
}

export interface HexDetailOwnedPayload {
  backgroundBonusPercent: number;
  garrison: HexGarrisonPayload;
  h3Index: string;
  isCenter: boolean;
  reserve: SoldierBucket[];
  state: 'OWNED';
  territory: {
    id: string;
    name: string;
    type: TerritoryType;
  };
}

export interface HexJammingInfo {
  hasSupportDefenders: boolean;
  isJammed: boolean;
  jammingLevel: number;
}

export interface HexDetailEnemyPayload {
  canAttack: boolean;
  canScout: boolean;
  fogOfWar: string;
  garrisonCount?: number;
  h3Index: string;
  jamming: HexJammingInfo;
  ownerName: string;
  scoutIntel?: {
    composition?: SoldierBucket[];
    errorMarginPercent?: number;
    maxCount?: number;
    minCount?: number;
    revealedCount?: number;
    status: ScoutStatus;
  };
  state: 'ENEMY';
}

export type HexDetailPayload =
  | HexDetailEnemyPayload
  | HexDetailFreePayload
  | HexDetailOwnedPayload;
