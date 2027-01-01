### 1. Game World and Territory Types (Map)
*   **Hexagonal Grid:** The world is divided into fixed hexagons with a side length of 200 meters.
*   **GPS Presence Requirements:**
    *   **Requires Physical Presence (100% on-site):** Offensive actions (attacking an enemy hexagon), espionage (scouting), and claiming free hexagons require you to physically stand in the given hexagon with the mobile app. It is impossible to attack or scout foreign sectors from your desk.
    *   **Remote Management Allowed (No Physical Presence Needed):** Managing your already owned sectors – sending reinforcements from reserves into an owned hexagon's garrison and withdrawing units from the garrison back to reserves – can be done remotely from anywhere using either the mobile app or the web client.
*   **Home Territory (Main Base):** A contiguous cluster of your hexagons connected to your designated Center.
*   **Outpost Territory (Bases from Trips):** Any standalone hexagon or cluster of hexagons of yours that is not connected to your Home Territory.
*   **Game Goal:** Build both of these territories, strategically push their borders, and climb the leaderboard.

### 2. Army Recruitment (Scanning)
*   **Bluetooth Recruitment:** You scan the surroundings by walking outside. Every unique Bluetooth ID found generates one soldier for your reserve.
*   **Unit-Count Calculations:** All game calculations and combat values are based purely on unit count.
*   **Two Soldier Classes:** Exactly two unit types, permanently determined by the Bluetooth ID (e.g., even/odd):
    *   **Warrior:** Universal combat force. Used for physical attacks as well as guarding hexagons.
    *   **Support:** Utility units used in espionage and logistical support roles.

### 3. Attack and Accessibility Rules
*   **Free (Gray) Hexagon:** You arrive at the location and instantly claim it (with or without initial garrison). It does not need to neighbor anything you already own.
*   **Occupied (Enemy) Hexagon:** You can attack it with your entire or part of current army (reserve), provided you are physically standing in it.
*   **Consequence:** The adjacency rule does not apply to attacks. A new player can arrive and attack any hexagon on the map – including those lying deep inside someone else's territory. No territory is 100% impenetrable, which prevents older players from locking down the map.

### 4. Espionage and Fog of War
*   Enemy hexagons are shrouded. You can see they are occupied, but you do not know the number of soldiers guarding them (total count = Warriors + Supports).
*   **Scouting:** Before you attack, you can deploy a Support unit on-site to discover the total number of defending soldiers (Warriors + Supports). The cost is 1 Support unit.
*   **Countermeasures (Blocking Scout):** The defender can block scouting attempts by stationing Support units in the garrison. Blocking a scout costs 5 Support units. If scouting is blocked, you must risk a blind attack.

### 5. Remote Logistics and Garrison Management
You can manage the garrison of any of your already owned hexagons at any time without physical presence, from both the mobile application and the web client:
*   **Reinforcing Home Territory:** Reinforcements sent from your reserve to any sector in your Home Territory arrive instantly and at 100% strength (free of charge).
*   **Reinforcing Outpost Territory (Transmission Toll):** Reinforcements sent to an Outpost Territory travel through hostile/neutral space and require a choice:
    *   **Support Sacrifice:** Permanently destroy (burn) 1 Support unit from your reserve to transmit reinforcements at 100% strength without losses.
    *   **Transmission Tax (Percentage Losses):** If no Support unit is sacrificed, 20% of the dispatched soldiers perish during transit.
*   **Withdrawing Garrison:** You can withdraw stationed soldiers from the garrison back into your reserves remotely from anywhere without physical presence.

### 6. Combat Evaluation, Instant Resolution, and Adjacency Bonus
*   **Instant Clash:** Battles occur immediately when an attacker confirms an attack on-site. Combat is evaluated instantly against the garrison stationed in the hexagon at that moment.
*   **Defender Notification:** The defender does not actively react in real time during the clash; instead, they immediately receive the battle outcome (survivors / casualties) via real-time WebSocket events and detailed Combat Reports (Battle Logs).
*   **Massive Adjacency Bonus (+100%):** Every hexagon of yours (in both Home and Outpost territories) gains +100% to its defense for each additional hexagon of yours that neighbors it.
    *   *Example 1:* If you have 2 connected hexagons on a trip, each of them has a neighbor and gains +100% to defense.
    *   *Example 2:* A sector in the middle of a large base, which is fully surrounded by 6 of your hexagons, receives an extreme bonus of +600% to its defense.
*   **Result:** The larger effective power wins. The defeated army is permanently destroyed. The winning army's remaining soldiers stay in the hexagon as the garrison.
