### 1. Game World and Territory Types (Map)
*   **Hexagonal Grid:** The world is divided into fixed hexagons with a side length of 200 meters.
*   **GPS Presence Requirements:**
    *   **Requires Physical Presence (100% on-site):** Offensive actions (attacking an enemy hexagon), espionage (scouting), and claiming free hexagons require you to physically stand in the given hexagon with the mobile app. It is impossible to attack or scout foreign sectors from your desk.
    *   **Remote Management Allowed (No Physical Presence Needed):** Managing your already owned sectors – sending reinforcements from reserves into an owned hexagon's garrison and withdrawing units from the garrison back to reserves – can be done remotely from anywhere using either the mobile app or the web client.
*   **Home Territory (Main Base):** A contiguous cluster of your hexagons connected to your designated Center.
*   **Outpost Territory (Bases from Trips):** Any standalone hexagon or cluster of hexagons of yours that is not connected to your Home Territory.
*   **Game Goal:** Build both of these territories, strategically push their borders, and climb the leaderboard.

### 2. Army Recruitment (Scanning) and Unit Classes
*   **Bluetooth Recruitment:** You scan the surroundings by walking outside. Every unique Bluetooth ID found permanently generates one soldier for your reserve.
*   **Unit-Count Calculations & Combat Value:** All game calculations and combat values are based purely on unit count. Both unit classes fight equally in combat (1 unit = 1 combat power in attack and defense).
*   **Two Soldier Classes (Asymmetric 1:5 Ratio):** Unit type is permanently determined by a deterministic hash of the Bluetooth ID:
    *   **Warrior (approx. 83.3% / 5 in 6):** Primary combat force. Used for physical attacks and garrison defense.
    *   **Support (approx. 16.7% / 1 in 6):** Rare utility units used for radar jamming (defense), espionage/scouting (offense), and zero-loss outpost logistics. They also fully contribute to combat strength when defending or attacking.

### 3. Attack and Accessibility Rules
*   **Free (Gray) Hexagon:** You arrive at the location and instantly claim it (with or without initial garrison). It does not need to neighbor anything you already own.
*   **Occupied (Enemy) Hexagon:** You can attack it with your entire or part of current army (reserve), provided you are physically standing in it.
*   **Consequence:** The adjacency rule does not apply to attacks. A new player can arrive and attack any hexagon on the map – including those lying deep inside someone else's territory. No territory is 100% impenetrable, which prevents older players from locking down the map.

### 4. Espionage, Radar Jamming, and Fog of War
*   **Free Intelligence (0 Defending Supports):**
    *   If an enemy hexagon has **zero Support units** stationed in its garrison, it generates no electronic jamming.
    *   An attacker physically standing on the hex sees the **exact total number of defending soldiers for free** without deploying any Support units.
*   **Jamming Fog of War (1+ Defending Supports):**
    *   Stationed Support units act as a permanent passive electronic countermeasure (radar jammer). Defending Support units **do not die or get consumed** during enemy reconnaissance attempts.
    *   If the attacker has not sent any Support reconnaissance against a jammed hex, the army size remains completely hidden (**"??? Soldiers"**).
*   **Jamming Strength (Percentage-Based Levels):**
    *   Jamming severity is determined by the **percentage share of Support units** in the total garrison (Warriors + Supports):
        *   **0% Supports (0 units):** Level 0 (0% error — exact count visible for free).
        *   **1% – 10% Supports:** Level 1 (±15% estimation error).
        *   **11% – 20% Supports:** Level 2 (±30% estimation error).
        *   **21% – 30% Supports:** Level 3 (±45% estimation error).
        *   **31%+ Supports:** Level 4 Cap (±60% estimation error).
*   **Active Scouting & Progressive Refinement (Attacker):**
    *   Requires physical presence on the target hexagon.
    *   **Cost & Consumption:** Every deployed attacking Support unit is **permanently consumed (burned)** from the attacker's reserve.
    *   **Counter-Jamming Effect (1 Support = –1 Jamming Level):**
        *   Sending the 1st Support unit breaks total blindness ("???") and reduces the effective jamming by 1 level, revealing an estimated interval `[min, max]`.
        *   The attacker can progressively dispatch additional Support units (e.g., send 1 now, see the estimate, and send another 1 to narrow down the range).
        *   When enough Support units have been deployed to reduce jamming to Level 0, the **exact total soldier count** is revealed.
        *   **Overmatching Bonus (+1 Extra Support):** If the attacker commits 1 additional Support unit beyond what is required to reach Level 0, the **exact garrison breakdown** (number of Warriors vs. Supports) is exposed.

### 5. Remote Logistics and Garrison Management
You can manage the garrison of any of your already owned hexagons at any time without physical presence, from both the mobile application and the web client:
*   **Reinforcing Home Territory:** Reinforcements sent from your reserve to any sector in your Home Territory arrive instantly and at 100% strength (free of charge).
*   **Reinforcing Outpost Territory (Transmission Toll):** Reinforcements sent to an Outpost Territory travel through hostile/neutral space and require a choice:
    *   **Support Sacrifice:** Permanently destroy (burn) 1 Support unit from your reserve to transmit reinforcements at 100% strength without losses.
    *   **Transmission Tax (Percentage Losses):** If no Support unit is sacrificed, 20% of the dispatched soldiers perish during transit.
*   **Withdrawing Garrison:** You can withdraw stationed soldiers from the garrison back into your reserves remotely from anywhere without physical presence.

### 6. Combat Evaluation, Instant Resolution, and Adjacency Bonus
*   **Instant Clash:** Battles occur immediately when an attacker confirms an attack on-site. Combat is evaluated instantly against the garrison stationed in the hexagon at that moment. All units (Warriors and Supports) contribute their full unit count to battle power.
*   **Defender Notification:** The defender does not actively react in real time during the clash; instead, they immediately receive the battle outcome (survivors / casualties) via real-time WebSocket events and detailed Combat Reports (Battle Logs).
*   **Massive Adjacency Bonus (+100%):** Every hexagon of yours (in both Home and Outpost territories) gains +100% to its defense for each additional hexagon of yours that neighbors it.
    *   *Example 1:* If you have 2 connected hexagons on a trip, each of them has a neighbor and gains +100% to defense.
    *   *Example 2:* A sector in the middle of a large base, which is fully surrounded by 6 of your hexagons, receives an extreme bonus of +600% to its defense.
*   **Result:** The larger effective power wins. The defeated army is permanently destroyed. The winning army's remaining soldiers stay in the hexagon as the garrison.