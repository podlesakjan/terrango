export type SoldierType = 'WARRIOR' | 'SUPPORT';
export type SoldierRarity = 'STANDARD' | 'ADVANCED' | 'PROTOTYPE';
export type SoldierSkill = 'SCOUT' | 'JAMMER' | 'DECOY' | null;

export interface SoldierBucket {
  type: SoldierType;
  count: number;
  rarity?: SoldierRarity;
  skill?: SoldierSkill;
  totalBs?: number;
}

export interface MapHexagonView {
  h3Index: string;
  ownerName: string | null;
  color: string | null;
  hasGarrison: boolean;
  isCenter: boolean;
}

export interface HexDetailOwnedPayload {
  state: 'OWNED';
  h3Index: string;
  isCenter: boolean;
  backgroundBonusPercent: number;
  territory: {
    id: string;
    name: string;
    type: 'HOME' | 'OUTPOST';
  };
  garrison: {
    soldierCount: number;
    totalBs?: number;
    composition: SoldierBucket[];
  };
  reserve: SoldierBucket[];
}

export interface HexJammingInfo {
  hasSupportDefenders: boolean;
  isJammed: boolean;
  jammingLevel: number;
}

export interface HexScoutIntel {
  status: 'ESTIMATE' | 'EXACT' | 'SUCCESS' | 'JAMMED';
  minCount?: number;
  maxCount?: number;
  revealedCount?: number;
  errorMarginPercent?: number;
  composition?: SoldierBucket[];
}

export interface HexDetailEnemyPayload {
  state: 'ENEMY';
  h3Index: string;
  ownerName: string;
  canAttack: boolean;
  canScout: boolean;
  fogOfWar: string;
  garrisonCount?: number;
  jamming?: HexJammingInfo;
  scoutIntel?: HexScoutIntel;
}

export interface HexDetailFreePayload {
  state: 'FREE';
  h3Index: string;
  canOccupy: boolean;
}

export type HexDetail = HexDetailOwnedPayload | HexDetailEnemyPayload | HexDetailFreePayload;

export interface TerritoryListResponse {
  home: {
    id: string;
    name: string;
    hexCount: number;
    centerH3Index: string;
  } | null;
  outposts: Array<{
    id: string;
    name: string;
    hexCount: number;
    representativeH3Index: string;
  }>;
}

export interface BarracksResponse {
  reserves: SoldierBucket[];
  patrols: Array<{
    h3Index: string;
    territoryName: string;
    soldierCount: number;
    totalBs?: number;
  }>;
}

export interface IncomingAttackAlert {
  defendingH3Index: string;
  territoryName: string;
  attackerName: string;
}
