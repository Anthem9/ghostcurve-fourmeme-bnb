# GhostCurve — Anti-Sniper Sealed-Launch & Stealth-Exit Bonding-Curve Engine for Four.meme & OpenFour

> **BNB Privacy Hackathon (HackQuest) · Track 2728: `Four.meme — Private Moves, Public Memes`**  
> **Live Interactive Workbench:** Zero-CDN single-file app in [`docs/index.html`](./docs/index.html)  
> **Simulation & Telemetry Notice:** All on-chain execution in this prototype uses local Foundry EVM simulation and synthetic assets (zero mainnet deployment or spend), paired with **live read-only BNB Smart Chain RPC telemetry** against Four.meme production `TokenManager2` (`0x5c952063c7fc8610FFDB798152D69F0B9550762b`) and `TokenManagerHelper3` (`0xF251F83e40a78868FcfA3FA4599Dad6494E46034`).

---

## Why GhostCurve Matters

Every 2.5 minutes on BNB Smart Chain, Four.meme's `TokenManager2` processes hundreds of `TokenCreate`, `TokenPurchase`, and `TokenSale` events across over **5,466 BNB** in active bonding-curve liquidity (verified live at BSC block `#141752400`). Yet every standard launch leaks four critical signals in plaintext:

1. **Block-0 Mempool Sniping**: Bots front-run honest launches on the bonding curve, pushing retail entry prices up `45%–160%+` before dumping.
2. **Whale & KOL Copytrade Doxxing**: Public `TokenPurchase(token, buyer, ...)` logs expose primary wallets, conviction sizes, and exit timings to Arkham/GMGN copytrade trackers.
3. **Odd-Size & Gas-Funding Graph Clustering**: Even fresh burner wallets are immediately re-linked by odd BNB amounts (`3.7421 BNB`) or direct gas funding from a primary address.
4. **Dev Stealth-Bundle Fear ("Opaque Rug Anxiety")**: Pure black-box privacy without a public supply ceiling invites dev insider bundling.

**GhostCurve solves all four at once** — delivering *Private Moves* for traders and creators while preserving *Public Memes* (auditable supply caps, uniform clearing price, and exact wei conservation).

---

## 1. Privacy & Threat Model (30% Rubric Weight)

### Explicit Privacy & Verifiability Matrix

| Information Element | During Commit Window | At Reveal & Settlement | Who Can See It? | How Anyone Verifies the Rules |
| :--- | :--- | :--- | :--- | :--- |
| **Primary Wallet ↔ Stealth Recipient** | **Private** (Keccak-256 hash) | **Unlinked** (EIP-5564 stealth + EIP-712 gasless relayer) | Buyer only (holds spend/view keys; depositor never signs at reveal) | On-chain commitment preimage + EIP-712 `revealSigner` recovery |
| **Real Demand vs. Decoy Chaff** | **Private** (bit-identical tickets) | Revealed after commit lock; decoys refund 100% | Hidden from mempool bots during commit window | Decoys add `0` to `totalRevealedRealNetQuote` & move curve by `0` |
| **Exact Odd Trade Sizing** | **Quantized** (4 fixed tiers S/M/L/XL) | Fixed bucket denomination only | Observers only see tier bucket, never arbitrary odd balances | `commitTicket` reverts with `InvalidDepositAmount()` on odd amounts |
| **Ghost Supply Cap & Clearing Price** | **Public** at launch creation | **Public & Uniform** (0-wei reveal-order edge) | Everyone (prevents hidden dev bundling) | `tokensSold <= maxSaleTokens * maxGhostSupplyBps / 10000` & 1 sweep |
| **Token-Gated Club Eligibility** | **Selective Disclosure** | **Merkle Proof + Session Nullifier** | Community verifies `balance >= minBalance` without primary wallet | `verifyStealthClubMembership` checks Merkle root + single-use nullifier |

### Threat Model & Mitigations (All 8 Vectors Proven in `test/GhostCurveAdversarial.t.sol`)

1. **Block-0 Mempool Sniper**: `publicBuy()` reverts (`NotSettled()`) and `OpenFourGhostTradeModule.evaluate()` returns `allowed = false` (`GhostWindowActiveOnlyBatchRouter`) until Ghost Window settlement completes.
2. **Amount-Fingerprinting Graph Clusterer**: Strict 4-tier fixed denominations (`S / M / L / XL`) eliminate odd-size correlation.
3. **Reveal-Order Gas War / Last-Mover Sniping**: `settleGhostWindow()` executes **one atomic bonding-curve sweep**; every valid ticket receives the **exact same uniform clearing price** (`<= 2 wei` rounding across 256 fuzz runs, `0-wei` advantage for revealing first).
4. **Dev / Whale Insider Stealth Bundling**: Enforces a hard, publicly readable `maxGhostSupplyBps` ceiling (default `2500` = 25% of 800M bonding supply, hard-capped at `5000` bps). Oversubscribed batches scale every ticket fairly pro-rata and refund excess directly to stealth recipients.
5. **Free-Option Commit Griefing (Non-Reveal Withholding)**: Unrevealed tickets after `revealEnd` can be permissionlessly slashed via `slashUnrevealedTicket()`, routing `nonRevealSlashBps` (e.g., 5%) **100% into `slashedToLpReserve`** (bonding-curve LP depth, zero admin rent).
6. **Gas-Funding Correlation & Rogue Relayer Hijacking**: Buyers commit an ephemeral `revealSigner` inside the commitment hash and sign an EIP-712 `GhostRelayAuth` (EIP-2 low-`s` enforced). Any permissionless relayer submits the reveal and claims a capped tip (`<= 2%`), so the stealth recipient needs **0 BNB** prior to settlement and a rogue relayer cannot inflate fees or hijack `stealthRecipient`.
7. **Slippage-Trap Stranding**: `settleGhostWindow()` iteratively filters out any ticket whose `minTokensOut` exceeds its resulting pro-rata fill *before* mutating curve reserves, refunding 100% cleanly with zero stranded tokens.
8. **Club Proof Spoofing & Sybil Replay**: `verifyStealthClubMembership()` binds a sorted-pair Merkle proof of `(launchId, stealthAddr, balanceSnapshot)` to a stealth-signed single-use `sessionNullifier`.

---

## 2. Ecosystem Fit for Four.meme, OpenFour & BNB Chain (25% Rubric Weight)

GhostCurve is built **directly to Four.meme's live BSC mainnet bonding curve and OpenFour Launchpad OS**:

- **Authentic OpenFour Module Interface Parity** (aligned with [`four-meme-community/openfour-docs`](https://github.com/four-meme-community/openfour-docs)):
  - [`contracts/OpenFourGhostTradeModule.sol`](./contracts/OpenFourGhostTradeModule.sol) implements `IOpenFourTradeModule`, `IOpenFourModuleSchema`, and `ITagDescriptor` (`tag = "module.trade.ghost_curve"`). Its `moduleEncodeSchema()` returns 7 typed `ParamDescriptor` definitions so **OpenFour Hub & OpenFour Boost automatically render the creator configuration form with zero custom UI code**.
  - [`contracts/OpenFourGhostCustomData.sol`](./contracts/OpenFourGhostCustomData.sol) implements `IOpenFourCustomDataModule`, `IOpenFourModuleSchema`, and `ITagDescriptor` (`tag = "module.data.ghost_curve"`), recording post-Ghost `afterHook` telemetry and `onMigrate` graduation events.
- **Native BNB Memecoins + 4Stock ("Stock Meme") Support**:
  - `quoteAsset == address(0)` supports native BNB memecoins calibrated directly to Four.meme `TokenManager2` (`800,000,000` sale tokens, `17.018 BNB` graduation cap, `100 bps` trading fee — verified within **< 0.05%** of live BSC `TokenManagerHelper3.tryBuy(1 BNB) = 155,956,352.63 tokens`).
  - `quoteAsset == ERC20` supports USDT and **4Stock** Stock Memes (`10,000` quote graduation cap), with `OpenFourGhostCustomData.onMigrate()` emitting `GhostMigrationRecorded` metadata for **4Stock → bStock PancakeSwap V4 SIH** liquidity cutover.

---

## 3. Innovation (20% Rubric Weight)

1. **Fixed-Denomination Decoy Chaff inside Sealed Bonding-Curve Windows**: Unlike standard commit-reveal auctions where total committed BNB leaks demand before reveal, GhostCurve lets traders submit indistinguishable `isDecoy = true` tickets that refund 100% cleanly at reveal with zero curve impact.
2. **Reveal-Order-Invariant Atomic Curve Sweep + LP-Routed Griefing Slash**: Eliminates reveal-phase gas wars via single-price pro-rata curve clearing while neutralizing free-option withholding by routing non-reveal slashes directly into bonding-curve LP depth.
3. **Ephemeral `revealSigner` Gasless Stealth Delivery**: Decouples commit depositor, reveal authorization signer, and final EIP-5564 stealth recipient — eliminating BSC gas-funding graph leaks without requiring a trusted coordinator.
4. **Composable OpenFour Trade + CustomData + Selective-Disclosure Club Stack**: Bridges private launch entry directly into private token-gated memecoin communities via Merkle nullifiers.

---

## 4. Execution, Verification & Security Reasoning (15% Rubric Weight)

### Architecture Overview

```
contracts/
├── interfaces/OpenFourInterfaces.sol  # Authentic OpenFour Hub/Boost interfaces (ITagDescriptor, IOpenFourTradeModule, IOpenFourCustomDataModule, IOpenFourModuleSchema)
├── GhostCurveTypes.sol                # Shared structs, fixed tiers, custom errors, hard caps
├── GhostCurveEngine.sol               # Commit-reveal uniform-clearing curve, gasless EIP-712 relayer, LP slash, Merkle club verifier
├── OpenFourGhostTradeModule.sol       # Drop-in OpenFour TradeModule (blocks Ghost Window snipers + linear decaying post-Ghost FeeTier + schema)
├── OpenFourGhostCustomData.sol        # Drop-in OpenFour CustomDataModule (post-trade telemetry + 4Stock -> bStock SIH migration hook)
└── mocks/MockQuoteERC20.sol           # Synthetic 4Stock / USDT quote asset for testing
```

### Reproducible Local Verification Commands

```bash
# 1. Run full Foundry test suite (18 tests: 7 unit/OpenFour parity + 8 adversarial + 3 fuzz suites x 256 runs = 768 fuzz runs)
forge test -vv

# 2. Run zero-dependency Node.js cryptographic parity tests (Keccak-256, EIP-5564 secp256k1 stealth derivation, Merkle club, curve parity)
node scripts/stealth_crypto_test.mjs

# 3. Run live read-only BSC Mainnet Four.meme TokenManager2 & Helper3 telemetry check
node scripts/verify_bsc_telemetry.mjs

# 4. Launch the zero-CDN interactive workbench in any browser
open docs/index.html
```

Full logged output from all verification runs is preserved in [`VERIFICATION_LOG.txt`](./VERIFICATION_LOG.txt), and verified live BSC contract & HackQuest Track 2728 metadata is stored in [`TARGET_VERIFICATION.json`](./TARGET_VERIFICATION.json).

---

## 5. User Experience (10% Rubric Weight)

Open [`docs/index.html`](./docs/index.html) directly in any desktop or mobile browser (zero npm install, zero external CDNs, zero wallet sign-in required):

1. **Ghost Launch & Anti-Sniper Simulator**: Run a realistic 6-ticket BNB or 4Stock launch battle in one click, compare unprotected Block-0 sniping vs. GhostCurve uniform clearing on a live Canvas bonding curve, and inspect exact 0-wei conservation accounting.
2. **Live BSC Four.meme Telemetry**: Live read-only BSC JSON-RPC viewer for `TokenManager2` & `TokenManagerHelper3` with one-click curve import.
3. **Threat Model & Privacy Matrix**: Interactive 6-vector adversarial trace inspector mapped 1:1 to Foundry tests.
4. **OpenFour Hub & Boost Schema Builder**: Live auto-rendered creator form generating flat ABI-encoded `tradeParams` directly from `moduleEncodeSchema()`.
5. **Stealth Club Selective-Disclosure Gate**: Browser-native Keccak-256 Merkle proof + replay-protected nullifier verifier.

---

## Prior Work, Attribution, Known Limitations & Next Milestone

- **Prior Work & Attribution**:
  - OpenFour module interfaces (`ITagDescriptor`, `IOpenFourTradeModule`, `IOpenFourCustomDataModule`, `IOpenFourModuleSchema`, `OpenFourTypes`) are adapted from Four.meme's MIT-licensed [`four-meme-community/openfour-docs`](https://github.com/four-meme-community/openfour-docs).
  - Stealth address key derivation follows the public EIP-5564 dual-key ECDH specification.
  - All GhostCurve Solidity contracts, fixed-denomination decoy commit-reveal uniform-clearing curve logic, EIP-712 ephemeral relayer authorization, Foundry tests, Node.js parity tests, and browser workbench are **100% original work** created specifically for HackQuest Track 2728.
- **Known Limitations & Misuse Risks**:
  - *Timing & IP metadata*: Commits submitted directly from a user's RPC endpoint still expose IP-level metadata to the RPC provider unless routed via a private RPC or mixnet.
  - *Anonymity set size*: Fixed-denomination unlinkability scales with the number of concurrent tickets in each tier; low-participation launches have smaller anonymity sets.
  - *Post-exit re-linking*: If a stealth holder withdraws tokens and immediately transfers them back to their primary wallet, they break their own unlinkability.
  - *Misuse risk*: Privacy rails could be abused for wash-trading or illicit proceeds; GhostCurve mitigates this by keeping total supply caps, clearing prices, and aggregate curve flows 100% publicly auditable and allowing OpenFour presets to plug in compliance/allowlist validators (`Preset.validator`).
- **Next Milestone**: Deploy `OpenFourGhostTradeModule` and `OpenFourGhostCustomData` to BSC Testnet (Chain ID 97), register a preset via OpenFour Contract Hub validator review, and integrate ZK-SNARK club proofs (Groth16/Noir) so stealth club membership hides even the stealth address itself.

## License

MIT — see [`LICENSE`](./LICENSE).
