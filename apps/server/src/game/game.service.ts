import {
  BadRequestException,
  Injectable,
  OnModuleInit,
  NotFoundException,
  UnauthorizedException,
} from '@nestjs/common';
import { randomUUID } from 'node:crypto';
import { EventEmitter } from 'node:events';
import { RedisService } from '../redis/redis.module';
import { gridDisk, isValidCell, latLngToCell } from 'h3-js';
import { AuthService } from '../auth/auth.service';
import {
  UserRepository,
  HexRepository,
  TerritoryRepository,
  BattleLogRepository,
  BluetoothScanRepository,
} from '../database/repositories';
import { PlayerArmyRepository } from '../database/repositories/player-army.repository';
import { HexEntity, TerritoryEntity } from '../database/entities';

import {
  ArmyUpdatePayload,
  BattleLogEntry,
  BattleResult,
  BattleResultPayload,
  ENEMY_COLOR,
  GarrisonAction,
  H3_RESOLUTION,
  HOME_COLOR,
  HexDetailPayload,
  HexJammingInfo,
  HexRecord,
  JAMMING_LEVELS,
  LOCATION_TTL_MS,
  MapHexagonView,
  MAX_SPEED_KMH,
  OUTPOST_TRANSMISSION_TAX,
  PendingBattle,
  RecruitResultPayload,
  SCOUT_COST_SUPPORT,
  ScoutLogEntry,
  ScoutResultPayload,
  ScoutStatus,
  SoldierBucket,
  SoldierType,
  TerritoryRecord,
  TerritoryUpdatePayload,
  UserState,
} from './domain';

interface TerritoryHint {
  createdHex?: string;
  name?: string;
}

@Injectable()
export class GameService implements OnModuleInit {
  public readonly events = new EventEmitter();

  private readonly battleLogs = new Map<string, BattleLogEntry[]>();
  private readonly hexes = new Map<string, HexRecord>();
  private readonly nicknameOwners = new Map<string, string>();
  private readonly pendingBattles = new Map<string, PendingBattle>();
  private readonly pendingBattleByHex = new Map<string, string>();
  private readonly territories = new Map<string, TerritoryRecord>();
  private readonly users = new Map<string, UserState>();
  // Aggregated player armies: ownerId -> composition buckets
  private readonly playerArmies = new Map<string, SoldierBucket[]>();

  constructor(
    private readonly authService: AuthService,
    private readonly userRepository: UserRepository,
    private readonly hexRepository: HexRepository,
    private readonly territoryRepository: TerritoryRepository,
    private readonly battleLogRepository: BattleLogRepository,
    private readonly bluetoothScanRepository: BluetoothScanRepository,
    private readonly playerArmyRepository: PlayerArmyRepository,
    private readonly redisService?: RedisService,
  ) {
    this.events.setMaxListeners(0);
  }

  async onModuleInit(): Promise<void> {
    const [users, hexes, territories, armies, logs] = await Promise.all([
      this.userRepository.findAll(),
      this.hexRepository.findAll(),
      this.territoryRepository.findAll(),
      this.playerArmyRepository.findAll(),
      this.battleLogRepository.findAll(),
    ]);

    for (const user of users) this.loadUserToMemory(user);
    for (const hex of hexes) {
      this.hexes.set(hex.h3Index, {
        changedAt: hex.changedAt.toISOString(),
        garrisonComposition: Array.isArray(hex.garrisonComposition) ? hex.garrisonComposition : [],
        h3Index: hex.h3Index,
        ownerId: hex.ownerId,
        territoryId: hex.territoryId,
      });
    }
    for (const territory of territories) {
      this.territories.set(territory.id, {
        centerH3Index: territory.centerH3Index,
        createdAt: territory.createdAt.toISOString(),
        hexIndexes: new Set(territory.hexIndexes),
        id: territory.id,
        name: territory.name,
        ownerId: territory.ownerId,
        representativeH3Index: territory.representativeH3Index,
        type: territory.type,
        updatedAt: territory.updatedAt.toISOString(),
      });
    }
    for (const army of armies) {
      this.playerArmies.set(
        army.ownerId,
        Array.isArray(army.reservesComposition) ? army.reservesComposition : [],
      );
    }
    for (const log of logs) {
      const entries = this.battleLogs.get(log.userId) ?? [];
      entries.push({
        id: log.id,
        h3Index: log.h3Index,
        result: log.result as BattleResult | ScoutStatus,
        timestamp: log.timestamp.toISOString(),
        type: log.type,
        ...(log.type === 'ATTACK'
          ? { myDead: log.myDead ?? 0, mySurvivors: log.mySurvivors ?? 0 }
          : {
              burnedSupportCount: log.burnedSupportCount ?? undefined,
              errorMarginPercent: log.errorMarginPercent ?? undefined,
              maxCount: log.maxCount ?? undefined,
              minCount: log.minCount ?? undefined,
              revealedBs: log.revealedBs ?? 0,
              revealedComposition: (log.revealedComposition as SoldierBucket[]) ?? undefined,
              revealedCount: log.revealedCount ?? log.revealedBs ?? 0,
            }),
      } as BattleLogEntry);
      this.battleLogs.set(log.userId, entries);
    }
  }

  async register(body: Record<string, unknown>) {
    const nickname = this.requireNickname(body.nickname);
    const idToken = this.requireString(body.idToken, 'idToken');
    const providerId = this.authService.hashIdToken(idToken);

    // Check if provider already registered
    const existingUser = await this.userRepository.findByProviderId(providerId);
    if (existingUser) {
      // Load user into in-memory cache
      this.loadUserToMemory(existingUser);
      return {
        userId: existingUser.id,
        token: this.authService.issueToken(existingUser.id),
      };
    }

    // Check nickname availability
    const existingNickname = await this.userRepository.findByNickname(nickname);
    if (existingNickname) {
      throw new BadRequestException('Nickname is already in use.');
    }

    // Create new user
    const userId = randomUUID();
    const userEntity = await this.userRepository.create({
      id: userId,
      providerId,
      nickname,
      email: `player-${providerId.slice(0, 12)}@terrango.local`,
      homeCenterH3Index: null,
      stats: {
        hexesClaimed: 0,
        biggestBattleBs: 0,
        scannedDevices: 0,
      },
    });

    // Load into memory
    this.loadUserToMemory(userEntity);
    this.battleLogs.set(userId, []);
    await this.loadPlayerArmyToMemory(userId);

    return {
      userId,
      token: this.authService.issueToken(userId),
    };
  }

  private loadUserToMemory(userEntity: any): void {
    const userId = userEntity.id;
    const user: UserState = {
      createdAt: userEntity.createdAt?.toISOString?.() ?? new Date().toISOString(),
      email: userEntity.email,
      homeCenterH3Index: userEntity.homeCenterH3Index,
      id: userId,
      lastLocation: null,
      nickname: userEntity.nickname,
      providerId: userEntity.providerId,
      scannedBluetoothIds: new Set<string>(),
      stats: userEntity.stats,
    };
    this.users.set(userId, user);
    this.nicknameOwners.set(this.normalizeNickname(userEntity.nickname), userId);
  }

  async loadPlayerArmyToMemory(userId: string): Promise<void> {
    const playerArmy = await this.playerArmyRepository.findByOwner(userId);
    if (playerArmy) {
      const composition: SoldierBucket[] = Array.isArray(playerArmy.reservesComposition)
        ? playerArmy.reservesComposition
        : [];
      this.playerArmies.set(userId, composition);
      return;
    }
    // Initialize empty army if not found
    this.playerArmies.set(userId, []);
  }

  normalizeVisibleH3Indexes(value: unknown): string[] {
    if (!Array.isArray(value)) {
      return [];
    }

    return Array.from(
      new Set(
        value
          .filter((entry): entry is string => typeof entry === 'string')
          .map((entry) => entry.trim())
          .filter((entry) => entry.length > 0 && isValidCell(entry)),
      ),
    );
  }

  getMapSnapshot(userId: string, visibleH3Indexes: string[]) {
    return {
      hexagons: this.normalizeVisibleH3Indexes(visibleH3Indexes).map((h3Index) =>
        this.buildMapHexagonView(userId, h3Index),
      ),
    };
  }

  resumeSession(userId: string, lastSyncTimestamp: unknown, visibleH3Indexes: string[]) {
    const parsedTimestamp =
      typeof lastSyncTimestamp === 'string'
        ? this.parseTimestamp(lastSyncTimestamp, 'lastSyncTimestamp')
        : 0;

    const changedHexes = this.normalizeVisibleH3Indexes(visibleH3Indexes)
      .map((h3Index) => this.hexes.get(h3Index))
      .filter((hex): hex is HexRecord => Boolean(hex))
      .filter((hex) => this.parseTimestamp(hex.changedAt, 'changedAt') >= parsedTimestamp)
      .map((hex) => this.buildMapHexagonView(userId, hex.h3Index));

    return {
      hexagons: changedHexes,
    };
  }

  async establishTerritory(userId: string, body: Record<string, unknown>) {
    const h3Index = this.requireH3Index(body.h3Index, 'h3Index');
    const name = this.requireString(body.name, 'name');
    const hex = this.ensureHexRecord(h3Index);

    if (hex.ownerId && hex.ownerId !== userId) {
      throw new BadRequestException('The selected hexagon is already occupied by another player.');
    }

    const player = this.getUserOrThrow(userId);
    const existingTerritories = this.getPlayerTerritories(userId);
    if (existingTerritories.length > 0) {
      throw new BadRequestException('A territory has already been established.');
    }

    player.homeCenterH3Index = h3Index;
    player.stats.hexesClaimed += 1;
    this.reconcilePlayerTerritories(userId, { name });
    this.touchHex(h3Index);

    const territory = this.getHomeTerritory(userId);
    if (!territory) {
      throw new NotFoundException('Home territory could not be created.');
    }

    this.emitMapChanged([h3Index]);
    this.emitHexDetailUpdate(userId, h3Index);
    this.emitTerritoryUpdate(userId);
    await this.persistPlayerState(userId);

    return {
      status: 'success',
      territoryId: territory.id,
    };
  }

  async occupyHex(userId: string, body: Record<string, unknown>) {
    const h3Index = this.requireH3Index(body.h3Index, 'h3Index');
    const latitude = this.requireNumber(body.latitude, 'latitude');
    const longitude = this.requireNumber(body.longitude, 'longitude');
    const territoryName = this.optionalString(body.territoryName);
    const garrisonComposition = this.requireCompositionArray(
      body.garrisonComposition,
      'garrisonComposition',
      { minItems: 1 },
    );

    this.assertCoordinatesInHex(latitude, longitude, h3Index);
    this.assertPlayerStandingInHex(userId, h3Index);

    const hex = this.ensureHexRecord(h3Index);
    if (hex.ownerId) {
      throw new BadRequestException('Only free hexagons can be occupied.');
    }

    const player = this.getUserOrThrow(userId);
    const toOccupy = this.requireReserveComposition(
      userId,
      garrisonComposition,
      'garrisonComposition',
    );

    this.removeFromReserveComposition(userId, toOccupy);

    hex.ownerId = userId;
    hex.garrisonComposition = toOccupy;
    this.touchHex(h3Index);

    const neighbors = this.getNeighborIndexes(h3Index);
    const connectsToExisting = neighbors.some(
      (neighbor) => this.hexes.get(neighbor)?.ownerId === userId,
    );
    const createsNewTerritory = !connectsToExisting;

    player.stats.hexesClaimed += 1;
    this.reconcilePlayerTerritories(userId, {
      createdHex: h3Index,
      name: territoryName ?? undefined,
    });

    const territory = this.getTerritoryForHex(h3Index);
    if (!territory) {
      throw new NotFoundException('Failed to resolve territory for occupied hex.');
    }

    this.emitMapChanged([h3Index]);
    this.emitArmyUpdate(userId);
    this.emitHexDetailUpdate(userId, h3Index);
    this.emitTerritoryUpdate(userId);
    await this.persistPlayerState(userId);

    return {
      createdNewTerritory: createsNewTerritory,
      status: 'success',
      territoryId: territory.id,
    };
  }

  getHexDetail(userId: string, h3Index: string): HexDetailPayload {
    return this.buildHexDetailPayload(userId, this.requireH3Index(h3Index, 'h3Index'));
  }

  async changeCenter(
    userId: string,
    territoryId: string,
    body: Record<string, unknown>,
  ) {
    const territory = this.getOwnedTerritoryOrThrow(userId, territoryId);
    if (territory.type !== 'HOME') {
      throw new BadRequestException('Only the home territory can have a center.');
    }

    const h3Index = this.requireH3Index(body.h3Index, 'h3Index');
    if (!territory.hexIndexes.has(h3Index)) {
      throw new BadRequestException('The selected center must belong to the home territory.');
    }

    const player = this.getUserOrThrow(userId);
    const previousCenter = player.homeCenterH3Index;
    player.homeCenterH3Index = h3Index;

    this.reconcilePlayerTerritories(userId);
    this.touchHexes([previousCenter, h3Index]);
    this.emitMapChanged([previousCenter, h3Index]);
    this.emitHexDetailUpdate(userId, h3Index);
    this.emitTerritoryUpdate(userId);
    await this.persistPlayerState(userId);

    return { status: 'success' };
  }

  getBarracks(userId: string) {
    return {
      patrols: this.getOwnedHexes(userId)
        .filter((hex) => hex.garrisonComposition.length > 0)
        .map((hex) => {
          const composition = hex.garrisonComposition;
          const territory = this.getTerritoryForHex(hex.h3Index);
          const totalBs = this.sumCompositionBs(composition);
          const soldierCount = this.sumCompositionCount(composition);
          return {
            h3Index: hex.h3Index,
            soldierCount,
            territoryName: territory?.name ?? 'Unknown Territory',
            totalBs,
          };
        })
        .sort((left, right) => left.h3Index.localeCompare(right.h3Index)),
      reserves: this.playerArmies.get(userId) ?? [],
    };
  }

  listTerritories(userId: string) {
    const home = this.getHomeTerritory(userId);
    const outposts = this.getOutpostTerritories(userId);

    return {
      home: home
        ? {
            centerH3Index: home.centerH3Index ?? home.representativeH3Index,
            hexCount: home.hexIndexes.size,
            id: home.id,
            name: home.name,
          }
        : null,
      outposts: outposts
        .map((territory) => ({
          hexCount: territory.hexIndexes.size,
          id: territory.id,
          name: territory.name,
          representativeH3Index: territory.representativeH3Index,
        }))
        .sort((left, right) => left.name.localeCompare(right.name)),
    };
  }

  async renameTerritory(
    userId: string,
    territoryId: string,
    body: Record<string, unknown>,
  ) {
    const territory = this.getOwnedTerritoryOrThrow(userId, territoryId);
    const name = this.requireString(body.name, 'name');

    territory.name = name;
    territory.updatedAt = this.nowIso();

    this.emitTerritoryUpdate(userId);
    for (const h3Index of territory.hexIndexes) {
      this.emitHexDetailUpdate(userId, h3Index);
    }
    await this.persistPlayerState(userId);

    return { status: 'success' };
  }

  getBattleLogs(userId: string): BattleLogEntry[] {
    return [...(this.battleLogs.get(userId) ?? [])].sort((left, right) =>
      right.timestamp.localeCompare(left.timestamp),
    );
  }

  getProfile(userId: string) {
    const player = this.getUserOrThrow(userId);
    return {
      email: player.email,
      nickname: player.nickname,
      stats: {
        biggestBattleUnits: player.stats.biggestBattleBs,
        hexesClaimed: player.stats.hexesClaimed,
        scannedDevices: player.stats.scannedDevices,
      },
    };
  }

  async changeNickname(userId: string, body: Record<string, unknown>) {
    const player = this.getUserOrThrow(userId);
    const nickname = this.requireNickname(body.nickname);
    this.ensureNicknameAvailable(nickname, userId);

    this.nicknameOwners.delete(this.normalizeNickname(player.nickname));
    player.nickname = nickname;
    this.nicknameOwners.set(this.normalizeNickname(nickname), userId);

    this.emitMapChanged(this.getOwnedHexes(userId).map((hex) => hex.h3Index));
    await this.persistPlayerState(userId);
    return { status: 'success' };
  }

  updateLocation(userId: string, body: Record<string, unknown>) {
    const latitude = this.requireNumber(body.latitude, 'latitude');
    const longitude = this.requireNumber(body.longitude, 'longitude');
    const h3Index = this.requireH3Index(body.h3Index, 'h3Index');
    const isMocked = this.requireBoolean(body.isMocked, 'isMocked');

    if (isMocked) {
      throw new BadRequestException('Mocked locations are not allowed.');
    }

    this.assertCoordinatesInHex(latitude, longitude, h3Index);

    const player = this.getUserOrThrow(userId);
    const now = Date.now();
    if (player.lastLocation) {
      const previousTimestamp = this.parseTimestamp(
        player.lastLocation.updatedAt,
        'lastLocation.updatedAt',
      );
      const elapsedMs = now - previousTimestamp;
      if (elapsedMs > 0) {
        const distanceMeters = this.computeDistanceMeters(
          player.lastLocation.latitude,
          player.lastLocation.longitude,
          latitude,
          longitude,
        );
        const speedKmH = (distanceMeters / 1000) / (elapsedMs / 3_600_000);
        if (speedKmH > MAX_SPEED_KMH) {
          throw new BadRequestException('Movement speed exceeded the anti-cheat threshold.');
        }
      }
    }

    player.lastLocation = {
      h3Index,
      isMocked: false,
      latitude,
      longitude,
      updatedAt: new Date(now).toISOString(),
    };

    return {
      h3Index,
      status: 'success',
    };
  }

  async recruitDevice(userId: string, body: Record<string, unknown>) {
    const player = this.getUserOrThrow(userId);
    const bluetoothId = this.requireString(body.bluetoothId, 'bluetoothId');

    if (
      player.scannedBluetoothIds.has(bluetoothId) ||
      await this.bluetoothScanRepository.hasScanned(userId, bluetoothId)
    ) {
      const skippedPayload: RecruitResultPayload = {
        bluetoothId,
        message: 'Device already scanned. Recruitment skipped.',
        status: 'SKIPPED',
      };
      this.emitUserEvent(userId, 'recruit_result', skippedPayload);
      return skippedPayload;
    }

    player.scannedBluetoothIds.add(bluetoothId);
    player.stats.scannedDevices += 1;
    await this.bluetoothScanRepository.recordScan(userId, bluetoothId);

    // Determine unit type deterministically based on Bluetooth ID (1:5 ratio -> 16.7% SUPPORT, 83.3% WARRIOR)
    const soldierType = this.determineSoldierTypeFromBluetoothId(bluetoothId);

    // Find or create bucket in reserves and increment count
    const bucket = this.getOrCreateReserveBucket(userId, soldierType);
    bucket.count += 1;

    const recruitPayload: RecruitResultPayload = {
      bluetoothId,
      message: `Recruited 1 ${soldierType}.`,
      soldierType,
      status: 'SUCCESS',
    };

    this.emitUserEvent(userId, 'recruit_result', recruitPayload);
    this.emitArmyUpdate(userId);
    await this.persistPlayerState(userId);

    return recruitPayload;
  }

  async modifyGarrison(userId: string, body: Record<string, unknown>) {
    const h3Index = this.requireH3Index(body.h3Index, 'h3Index');
    const action = this.requireEnum<GarrisonAction>(
      body.action,
      ['DEPLOY', 'WITHDRAW'],
      'action',
    );
    const composition = this.requireCompositionArray(body.composition, 'composition', {
      minItems: 1,
    });
    this.getOwnedHexOrThrow(userId, h3Index);

    if (this.pendingBattleByHex.has(h3Index)) {
      throw new BadRequestException(
        'The hexagon is under attack. Use send_reinforcements for active defense.',
      );
    }

    if (action === 'DEPLOY') {
      const toGarrison = this.requireReserveComposition(userId, composition, 'composition');
      this.addToGarrisonComposition(h3Index, toGarrison);
      this.removeFromReserveComposition(userId, toGarrison);
    } else {
      const toReserve = this.requireGarrisonComposition(h3Index, composition, 'composition');
      this.removeFromGarrisonComposition(h3Index, toReserve);
      this.addToReserveComposition(userId, toReserve);
    }

    this.touchHex(h3Index);
    this.emitMapChanged([h3Index]);
    this.emitArmyUpdate(userId);
    this.emitHexDetailUpdate(userId, h3Index);
    await this.persistPlayerState(userId);

    return { status: 'success' };
  }

  async sendReinforcements(userId: string, body: Record<string, unknown>) {
    const targetH3Index = this.requireH3Index(body.targetH3Index, 'targetH3Index');
    this.getOwnedHexOrThrow(userId, targetH3Index);

    const composition = this.requireCompositionArray(body.composition, 'composition', {
      minItems: 1,
    });
    const burnSupportCount = this.optionalPositiveInteger(body.burnSupportCount);
    const territory = this.getTerritoryForHex(targetH3Index);
    if (!territory) {
      throw new BadRequestException('The target hexagon is not assigned to a territory.');
    }

    const toMove = this.requireReserveComposition(userId, composition, 'composition');
    const movedComposition: SoldierBucket[] = [];
    const lostComposition: SoldierBucket[] = [];
    let burnedSupportCount = 0;

    if (territory.type === 'OUTPOST') {
      if (burnSupportCount && burnSupportCount > 0) {
        // Player sacrifices 1 (or requested amount of) Support unit to bypass 20% loss.
        const reserves = this.playerArmies.get(userId) ?? [];
        const availableSupport = reserves.find((b) => b.type === 'SUPPORT')?.count ?? 0;
        const movingSupport = toMove.find((b) => b.type === 'SUPPORT')?.count ?? 0;
        if (availableSupport - movingSupport < burnSupportCount) {
          throw new BadRequestException(
            'Not enough SUPPORT units in reserve to burn for zero-loss transfer.',
          );
        }
        burnedSupportCount = burnSupportCount;
        movedComposition.push(...toMove);
      } else {
        // Apply 20% transmission tax
        for (const bucket of toMove) {
          const loss = Math.floor(bucket.count * OUTPOST_TRANSMISSION_TAX);
          const survived = bucket.count - loss;
          if (survived > 0) {
            movedComposition.push({
              type: bucket.type,
              count: survived,
            });
          }
          if (loss > 0) {
            lostComposition.push({
              type: bucket.type,
              count: loss,
            });
          }
        }
      }
    } else {
      // HOME territory: transfer 100% with no loss
      movedComposition.push(...toMove);
    }

    // Deduct burned support units from reserve
    if (burnedSupportCount > 0) {
      this.removeFromReserveComposition(userId, [
        { type: 'SUPPORT', count: burnedSupportCount },
      ]);
    }

    // Deduct moving soldiers from reserve
    this.removeFromReserveComposition(userId, toMove);

    // Add surviving reinforced soldiers to target garrison
    if (movedComposition.length > 0) {
      this.addToGarrisonComposition(targetH3Index, movedComposition);
    }

    this.touchHex(targetH3Index);
    this.emitMapChanged([targetH3Index]);
    this.emitArmyUpdate(userId);
    this.emitHexDetailUpdate(userId, targetH3Index);
    await this.persistPlayerState(userId);

    return {
      burnedSupportCount,
      lostComposition,
      movedComposition,
      status: 'success',
    };
  }

  calculateHexJamming(hex: HexRecord): HexJammingInfo {
    const totalGarrison = this.sumCompositionCount(hex.garrisonComposition);
    const supportGarrison = hex.garrisonComposition.find((b) => b.type === 'SUPPORT')?.count ?? 0;

    if (totalGarrison <= 0 || supportGarrison <= 0) {
      return {
        hasSupportDefenders: false,
        isJammed: false,
        jammingLevel: 0,
      };
    }

    const ratio = supportGarrison / totalGarrison;
    let level = 1;
    for (const threshold of JAMMING_LEVELS) {
      if (ratio >= threshold.minRatio) {
        level = threshold.level;
      }
    }

    return {
      hasSupportDefenders: true,
      isJammed: level > 0,
      jammingLevel: level,
    };
  }

  private calculateJammingErrorPercent(level: number): number {
    const match = JAMMING_LEVELS.find((l) => l.level === level);
    return match ? match.errorPercent : 0;
  }

  async scoutHex(userId: string, body: Record<string, unknown>) {
    const targetH3Index = this.requireH3Index(body.targetH3Index, 'targetH3Index');
    const requestedSupportCount = this.optionalPositiveInteger(body.supportCount) ?? SCOUT_COST_SUPPORT;
    const hex = this.ensureHexRecord(targetH3Index);

    if (!hex.ownerId) {
      throw new BadRequestException('Free hexagons cannot be scouted.');
    }
    if (hex.ownerId === userId) {
      throw new BadRequestException('You cannot scout your own hexagons.');
    }
    if (this.pendingBattleByHex.has(targetH3Index)) {
      throw new BadRequestException('Scouting is unavailable while a battle is already in progress.');
    }

    this.assertPlayerStandingInHex(userId, targetH3Index);

    // Consume requested Support units from attacker's reserves
    const reserves = this.playerArmies.get(userId) ?? [];
    const supportBucket = reserves.find((b) => b.type === 'SUPPORT');
    if (!supportBucket || supportBucket.count < requestedSupportCount) {
      throw new BadRequestException('Not enough SUPPORT units in reserve to conduct scouting.');
    }
    supportBucket.count -= requestedSupportCount;
    if (supportBucket.count <= 0) {
      const idx = reserves.indexOf(supportBucket);
      if (idx >= 0) reserves.splice(idx, 1);
    }

    const jammingInfo = this.calculateHexJamming(hex);
    const actualSoldierCount = this.sumCompositionCount(hex.garrisonComposition);

    // Effective jamming calculation: 1 deployed Support cancels 1 jamming level
    const effectiveJammingLevel = Math.max(0, jammingInfo.jammingLevel - requestedSupportCount);
    const isExact = effectiveJammingLevel === 0;
    const errorMarginPercent = this.calculateJammingErrorPercent(effectiveJammingLevel);

    let minCount: number | undefined;
    let maxCount: number | undefined;
    let revealedCount = actualSoldierCount;
    let composition: SoldierBucket[] | undefined;

    if (!isExact) {
      const delta = Math.round(actualSoldierCount * (errorMarginPercent / 100));
      minCount = Math.max(1, actualSoldierCount - delta);
      maxCount = actualSoldierCount + delta;
      revealedCount = 0; // Not exact
    } else if (requestedSupportCount > jammingInfo.jammingLevel) {
      // Overmatching bonus: reveal exact garrison composition
      composition = hex.garrisonComposition.map((b) => ({ type: b.type, count: b.count }));
    }

    const status: ScoutStatus = isExact ? 'EXACT' : 'ESTIMATE';

    const payload: ScoutResultPayload = {
      burnedSupportCount: requestedSupportCount,
      composition,
      effectiveJammingLevel,
      errorMarginPercent,
      maxCount,
      minCount,
      revealedBs: isExact ? actualSoldierCount : undefined,
      revealedCount,
      status,
      targetH3Index,
    };

    this.recordScoutLog(
      userId,
      targetH3Index,
      status,
      revealedCount,
      requestedSupportCount,
      minCount,
      maxCount,
      errorMarginPercent,
      composition,
    );
    this.emitUserEvent(userId, 'scout_result', payload);
    this.emitArmyUpdate(userId);
    this.emitHexDetailUpdate(userId, targetH3Index);
    await this.persistPlayerState(userId);

    return payload;
  }

  async startAttack(userId: string, body: Record<string, unknown>) {
    const targetH3Index = this.requireH3Index(body.targetH3Index, 'targetH3Index');
    const attackerComposition = this.requireCompositionArray(
      body.attackerComposition,
      'attackerComposition',
      { minItems: 1 },
    );
    const hex = this.ensureHexRecord(targetH3Index);

    if (!hex.ownerId) {
      throw new BadRequestException('Use occupyHex for free hexagons.');
    }
    if (hex.ownerId === userId) {
      throw new BadRequestException('You cannot attack your own hexagon.');
    }
    if (this.pendingBattleByHex.has(targetH3Index)) {
      throw new BadRequestException('There is already an attack in progress on this hexagon.');
    }

    this.assertPlayerStandingInHex(userId, targetH3Index);

    // Validate and deduct from reserves
    const toAttack = this.requireReserveComposition(userId, attackerComposition, 'attackerComposition');
    this.removeFromReserveComposition(userId, toAttack);

    const battleId = randomUUID();
    const now = this.nowIso();

    const pendingBattle: PendingBattle = {
      attackerComposition: toAttack,
      attackerUserId: userId,
      createdAt: now,
      defenderUserId: hex.ownerId,
      id: battleId,
      targetH3Index,
    };

    this.pendingBattles.set(battleId, pendingBattle);
    this.pendingBattleByHex.set(targetH3Index, battleId);

    // Combat resolves immediately
    await this.resolvePendingBattle(battleId);

    return {
      battleId,
      status: 'RESOLVED',
    };
  }

  getArmyUpdate(userId: string): ArmyUpdatePayload {
    const reserveComposition = this.playerArmies.get(userId) ?? [];
    const reserveCount = this.sumCompositionCount(reserveComposition);
    const reserveBs = this.sumCompositionBs(reserveComposition);

    let patrolCount = 0;
    for (const hex of this.getOwnedHexes(userId)) {
      patrolCount += this.sumCompositionCount(hex.garrisonComposition);
    }

    return {
      patrolCount,
      reserveBs: reserveBs > 0 ? reserveBs : reserveCount,
      reserveCount,
    };
  }

  getTerritoryUpdate(userId: string): TerritoryUpdatePayload {
    const home = this.getHomeTerritory(userId);
    const outposts = this.getOutpostTerritories(userId);

    return {
      home: home
        ? {
            centerH3Index: home.centerH3Index ?? home.representativeH3Index,
            hexCount: home.hexIndexes.size,
            id: home.id,
          }
        : null,
      outposts: outposts.map((territory) => ({
        hexCount: territory.hexIndexes.size,
        id: territory.id,
        name: territory.name,
      })),
    };
  }

  private buildHexDetailPayload(userId: string, h3Index: string): HexDetailPayload {
    const hex = this.hexes.get(h3Index);
    if (!hex?.ownerId) {
      return {
        canOccupy: this.isPlayerStandingInHex(userId, h3Index),
        h3Index,
        state: 'FREE',
      };
    }

    if (hex.ownerId === userId) {
      const territory = this.getTerritoryForHex(h3Index);
      if (!territory) {
        throw new NotFoundException('Owned hexagon is missing a territory assignment.');
      }

      const garrisonComposition = hex.garrisonComposition;
      const reserveComposition = this.playerArmies.get(userId) ?? [];
      const soldierCount = this.sumCompositionCount(garrisonComposition);
      return {
        backgroundBonusPercent: this.countOwnedNeighbors(userId, h3Index) * 100,
        garrison: {
          soldierCount,
          composition: garrisonComposition,
          totalBs: this.sumCompositionBs(garrisonComposition),
        },
        h3Index,
        isCenter: this.getUserOrThrow(userId).homeCenterH3Index === h3Index,
        reserve: reserveComposition,
        state: 'OWNED',
        territory: {
          id: territory.id,
          name: territory.name,
          type: territory.type,
        },
      };
    }

    const owner = this.getUserOrThrow(hex.ownerId);
    const reserveComposition = this.playerArmies.get(userId) ?? [];
    const reserveSupports = reserveComposition.some(
      (bucket) => bucket.type === 'SUPPORT' && bucket.count >= SCOUT_COST_SUPPORT,
    );
    const reserveCount = this.sumCompositionCount(reserveComposition);
    const jammingInfo = this.calculateHexJamming(hex);
    const actualGarrisonCount = this.sumCompositionCount(hex.garrisonComposition);

    // Look for recent scout log from this user on this hex
    const userLogs = this.battleLogs.get(userId) ?? [];
    const lastScout = userLogs
      .filter((l): l is ScoutLogEntry => l.type === 'SCOUT' && l.h3Index === h3Index)
      .sort((a, b) => b.timestamp.localeCompare(a.timestamp))[0];

    const canAttack = this.isPlayerStandingInHex(userId, h3Index) && reserveCount > 0;
    const canScout = this.isPlayerStandingInHex(userId, h3Index) && reserveSupports;

    // If 0 Support defenders, exact garrison count is visible for free
    if (!jammingInfo.hasSupportDefenders) {
      return {
        canAttack,
        canScout,
        fogOfWar: `${actualGarrisonCount} soldiers (no jamming)`,
        garrisonCount: actualGarrisonCount,
        h3Index,
        jamming: jammingInfo,
        ownerName: owner.nickname,
        state: 'ENEMY',
      };
    }

    // Hex is jammed: check if user already scouted it
    let scoutIntel: HexDetailEnemyPayload['scoutIntel'];
    let fogOfWar = `??? soldiers (Jamming Level ${jammingInfo.jammingLevel})`;

    if (lastScout) {
      scoutIntel = {
        composition: lastScout.revealedComposition,
        errorMarginPercent: lastScout.errorMarginPercent,
        maxCount: lastScout.maxCount,
        minCount: lastScout.minCount,
        revealedCount: lastScout.revealedCount,
        status: lastScout.result,
      };
      if (lastScout.result === 'EXACT') {
        fogOfWar = `${lastScout.revealedCount} soldiers`;
      } else if (lastScout.minCount !== undefined && lastScout.maxCount !== undefined) {
        fogOfWar = `~${lastScout.minCount}–${lastScout.maxCount} soldiers (±${lastScout.errorMarginPercent ?? 15}%)`;
      }
    }

    return {
      canAttack,
      canScout,
      fogOfWar,
      h3Index,
      jamming: jammingInfo,
      ownerName: owner.nickname,
      scoutIntel,
      state: 'ENEMY',
    };
  }

  private buildMapHexagonView(userId: string, h3Index: string): MapHexagonView {
    const hex = this.hexes.get(h3Index);
    if (!hex?.ownerId) {
      return {
        color: null,
        hasGarrison: false,
        h3Index,
        isCenter: false,
        ownerName: null,
      };
    }

    const owner = this.getUserOrThrow(hex.ownerId);
    return {
      color: owner.id === userId ? HOME_COLOR : ENEMY_COLOR,
      hasGarrison: hex.garrisonComposition.length > 0,
      h3Index,
      isCenter: owner.homeCenterH3Index === h3Index,
      ownerName: owner.nickname,
    };
  }

  private reconcilePlayerTerritories(userId: string, territoryHint?: TerritoryHint): void {
    const player = this.getUserOrThrow(userId);
    const ownedHexIndexes = this.getOwnedHexes(userId)
      .map((hex) => hex.h3Index)
      .sort((left, right) => left.localeCompare(right));
    const previousTerritories = this.getPlayerTerritories(userId);
    const previousHome = previousTerritories.find((territory) => territory.type === 'HOME');
    const previousOutposts = previousTerritories.filter(
      (territory) => territory.type === 'OUTPOST',
    );

    for (const territory of previousTerritories) {
      this.territories.delete(territory.id);
    }

    if (ownedHexIndexes.length === 0) {
      player.homeCenterH3Index = null;
      return;
    }

    const components = this.buildConnectedComponents(ownedHexIndexes);
    if (
      !player.homeCenterH3Index ||
      !ownedHexIndexes.includes(player.homeCenterH3Index)
    ) {
      player.homeCenterH3Index = this.chooseRepresentativeHex(components[0]);
    }

    let homeComponentIndex = components.findIndex((component) =>
      component.includes(player.homeCenterH3Index as string),
    );
    if (homeComponentIndex === -1) {
      homeComponentIndex = 0;
      player.homeCenterH3Index = this.chooseRepresentativeHex(components[0]);
    }

    const now = this.nowIso();
    const homeComponent = components[homeComponentIndex];
    const nextTerritories: TerritoryRecord[] = [
      {
        centerH3Index: player.homeCenterH3Index,
        createdAt: previousHome?.createdAt ?? now,
        hexIndexes: new Set(homeComponent),
        id: previousHome?.id ?? randomUUID(),
        name: previousHome?.name ?? 'Home Base',
        ownerId: userId,
        representativeH3Index: this.chooseRepresentativeHex(homeComponent),
        type: 'HOME',
        updatedAt: now,
      },
    ];

    const remainingComponents = components.filter(
      (_component, index) => index !== homeComponentIndex,
    );
    const usedOutpostIds = new Set<string>();
    let outpostOrdinal = 1;

    for (const component of remainingComponents) {
      const previousMatch = this.findBestOverlappingOutpost(
        component,
        previousOutposts,
        usedOutpostIds,
      );
      if (previousMatch) {
        usedOutpostIds.add(previousMatch.id);
      }

      const generatedName =
        territoryHint?.createdHex &&
        component.includes(territoryHint.createdHex) &&
        territoryHint.name
          ? territoryHint.name
          : `Outpost ${outpostOrdinal}`;

      nextTerritories.push({
        centerH3Index: null,
        createdAt: previousMatch?.createdAt ?? now,
        hexIndexes: new Set(component),
        id: previousMatch?.id ?? randomUUID(),
        name: previousMatch?.name ?? generatedName,
        ownerId: userId,
        representativeH3Index: this.chooseRepresentativeHex(component),
        type: 'OUTPOST',
        updatedAt: now,
      });

      outpostOrdinal += 1;
    }

    for (const territory of nextTerritories) {
      this.territories.set(territory.id, territory);
      for (const h3Index of territory.hexIndexes) {
        const hex = this.ensureHexRecord(h3Index);
        hex.ownerId = userId;
        hex.territoryId = territory.id;
      }
    }
  }

  private async persistPlayerState(userId: string): Promise<void> {
    const player = this.getUserOrThrow(userId);
    const hexes = this.getOwnedHexes(userId).map((hex): HexEntity => ({
      h3Index: hex.h3Index,
      ownerId: hex.ownerId,
      territoryId: hex.territoryId,
      garrisonComposition: hex.garrisonComposition,
      changedAt: new Date(hex.changedAt),
      createdAt: new Date(hex.changedAt),
    }));
    const territories = this.getPlayerTerritories(userId).map((territory): TerritoryEntity => ({
      id: territory.id,
      ownerId: territory.ownerId,
      name: territory.name,
      type: territory.type,
      centerH3Index: territory.centerH3Index,
      hexIndexes: [...territory.hexIndexes],
      representativeH3Index: territory.representativeH3Index,
      createdAt: new Date(territory.createdAt),
      updatedAt: new Date(territory.updatedAt),
    }));
    const logs = (this.battleLogs.get(userId) ?? []).map((log) => ({
      id: log.id,
      userId,
      type: log.type,
      h3Index: log.h3Index,
      result: log.result,
      myDead: log.type === 'ATTACK' ? log.myDead : null,
      mySurvivors: log.type === 'ATTACK' ? log.mySurvivors : null,
      revealedBs: log.type === 'SCOUT' ? log.revealedCount : null,
      revealedCount: log.type === 'SCOUT' ? log.revealedCount : null,
      minCount: log.type === 'SCOUT' ? (log.minCount ?? null) : null,
      maxCount: log.type === 'SCOUT' ? (log.maxCount ?? null) : null,
      errorMarginPercent: log.type === 'SCOUT' ? (log.errorMarginPercent ?? null) : null,
      burnedSupportCount: log.type === 'SCOUT' ? (log.burnedSupportCount ?? null) : null,
      revealedComposition: log.type === 'SCOUT' ? (log.revealedComposition ?? null) : null,
      timestamp: new Date(log.timestamp),
    }));

    await Promise.all([
      this.userRepository.update(userId, {
        nickname: player.nickname,
        homeCenterH3Index: player.homeCenterH3Index,
        stats: player.stats,
      }),
      this.playerArmyRepository.upsertReserves(
        userId,
        this.playerArmies.get(userId) ?? [],
      ),
      ...hexes.map((hex) => this.hexRepository.save(hex)),
      ...logs.map((log) => this.battleLogRepository.save(log)),
    ]);
    await this.territoryRepository.replaceForOwner(userId, territories);
  }

  private async resolvePendingBattle(battleId: string): Promise<void> {
    const battle = this.pendingBattles.get(battleId);
    if (!battle) {
      return;
    }

    this.pendingBattles.delete(battleId);
    this.pendingBattleByHex.delete(battle.targetH3Index);

    const attacker = this.getUserOrThrow(battle.attackerUserId);
    const defender = this.getUserOrThrow(battle.defenderUserId);
    const targetHex = this.ensureHexRecord(battle.targetH3Index);

    const attackerComposition = battle.attackerComposition;
    const defenderComposition = [...targetHex.garrisonComposition];

    const attackerTotalCount = this.sumCompositionCount(attackerComposition);
    const defenderBaseCount = this.sumCompositionCount(defenderComposition);
    const defenseMultiplier = this.countOwnedNeighbors(defender.id, battle.targetH3Index) + 1;
    const defenderEffectivePower = defenderBaseCount * defenseMultiplier;

    // Combat evaluation: Larger power wins
    const attackerWins = attackerTotalCount > defenderEffectivePower;

    const attackerCenterBefore = attacker.homeCenterH3Index;
    const defenderCenterBefore = defender.homeCenterH3Index;

    if (attackerWins) {
      // Remaining attacker power after clash
      const remainingAttackerPower = Math.max(1, attackerTotalCount - defenderEffectivePower);
      const attackerSurvivorComposition = this.projectSurvivorsComposition(
        attackerComposition,
        remainingAttackerPower,
      );
      const attackerSurvivorCount = this.sumCompositionCount(attackerSurvivorComposition);
      const attackerDeadCount = attackerTotalCount - attackerSurvivorCount;
      const defenderDeadCount = defenderBaseCount;

      // Defender garrison fully wiped
      targetHex.garrisonComposition = [];
      targetHex.ownerId = attacker.id;
      targetHex.territoryId = null;
      targetHex.garrisonComposition = attackerSurvivorComposition;
      this.touchHex(battle.targetH3Index);

      attacker.stats.hexesClaimed += 1;
      this.updateWinningBattleStat(
        attacker.id,
        Math.max(attackerTotalCount, defenderEffectivePower),
      );

      const createsOutpost = !this.getNeighborIndexes(battle.targetH3Index).some(
        (neighbor) => this.hexes.get(neighbor)?.ownerId === attacker.id,
      );
      this.reconcilePlayerTerritories(defender.id);
      this.reconcilePlayerTerritories(
        attacker.id,
        createsOutpost ? { createdHex: battle.targetH3Index } : undefined,
      );

      this.recordAttackLog(attacker.id, battle.targetH3Index, 'VICTORY', attackerDeadCount, attackerSurvivorCount);
      this.recordAttackLog(defender.id, battle.targetH3Index, 'DEFEAT', defenderDeadCount, 0);

      this.emitUserEvent(attacker.id, 'battle_result', {
        battleId,
        h3Index: battle.targetH3Index,
        myDeadCount: attackerDeadCount,
        mySurvivors: attackerSurvivorComposition,
        result: 'VICTORY',
      } satisfies BattleResultPayload);
      this.emitUserEvent(defender.id, 'battle_result', {
        battleId,
        h3Index: battle.targetH3Index,
        myDeadCount: defenderDeadCount,
        mySurvivors: [],
        result: 'DEFEAT',
      } satisfies BattleResultPayload);
    } else {
      // Defender holds
      const remainingDefenderPower = Math.max(1, defenderEffectivePower - attackerTotalCount);
      const defenderSurvivingCount = Math.min(
        defenderBaseCount,
        Math.max(1, Math.round(remainingDefenderPower / defenseMultiplier)),
      );
      const defenderSurvivorComposition = this.projectSurvivorsComposition(
        defenderComposition,
        defenderSurvivingCount,
      );
      const defenderSurvivorCount = this.sumCompositionCount(defenderSurvivorComposition);
      const defenderDeadCount = defenderBaseCount - defenderSurvivorCount;
      const attackerDeadCount = attackerTotalCount;

      targetHex.garrisonComposition = defenderSurvivorComposition;
      this.touchHex(battle.targetH3Index);

      this.updateWinningBattleStat(
        defender.id,
        Math.max(attackerTotalCount, defenderEffectivePower),
      );

      this.recordAttackLog(attacker.id, battle.targetH3Index, 'DEFEAT', attackerDeadCount, 0);
      this.recordAttackLog(defender.id, battle.targetH3Index, 'VICTORY', defenderDeadCount, defenderSurvivorCount);

      this.emitUserEvent(attacker.id, 'battle_result', {
        battleId,
        h3Index: battle.targetH3Index,
        myDeadCount: attackerDeadCount,
        mySurvivors: [],
        result: 'DEFEAT',
      } satisfies BattleResultPayload);
      this.emitUserEvent(defender.id, 'battle_result', {
        battleId,
        h3Index: battle.targetH3Index,
        myDeadCount: defenderDeadCount,
        mySurvivors: defenderSurvivorComposition,
        result: 'VICTORY',
      } satisfies BattleResultPayload);
    }

    this.touchHexes([
      attackerCenterBefore,
      attacker.homeCenterH3Index,
      defenderCenterBefore,
      defender.homeCenterH3Index,
    ]);

    this.emitMapChanged([
      battle.targetH3Index,
      attackerCenterBefore,
      attacker.homeCenterH3Index,
      defenderCenterBefore,
      defender.homeCenterH3Index,
    ]);
    this.emitArmyUpdate(attacker.id);
    this.emitArmyUpdate(defender.id);
    this.emitHexDetailUpdate(attacker.id, battle.targetH3Index);
    this.emitHexDetailUpdate(defender.id, battle.targetH3Index);
    await Promise.all([
      this.persistPlayerState(attacker.id),
      this.persistPlayerState(defender.id),
    ]);
  }

  private projectSurvivorsComposition(
    composition: SoldierBucket[],
    survivorTargetCount: number,
  ): SoldierBucket[] {
    const totalCount = this.sumCompositionCount(composition);
    if (totalCount <= 0 || composition.length === 0) return [];

    const clampedTarget = Math.max(1, Math.min(Math.round(survivorTargetCount), totalCount));

    // Allocate remaining counts proportionally across buckets
    let assigned = 0;
    const result: Array<{ bucket: SoldierBucket; newCount: number; fraction: number }> = [];

    for (const bucket of composition) {
      const exact = (bucket.count / totalCount) * clampedTarget;
      const floor = Math.floor(exact);
      result.push({ bucket, newCount: floor, fraction: exact - floor });
      assigned += floor;
    }

    // Distribute remainder by largest fractional parts
    const remainder = clampedTarget - assigned;
    result.sort((a, b) => b.fraction - a.fraction || b.bucket.count - a.bucket.count);
    for (let i = 0; i < remainder; i++) {
      result[i % result.length].newCount += 1;
    }

    return result
      .map(({ bucket, newCount }) => {
        if (newCount <= 0) return null;
        return {
          type: bucket.type,
          count: newCount,
        } satisfies SoldierBucket;
      })
      .filter((b): b is SoldierBucket => b !== null);
  }

  private recordAttackLog(
    userId: string,
    h3Index: string,
    result: BattleResult,
    myDead: number,
    mySurvivors: number,
  ): void {
    const logs = this.battleLogs.get(userId) ?? [];
    logs.push({
      h3Index,
      id: randomUUID(),
      myDead,
      mySurvivors,
      result,
      timestamp: this.nowIso(),
      type: 'ATTACK',
    });
    this.battleLogs.set(userId, logs);
  }

  private recordScoutLog(
    userId: string,
    h3Index: string,
    result: ScoutStatus,
    revealedCount: number,
    burnedSupportCount?: number,
    minCount?: number,
    maxCount?: number,
    errorMarginPercent?: number,
    revealedComposition?: SoldierBucket[],
  ): void {
    const logs = this.battleLogs.get(userId) ?? [];
    logs.push({
      burnedSupportCount,
      errorMarginPercent,
      h3Index,
      id: randomUUID(),
      maxCount,
      minCount,
      result,
      revealedBs: revealedCount,
      revealedComposition,
      revealedCount,
      timestamp: this.nowIso(),
      type: 'SCOUT',
    });
    this.battleLogs.set(userId, logs);
  }

  private emitArmyUpdate(userId: string): void {
    this.emitUserEvent(userId, 'army_update', this.getArmyUpdate(userId));
  }

  private emitHexDetailUpdate(userId: string, h3Index: string): void {
    this.emitUserEvent(userId, 'hex_detail_update', this.getHexDetail(userId, h3Index));
  }

  private emitMapChanged(h3Indexes: Array<string | null | undefined>): void {
    const uniqueIndexes = Array.from(
      new Set(h3Indexes.filter((h3Index): h3Index is string => Boolean(h3Index))),
    );
    if (uniqueIndexes.length > 0) {
      // Prefer Redis pub/sub when available for cross-instance distribution
      if (this.redisService?.isEnabled) {
        void this.redisService
          .publish('map_hexes_changed', JSON.stringify({ hexIndexes: uniqueIndexes }))
          .then((published) => {
            if (!published) {
              this.events.emit('map_hexes_changed', { hexIndexes: uniqueIndexes });
            }
          });
      } else {
        this.events.emit('map_hexes_changed', { hexIndexes: uniqueIndexes });
      }
    }
  }

  private emitTerritoryUpdate(userId: string): void {
    this.emitUserEvent(userId, 'territory_update', this.getTerritoryUpdate(userId));
  }

  private emitUserEvent(userId: string, event: string, payload: unknown): void {
    if (this.redisService?.isEnabled) {
      void this.redisService
        .publish(`user_event:${userId}`, JSON.stringify({ event, payload, userId }))
        .then((published) => {
          if (!published) {
            this.events.emit('user_event', { event, payload, userId });
          }
        });
      return;
    }

    this.events.emit('user_event', {
      event,
      payload,
      userId,
    });
  }

  private countOwnedNeighbors(ownerId: string, h3Index: string): number {
    return this.getNeighborIndexes(h3Index).filter(
      (neighbor) => this.hexes.get(neighbor)?.ownerId === ownerId,
    ).length;
  }

  private findBestOverlappingOutpost(
    component: string[],
    candidates: TerritoryRecord[],
    usedOutpostIds: Set<string>,
  ): TerritoryRecord | undefined {
    let bestMatch: TerritoryRecord | undefined;
    let bestOverlap = 0;

    for (const candidate of candidates) {
      if (usedOutpostIds.has(candidate.id)) {
        continue;
      }

      const overlap = component.filter((h3Index) => candidate.hexIndexes.has(h3Index)).length;
      if (overlap > bestOverlap) {
        bestMatch = candidate;
        bestOverlap = overlap;
      }
    }

    return bestOverlap > 0 ? bestMatch : undefined;
  }

  private buildConnectedComponents(h3Indexes: string[]): string[][] {
    const remaining = new Set(h3Indexes);
    const owned = new Set(h3Indexes);
    const components: string[][] = [];

    while (remaining.size > 0) {
      const iterator = remaining.values().next();
      const start = iterator.value as string;
      remaining.delete(start);

      const queue = [start];
      const component: string[] = [];

      while (queue.length > 0) {
        const current = queue.shift() as string;
        component.push(current);

        for (const neighbor of this.getNeighborIndexes(current)) {
          if (owned.has(neighbor) && remaining.has(neighbor)) {
            remaining.delete(neighbor);
            queue.push(neighbor);
          }
        }
      }

      components.push(component);
    }

    return components;
  }

  private chooseRepresentativeHex(hexIndexes: string[]): string {
    return [...hexIndexes].sort((left, right) => left.localeCompare(right))[0];
  }

  private getNeighborIndexes(h3Index: string): string[] {
    return gridDisk(h3Index, 1).filter((neighbor) => neighbor !== h3Index);
  }

  private getOwnedHexOrThrow(userId: string, h3Index: string): HexRecord {
    const hex = this.hexes.get(h3Index);
    if (!hex || hex.ownerId !== userId) {
      throw new BadRequestException('The hexagon is not owned by the current player.');
    }

    return hex;
  }

  private getOwnedTerritoryOrThrow(userId: string, territoryId: string): TerritoryRecord {
    const territory = this.territories.get(territoryId);
    if (!territory || territory.ownerId !== userId) {
      throw new BadRequestException('Unknown territory.');
    }

    return territory;
  }

  private getTerritoryForHex(h3Index: string): TerritoryRecord | undefined {
    for (const territory of this.territories.values()) {
      if (territory.hexIndexes.has(h3Index)) {
        return territory;
      }
    }

    return undefined;
  }

  private getHomeTerritory(userId: string): TerritoryRecord | undefined {
    return this.getPlayerTerritories(userId).find((territory) => territory.type === 'HOME');
  }

  private getOutpostTerritories(userId: string): TerritoryRecord[] {
    return this.getPlayerTerritories(userId).filter((territory) => territory.type === 'OUTPOST');
  }

  private getPlayerTerritories(userId: string): TerritoryRecord[] {
    return Array.from(this.territories.values()).filter(
      (territory) => territory.ownerId === userId,
    );
  }

  private getOwnedHexes(userId: string): HexRecord[] {
    return Array.from(this.hexes.values()).filter((hex) => hex.ownerId === userId);
  }

  private getUserOrThrow(userId: string): UserState {
    const user = this.users.get(userId);
    if (!user) {
      throw new UnauthorizedException('Unknown player.');
    }

    return user;
  }

  private updateWinningBattleStat(userId: string, battleCount: number): void {
    const player = this.getUserOrThrow(userId);
    player.stats.biggestBattleBs = Math.max(player.stats.biggestBattleBs, battleCount);
  }

  private assertCoordinatesInHex(
    latitude: number,
    longitude: number,
    h3Index: string,
  ): void {
    const computedIndex = latLngToCell(latitude, longitude, H3_RESOLUTION);
    if (computedIndex !== h3Index) {
      throw new BadRequestException('Coordinates do not match the selected H3 cell.');
    }
  }

  private assertPlayerStandingInHex(userId: string, h3Index: string): void {
    if (!this.isPlayerStandingInHex(userId, h3Index)) {
      throw new BadRequestException('The player is not physically present in the target hexagon.');
    }
  }

  private isPlayerStandingInHex(userId: string, h3Index: string): boolean {
    const player = this.getUserOrThrow(userId);
    if (!player.lastLocation || player.lastLocation.h3Index !== h3Index) {
      return false;
    }

    const ageMs = Date.now() - this.parseTimestamp(player.lastLocation.updatedAt, 'updatedAt');
    return ageMs <= LOCATION_TTL_MS && !player.lastLocation.isMocked;
  }

  private computeDistanceMeters(
    latitudeA: number,
    longitudeA: number,
    latitudeB: number,
    longitudeB: number,
  ): number {
    const earthRadiusMeters = 6_371_000;
    const toRadians = (value: number) => (value * Math.PI) / 180;
    const dLatitude = toRadians(latitudeB - latitudeA);
    const dLongitude = toRadians(longitudeB - longitudeA);
    const a =
      Math.sin(dLatitude / 2) ** 2 +
      Math.cos(toRadians(latitudeA)) *
        Math.cos(toRadians(latitudeB)) *
        Math.sin(dLongitude / 2) ** 2;
    return 2 * earthRadiusMeters * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
  }

  private ensureHexRecord(h3Index: string): HexRecord {
    const existingHex = this.hexes.get(h3Index);
    if (existingHex) {
      return existingHex;
    }

    const createdHex: HexRecord = {
      changedAt: this.nowIso(),
      garrisonComposition: [],
      h3Index,
      ownerId: null,
      territoryId: null,
    };
    this.hexes.set(h3Index, createdHex);
    return createdHex;
  }

  private ensureNicknameAvailable(nickname: string, ignoredUserId?: string): void {
    const nicknameOwner = this.nicknameOwners.get(this.normalizeNickname(nickname));
    if (nicknameOwner && nicknameOwner !== ignoredUserId) {
      throw new BadRequestException('Nickname is already in use.');
    }
  }

  private normalizeNickname(nickname: string): string {
    return nickname.trim().toLocaleLowerCase();
  }

  private nowIso(): string {
    return new Date().toISOString();
  }

  private optionalString(value: unknown): string | null {
    if (value === undefined || value === null) {
      return null;
    }

    if (typeof value !== 'string') {
      throw new BadRequestException('Expected a string value.');
    }

    const trimmed = value.trim();
    return trimmed.length > 0 ? trimmed : null;
  }

  private optionalPositiveInteger(value: unknown): number | null {
    if (value === undefined || value === null) {
      return null;
    }

    if (typeof value !== 'number' || !Number.isInteger(value) || value <= 0) {
      throw new BadRequestException('Expected a positive integer.');
    }

    return value;
  }

  private parseTimestamp(value: string, fieldName: string): number {
    const timestamp = Date.parse(value);
    if (Number.isNaN(timestamp)) {
      throw new BadRequestException(`${fieldName} must be a valid ISO timestamp.`);
    }

    return timestamp;
  }

  private requireBoolean(value: unknown, fieldName: string): boolean {
    if (typeof value !== 'boolean') {
      throw new BadRequestException(`${fieldName} must be a boolean.`);
    }

    return value;
  }

  private determineSoldierTypeFromBluetoothId(bluetoothId: string): SoldierType {
    let hash = 0;
    for (let i = 0; i < bluetoothId.length; i++) {
      hash = ((hash << 5) - hash + bluetoothId.charCodeAt(i)) | 0;
    }
    // 1 in 6 (~16.7%) is SUPPORT, 5 in 6 (~83.3%) is WARRIOR
    return Math.abs(hash) % 6 === 0 ? 'SUPPORT' : 'WARRIOR';
  }

  private requireEnum<T extends string>(
    value: unknown,
    allowed: readonly T[],
    fieldName: string,
  ): T {
    if (typeof value !== 'string' || !allowed.includes(value as T)) {
      throw new BadRequestException(
        `${fieldName} must be one of: ${allowed.join(', ')}.`,
      );
    }

    return value as T;
  }

  private requireH3Index(value: unknown, fieldName: string): string {
    if (typeof value !== 'string' || !isValidCell(value.trim())) {
      throw new BadRequestException(`${fieldName} must be a valid H3 cell index.`);
    }

    return value.trim();
  }

  private requireNickname(value: unknown): string {
    const nickname = this.requireString(value, 'nickname');
    if (nickname.length < 3 || nickname.length > 24) {
      throw new BadRequestException('Nickname must be between 3 and 24 characters long.');
    }

    return nickname;
  }

  private requireNumber(value: unknown, fieldName: string): number {
    if (typeof value !== 'number' || !Number.isFinite(value)) {
      throw new BadRequestException(`${fieldName} must be a valid number.`);
    }

    return value;
  }

  private requirePositiveInteger(value: unknown, fieldName: string): number {
    if (
      typeof value !== 'number' ||
      !Number.isInteger(value) ||
      !Number.isFinite(value) ||
      value <= 0
    ) {
      throw new BadRequestException(`${fieldName} must be a positive integer.`);
    }

    return value;
  }

  private requireString(value: unknown, fieldName: string): string {
    if (typeof value !== 'string') {
      throw new BadRequestException(`${fieldName} must be a string.`);
    }

    const trimmed = value.trim();
    if (trimmed.length === 0) {
      throw new BadRequestException(`${fieldName} cannot be empty.`);
    }

    return trimmed;
  }

  private touchHex(h3Index: string): void {
    const hex = this.hexes.get(h3Index);
    if (hex) {
      hex.changedAt = this.nowIso();
    }
  }

  private touchHexes(h3Indexes: Array<string | null | undefined>): void {
    for (const h3Index of h3Indexes) {
      if (h3Index) {
        this.touchHex(h3Index);
      }
    }
  }

  // --- Helpers for Soldier Composition (Buckets) ---

  private sumCompositionCount(composition: SoldierBucket[]): number {
    return composition.reduce((sum, bucket) => sum + bucket.count, 0);
  }

  private sumCompositionBs(composition: SoldierBucket[]): number {
    // 1:1 unit power
    return this.sumCompositionCount(composition);
  }

  private getOrCreateReserveBucket(userId: string, type: SoldierType): SoldierBucket {
    let reserves = this.playerArmies.get(userId);
    if (!reserves) {
      reserves = [];
      this.playerArmies.set(userId, reserves);
    }
    let bucket = reserves.find((b) => b.type === type);
    if (!bucket) {
      bucket = { type, count: 0 };
      reserves.push(bucket);
    }
    return bucket;
  }

  private requireCompositionArray(
    value: unknown,
    fieldName: string,
    options?: { minItems?: number },
  ): SoldierBucket[] {
    if (!Array.isArray(value)) {
      throw new BadRequestException(`${fieldName} must be an array of buckets.`);
    }
    if (options?.minItems && value.length < options.minItems) {
      throw new BadRequestException(
        `${fieldName} must contain at least ${options.minItems} bucket(s).`,
      );
    }
    return value.map((item, index) => {
      if (typeof item !== 'object' || item === null) {
        throw new BadRequestException(`${fieldName}[${index}] must be a valid bucket object.`);
      }
      const type = this.requireEnum<SoldierType>(
        item.type,
        ['WARRIOR', 'SUPPORT'],
        `${fieldName}[${index}].type`,
      );
      const count = this.requirePositiveInteger(item.count, `${fieldName}[${index}].count`);
      return { type, count };
    });
  }

  private requireReserveComposition(
    userId: string,
    requested: SoldierBucket[],
    fieldName: string,
  ): SoldierBucket[] {
    const reserves = this.playerArmies.get(userId) ?? [];
    return this.validateSufficientBuckets(reserves, requested, `${fieldName} exceeds available reserves.`);
  }

  private requireGarrisonComposition(
    h3Index: string,
    requested: SoldierBucket[],
    fieldName: string,
  ): SoldierBucket[] {
    const hex = this.hexes.get(h3Index);
    const garrison = hex?.garrisonComposition ?? [];
    return this.validateSufficientBuckets(garrison, requested, `${fieldName} exceeds stationed garrison.`);
  }

  private validateSufficientBuckets(
    source: SoldierBucket[],
    requested: SoldierBucket[],
    errorMessage: string,
  ): SoldierBucket[] {
    for (const req of requested) {
      const src = source.find((b) => b.type === req.type);
      if (!src || src.count < req.count) {
        throw new BadRequestException(errorMessage);
      }
    }
    return requested;
  }

  private removeFromReserveComposition(userId: string, toRemove: SoldierBucket[]): void {
    const reserves = this.playerArmies.get(userId) ?? [];
    this.deductBuckets(reserves, toRemove);
  }

  private addToReserveComposition(userId: string, toAdd: SoldierBucket[]): void {
    let reserves = this.playerArmies.get(userId);
    if (!reserves) {
      reserves = [];
      this.playerArmies.set(userId, reserves);
    }
    this.addBuckets(reserves, toAdd);
  }

  private removeFromGarrisonComposition(h3Index: string, toRemove: SoldierBucket[]): void {
    const hex = this.ensureHexRecord(h3Index);
    this.deductBuckets(hex.garrisonComposition, toRemove);
  }

  private addToGarrisonComposition(h3Index: string, toAdd: SoldierBucket[]): void {
    const hex = this.ensureHexRecord(h3Index);
    this.addBuckets(hex.garrisonComposition, toAdd);
  }

  private deductBuckets(target: SoldierBucket[], toRemove: SoldierBucket[]): void {
    for (const rem of toRemove) {
      const bucket = target.find((b) => b.type === rem.type);
      if (bucket) {
        bucket.count -= rem.count;
        if (bucket.count <= 0) {
          const idx = target.indexOf(bucket);
          if (idx >= 0) target.splice(idx, 1);
        }
      }
    }
  }

  private addBuckets(target: SoldierBucket[], toAdd: SoldierBucket[]): void {
    for (const add of toAdd) {
      let bucket = target.find((b) => b.type === add.type);
      if (!bucket) {
        bucket = { type: add.type, count: 0 };
        target.push(bucket);
      }
      bucket.count += add.count;
    }
  }
}
