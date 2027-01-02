# Technical Architecture Design: Geo-MMO Strategy

This document defines the technology stack, workload distribution between client and server, and the complete API interface specification for a mobile game built on the Uber H3 hexagonal grid (resolution 9). The design strictly respects the 7 proposed UI screens and game mechanics.

---

## 1. Proposed Technology Overview (Tech Stack)

### Client Side (Flutter Application)
*   **Framework:** Flutter (Dart) – ensures cross-platform development for iOS and Android with native performance for 2D graphics.
*   **Map Display:** `mapbox_maps_flutter` built on **Mapbox Maps SDKs for Mobile** with a dark, futuristic Mapbox vector style. The SDK provides native GPU-accelerated map rendering, camera and gesture handling, runtime style layers for game overlays, and MAU-based billing.
*   **Local Geomathematics:** `h3_flutter` – C-port of the Uber H3 library integrated into Dart via FFI. It enables instant conversion of GPS coordinates to hexagon indices directly on the device.
*   **Geolocation & Sensors:** `geolocator` – acquiring precise GPS coordinates with spoofed location detection (`isMocked`) enabled.
*   **Environment Scanning:** `flutter_blue_plus` – low-level Bluetooth Low Energy (BLE) management for passive capturing of surrounding broadcasts in both foreground and background.
*   **Network Communication:** `web_socket_channel` (encrypted WebSockets) for the real-time game loop and `http` / `dio` for standard REST requests.
*   **Monetization:** `google_mobile_ads` (Google AdMob) – implementation of a static advertisement banner at the bottom of the map, handled safely via `SafeArea`.
*   **Keep-Alive Services:** `wakelock_plus` (preventing screen dimming while walking) and `flutter_background_service` (ensuring stable BLE scanning in a pocket).

### Web Client (React Application)
*   **Framework:** React with Vite, Tailwind CSS, and Lucide icons.
*   **Map Rendering:** Leaflet / Mapbox with H3 hexagon visualization.
*   **Network Communication:** Socket.io client and REST API. Allows remote territory and garrison management (sending reinforcements from reserves to owned sectors without physical GPS presence).

### Server Side (Authoritative Game Server)
*   **Runtime & Framework:** Node.js / TypeScript + **NestJS** – robust modular architecture with excellent built-in support for WebSockets (`@nestjs/websockets`).
*   **Real-time Network Layer:** Socket.io integrated into NestJS – ensures a persistent, bidirectional connection, multiplexing, and room management (rooms for specific map regions).
*   **Spatial Mathematics:** `h3-js` (Node.js bindings) – validation of hexagon neighborhoods and background bonus calculations on the server side.
*   **Persistent Storage:** **PostgreSQL + PostGIS** – relational database for secure storage of user accounts, grid ownership, and the history of unique Bluetooth IDs. The server stores aggregated army compositions:
    - Per-player reserves are stored in the `player_armies` table as a JSONB `reservesComposition` (buckets grouped by unit type: `WARRIOR` / `SUPPORT` with unit count).
    - Per-hex garrisons are stored in `hexes.garrisonComposition` (JSONB) as an array of buckets `{ type, count }`.
*   **In-Memory Cache & Distribution:** **Redis** – lightning-fast management of online player positions and distribution of map state changes across server instances using Redis Pub/Sub.

### External Infrastructure
*   **Firebase Cloud Messaging (FCM) & APNs:** Delivery of background push notifications (alerts for an approaching or completed attack).

---

## 2. Computational Distribution Architecture (Client vs. Server)

To achieve maximum game smoothness, save mobile phone battery, and minimize data transfer, the architecture is designed so that the client performs the maximum possible visual and deterministic calculations locally. The server acts exclusively as an **authoritative data storage and rules validator (Anticheat)**.

### What the Client (Flutter / Web) Calculates and Processes:
1.  **Geometry Rendering:** The server sends only clean text H3 indices (e.g., `"891f1a1c62fffff"`) to the application. Using `h3_flutter` (or `h3-js` in web), the client locally calculates the exact latitudes and longitudes of all 6 vertices of the hexagon and publishes them into runtime `GeoJSON` sources rendered through `fill` and `line` style layers above the base map.
2.  **Local Recruitment Calculation:** When the BLE radar captures the MAC address / UUID of a device, the client locally calculates a deterministic hash yielding a 1:5 ratio (~16.7% Support, ~83.3% Warrior) to classify the unit. The captured Bluetooth ID is sent to the server for uniqueness verification and persistent recruitment.
3.  **Bonus Calculation for UI:** When expanding an owned hexagon in the Context Panel (Screen 2), the client locally queries the H3 library for the indices of the 6 neighboring hexagons and compares them with the list of its owned fields. It immediately prints the background bonus (**+100%** defense per owned neighbor) onto the UI without burdening the server with a query.

### What the Server (NestJS) Strictly Calculates and Verifies:
1.  **Validation of BLE ID Uniqueness (Anti-Cheat):** The server holds a historical index of all Bluetooth IDs that a given player has ever scanned. When the client sends a recruitment request, the server verifies whether the player is scanning this ID for the first time. If the ID is unique, the server aggregates the new soldier into the player's reserves.
2.  **Authoritative Instant Combat Simulation:** The combat calculation takes place exclusively on the server based on unit count. All units (Warriors and Supports) contribute 1:1 to combat power. The server evaluates battles instantly upon attack confirmation. It compares the attacker's army size with the defender's effective power (garrison count × (owned adjacent neighbors + 1)), instantly resolving casualties and ownership transfer.
3.  **Radar Jamming & Progressive Reconnaissance Calculation:**
    *   Evaluates the percentage share of Support units in the defender's garrison to determine the base Jamming Level (Level 0 = 0% error, Level 1 = ±15%, Level 2 = ±30%, Level 3 = ±45%, Level 4 = ±60%).
    *   Tracks deployed attacking Support units for progressive refinement (1 deployed Support cancels 1 Jamming Level). If Jamming Level reaches 0, exact count is returned; if overmatched by +1 Support, the full garrison composition is returned.
    *   Defending Support units remain in the garrison and are not consumed during enemy reconnaissance.
4.  **Verification of Physical GPS Presence (Where Required):** During offensive actions (attacking), scouting, and claiming free hexagons, the server compares the player's declared GPS coordinates (which passed the `isMocked` check on the client) with the actual boundaries of the target H3 hexagon. If the player is not physically standing in the hexagon, the server rejects the action. In contrast, remote reinforcement (`sendReinforcements`) and garrison management (`modifyGarrison`) do not require physical GPS presence.
5.  **Logistics & Territory Cluster Management:** The server monitors the integrity of territory clusters. If hexagons are captured or disconnected, graph algorithms recalculate connectivity into Home and Outpost territories. It also processes reinforcement logistics (applying 20% transit losses for Outposts or burning 1 Support unit from reserves for 100% transmission).

---

## 3. Complete Endpoint Specifications (API Contract)

### 3.1 REST API Endpoints (HTTP)
Used for asynchronous operations, account management, viewing history, and static overviews. All endpoints except registration require an `Authorization: Bearer <JWT_TOKEN>` header.

#### Onboarding / Welcome Screen (Screen 1)
*   **`POST /api/v1/auth/register`**
    *   **Description:** Registration of a new player or login via Apple/Google Sign-In.
    *   **Request Body:**
        ```json
        {
          "nickname": "Válečník99",
          "idToken": "eyJhbGciOiJSUzI1NiIs..."
        }
        ```
    *   **Response (201):**
        ```json
        {
          "userId": "d3b07384-d113-4956-a5e2-aa5988d8b28a",
          "token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9..."
        }
        ```

*   **`POST /api/v1/territory/establish`**
    *   **Description:** Establishing the very first hexagon (main base) upon launching the game for the first time.
    *   **Request Body:**
        ```json
        {
          "h3Index": "891f1a1c62fffff",
          "name": "Nová Citadela"
        }
        ```
    *   **Response (201):**
        ```json
        {
          "status": "success",
          "territoryId": "a1a2a3a4-b5b6-c7c8-d9e0-f1a2a3a4b5b6"
        }
        ```

#### Tactical Map (Screen 2)
*   **`POST /api/v1/territory/occupy`**
    *   **Description:** Occupies a free hexagon at the player's current GPS location. Creates a new Outpost Territory if the occupied hexagon is not adjacent to any existing territory.
    *   **Request Body:**
        ```json
        {
          "h3Index": "891f1a1c62fffff",
          "latitude": 50.0755,
          "longitude": 14.4378,
          "garrisonComposition": [
            { "type": "WARRIOR", "count": 3 }
          ],
          "territoryName": "Cabin Outpost"
        }
        ```
    *   **Response (201):**
        ```json
        {
          "status": "success",
          "territoryId": "outpost-123",
          "createdNewTerritory": true
        }
        ```

*   **`POST /api/v1/territory/reinforce`**
    *   **Description:** Sends reinforcements from reserves into an already owned hexagon without requiring physical GPS presence (available from mobile and web).
    *   **Request Body:**
        ```json
        {
          "targetH3Index": "891f1a1c62fffff",
          "composition": [
            { "type": "WARRIOR", "count": 5 }
          ],
          "burnSupportCount": 1
        }
        ```
    *   **Response (201):**
        ```json
        {
          "status": "success",
          "movedComposition": [{ "type": "WARRIOR", "count": 5 }],
          "lostComposition": [],
          "burnedSupportCount": 1
        }
        ```

*   **`GET /api/v1/hex/:h3Index`**
    *   **Description:** Loads authoritative data for the Tactical Map Context Panel. For enemy hexagons, includes jamming status and intelligence data (if 0 defending Supports, exact count is returned; if jammed, returns jamming level or last known scout intelligence).
    *   **Response (200) - Owned Hexagon Example:**
        ```json
        {
          "h3Index": "891f1a1c62fffff",
          "state": "OWNED",
          "territory": {
            "id": "home-id",
            "name": "Domovská základna",
            "type": "HOME"
          },
          "isCenter": true,
          "backgroundBonusPercent": 200,
          "garrison": {
            "soldierCount": 6,
            "composition": [
              { "type": "WARRIOR", "count": 5 },
              { "type": "SUPPORT", "count": 1 }
            ]
          },
          "reserve": [
            { "type": "WARRIOR", "count": 10 },
            { "type": "SUPPORT", "count": 2 }
          ]
        }
        ```
    *   **Response (200) - Enemy Hexagon Example (Jammed):**
        ```json
        {
          "h3Index": "891f1a1c62ffffa",
          "state": "ENEMY",
          "ownerName": "GeneralZod",
          "jamming": {
            "isJammed": true,
            "jammingLevel": 2,
            "hasSupportDefenders": true
          },
          "scoutIntel": {
            "status": "ESTIMATE",
            "minCount": 34,
            "maxCount": 46,
            "errorMarginPercent": 15,
            "supportsDeployed": 1
          }
        }
        ```

*   **`PATCH /api/v1/territory/:id/center`**
    *   **Description:** Changes the Center 👑 of the selected Home Territory.
    *   **Request Body:**
        ```json
        {
          "h3Index": "891f1a1c62fffff"
        }
        ```
    *   **Response (200):**
        ```json
        {
          "status": "success"
        }
        ```

#### Barracks (Screen 4)
*   **`GET /api/v1/barracks`**
    *   **Description:** Loading the complete state of the army for synchronization on any device.
    *   **Response (200):**
        ```json
        {
          "reserves": [
            { "type": "WARRIOR", "count": 25 },
            { "type": "SUPPORT", "count": 5 }
          ],
          "patrols": [
            {
              "h3Index": "891f1a1c62fffff",
              "territoryName": "Domovská základna",
              "soldierCount": 5
            }
          ]
        }
        ```

#### Territory Management (Screen 5)
*   **`GET /api/v1/territory/list`**
    *   **Description:** A list of all controlled territory clusters, divided by type.
    *   **Response (200):**
        ```json
        {
          "home": {
            "id": "home-id",
            "name": "Hlavní základna",
            "hexCount": 14,
            "centerH3Index": "891f1a1c62fffff"
          },
          "outposts": [
            {
              "id": "outpost-1",
              "name": "Chata u lesa",
              "hexCount": 3,
              "representativeH3Index": "891f1a1c62ffffe"
            }
          ]
        }
        ```

*   **`PATCH /api/v1/territory/:id/rename`**
    *   **Description:** Renaming a territory cluster (both Home Base and Outpost).
    *   **Request Body:**
        ```json
        {
          "name": "Válečná zóna Alfa"
        }
        ```
    *   **Response (200):**
        ```json
        { "status": "success" }
        ```

#### Battle Logs (Screen 6)
*   **`GET /api/v1/battle-logs`**
    *   **Description:** Loading battle history and scouting reports onto a timeline.
    *   **Response (200):**
        ```json
        [
          {
            "id": "log-1",
            "timestamp": "2026-07-17T14:30:00Z",
            "type": "ATTACK",
            "h3Index": "891f1a1c62fffff",
            "result": "VICTORY",
            "myDead": 3,
            "mySurvivors": 8
          },
          {
            "id": "log-2",
            "timestamp": "2026-07-17T12:15:00Z",
            "type": "SCOUT",
            "h3Index": "891f1a1c62ffffb",
            "result": "ESTIMATE",
            "minCount": 34,
            "maxCount": 46,
            "errorMarginPercent": 15,
            "burnedSupportCount": 1
          },
          {
            "id": "log-3",
            "timestamp": "2026-07-17T12:16:30Z",
            "type": "SCOUT",
            "h3Index": "891f1a1c62ffffb",
            "result": "EXACT",
            "revealedCount": 40,
            "burnedSupportCount": 1
          }
        ]
        ```

#### Settings & Profile (Screen 7)
*   **`GET /api/v1/profile`**
    *   **Description:** Loading the player's profile statistics.
    *   **Response (200):**
        ```json
        {
          "nickname": "Válečník99",
          "email": "user@email.com",
          "stats": {
            "hexesClaimed": 42,
            "biggestBattleUnits": 185,
            "scannedDevices": 341
          }
        }
        ```

*   **`PATCH /api/v1/profile/nickname`**
    *   **Description:** Changing the player's nickname with a uniqueness check on the server.
    *   **Request Body:**
        ```json
        {
          "nickname": "NovýNick123"
        }
        ```
    *   **Response (200):**
        ```json
        { "status": "success" }
        ```

---

### 3.2 WebSocket Gateway (Real-time Protocol)
The WebSocket connection is initiated on the Tactical Map (Screen 2) and remains active throughout the gameplay. The client and server communicate by sending JSON events through the established channel.

#### Direction: Client -> Server (Player Actions)

*   **Event: `request_map_snapshot`**
    *   **Usage:** Requests the complete state of all currently visible hexagons on the first connection.
    *   **Payload:**
        ```json
        {
          "visibleH3Indexes": [
            "891f1a1c62fffff",
            "891f1a1c62ffffe"
          ]
        }
        ```

*   **Event: `resume_session`**
    *   **Usage:** Requests synchronization after reconnecting following a network interruption or application resume.
    *   **Payload:**
        ```json
        {
          "lastSyncTimestamp": "2026-07-17T15:30:25Z"
        }
        ```

*   **Event: `map_subscribe`**
    *   **Usage:** Requests H3 indexes newly entering the map cache.
    *   **Payload:**
        ```json
        {
          "visibleH3Indexes": ["891f1a1c62fffff", "891f1a1c62ffffe", "891f1a1c62ffffd"]
        }
        ```

*   **Event: `location_update`**
    *   **Usage:** Periodic update of the player's location to highlight the current hexagon and validate movement speed (Anti-Cheat).
    *   **Payload:**
        ```json
        {
          "latitude": 50.0755,
          "longitude": 14.4378,
          "h3Index": "891f1a1c62fffff",
          "isMocked": false
        }
        ```

*   **Event: `recruit_device`**
    *   **Usage:** Sending one captured Bluetooth ID from the BLE Radar (Screen 3) to the server for uniqueness validation and persistent recruitment.
    *   **Payload:**
        ```json
        {
          "bluetoothId": "4A:5F:6E:7D:8C:9B"
        }
        ```

*   **Event: `garrison_modify`**
    *   **Usage:** Deploying soldiers from reserves into a garrison or withdrawing them back to reserves on an owned hexagon remotely without physical GPS presence.
    *   **Payload:**
        ```json
        {
          "h3Index": "891f1a1c62fffff",
          "action": "DEPLOY",
          "composition": [
            { "type": "WARRIOR", "count": 2 }
          ]
        }
        ```

*   **Event: `send_reinforcements`**
    *   **Usage:** Remote reinforcement. Sending reinforcements from reserves to any already owned sector without requiring physical GPS presence (available from mobile and web).
    *   **Payload:**
        ```json
        {
          "targetH3Index": "891f1a1c62ffffb",
          "composition": [
            { "type": "WARRIOR", "count": 3 }
          ],
          "burnSupportCount": 1
        }
        ```
        *(If target is an Outpost and `burnSupportCount` is `null`, 20% transit losses are applied. If `burnSupportCount > 0`, that many Support units are removed from reserves instead and the soldiers arrive at 100% capacity.)*

*   **Event: `scout_hex`**
    *   **Usage:** Activating reconnaissance or progressive refinement on an enemy hexagon (requires physical GPS presence on the target hex). Server permanently burns 1 (or specified count of) Support unit from the attacker's reserve and reduces effective jamming by that amount.
    *   **Payload:**
        ```json
        {
          "targetH3Index": "891f1a1c62ffffa",
          "supportCount": 1
        }
        ```

*   **Event: `attack_hex`**
    *   **Usage:** Initiating an attack on an occupied enemy hexagon (requires physical presence). Combat is evaluated immediately against the stationed garrison. All units (Warriors + Supports) participate equally.
    *   **Payload:**
        ```json
        {
          "targetH3Index": "891f1a1c62ffffa",
          "attackerComposition": [
            { "type": "WARRIOR", "count": 4 }
          ]
        }
        ```

---

#### Direction: Server -> Client (State Updates & Notifications)

*   **Event: `map_grid_update`**
    *   **Usage:** Incremental grid update for changed or newly requested hexagons.
    *   **Payload:**
        ```json
        {
          "hexagons": [
            {
              "h3Index": "891f1a1c62fffff",
              "ownerName": "Nepřítel01",
              "color": "#E53935",
              "hasGarrison": true,
              "isCenter": false
            }
          ]
        }
        ```

*   **Event: `hex_detail_update`**
    *   **Usage:** Sends the full authoritative state of a single hexagon for the currently opened Context Panel.
    *   **Payload (Enemy Hexagon Example):**
        ```json
        {
          "h3Index": "891f1a1c62ffffa",
          "state": "ENEMY",
          "ownerName": "Nepřítel01",
          "jamming": {
            "isJammed": true,
            "jammingLevel": 2,
            "hasSupportDefenders": true
          },
          "intel": {
            "level": "ESTIMATE",
            "minCount": 34,
            "maxCount": 46,
            "errorMarginPercent": 15
          }
        }
        ```

*   **Event: `army_update`**
    *   **Usage:** Transmitted whenever the player's reserve composition changes.
    *   **Payload:**
        ```json
        {
          "reserveCount": 30,
          "reserveBs": 30,
          "patrolCount": 18
        }
        ```

*   **Event: `territory_update`**
    *   **Usage:** Transmitted whenever territory boundaries or count of hexes change.
    *   **Payload:**
        ```json
        {
          "territories": {
            "home": {
              "id": "home-id",
              "name": "Hlavní základna",
              "hexCount": 14,
              "centerH3Index": "891f1a1c62fffff"
            },
            "outposts": []
          }
        }
        ```

*   **Event: `scout_result`**
    *   **Usage:** Immediate response to a `scout_hex` request reflecting the newly reached intelligence level.
    *   **Payload - Progressive Estimate Example:**
        ```json
        {
          "targetH3Index": "891f1a1c62ffffa",
          "status": "ESTIMATE",
          "minCount": 34,
          "maxCount": 46,
          "errorMarginPercent": 15,
          "effectiveJammingLevel": 1,
          "burnedSupportCount": 1
        }
        ```
    *   **Payload - Fully Resolved Example:**
        ```json
        {
          "targetH3Index": "891f1a1c62ffffa",
          "status": "EXACT",
          "revealedCount": 40,
          "effectiveJammingLevel": 0,
          "burnedSupportCount": 1,
          "composition": [
            { "type": "WARRIOR", "count": 32 },
            { "type": "SUPPORT", "count": 8 }
          ]
        }
        ```

*   **Event: `battle_result`**
    *   **Usage:** Immediate outcome of a resolved attack for both attacker and defender.
    *   **Payload:**
        ```json
        {
          "battleId": "b1b2c3d4-e5f6-7a8b-9c0d-1e2f3a4b5c6d",
          "h3Index": "891f1a1c62ffffa",
          "result": "VICTORY",
          "myDeadCount": 2,
          "mySurvivors": [
            { "type": "WARRIOR", "count": 4 }
          ]
        }
        ```