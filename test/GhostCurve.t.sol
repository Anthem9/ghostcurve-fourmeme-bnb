// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {MiniTest} from "./utils/MiniTest.sol";
import {GhostCurveEngine} from "../contracts/GhostCurveEngine.sol";
import {GhostCurveTypes as T} from "../contracts/GhostCurveTypes.sol";
import {OpenFourGhostTradeModule} from "../contracts/OpenFourGhostTradeModule.sol";
import {OpenFourGhostCustomData} from "../contracts/OpenFourGhostCustomData.sol";
import {OpenFourTypes, ModuleEncodeSchema} from "../contracts/interfaces/OpenFourInterfaces.sol";
import {MockQuoteERC20} from "../contracts/mocks/MockQuoteERC20.sol";

/// @title GhostCurveTest
/// @notice Core functional tests for BNB memecoins, 4Stock ERC-20 Stock Memes, gasless EIP-712
///         stealth relayers, OpenFour module schemas/hooks, and selective-disclosure club proofs.
contract GhostCurveTest is MiniTest {
    GhostCurveEngine internal engine;
    MockQuoteERC20 internal fourStock;
    address internal feeRecipient = address(0xFEE1);
    address internal creator = address(0xC0DE);
    address internal aliceDepositor = address(0xA11CE);
    address internal bobDepositor = address(0xB0B);
    address internal relayer = address(0x7E1A);

    uint256 internal constant ALICE_STEALTH_PK = 0x111111;
    uint256 internal constant ALICE_REVEAL_PK = 0x222222;
    uint256 internal constant BOB_STEALTH_PK = 0x333333;
    uint256 internal constant BOB_REVEAL_PK = 0x444444;

    address internal aliceStealth;
    address internal aliceRevealSigner;
    address internal bobStealth;
    address internal bobRevealSigner;

    function setUp() public {
        engine = new GhostCurveEngine(feeRecipient);
        fourStock = new MockQuoteERC20("4Stock NVDA", "4NVDA");
        aliceStealth = vm.addr(ALICE_STEALTH_PK);
        aliceRevealSigner = vm.addr(ALICE_REVEAL_PK);
        bobStealth = vm.addr(BOB_STEALTH_PK);
        bobRevealSigner = vm.addr(BOB_REVEAL_PK);

        vm.deal(aliceDepositor, 50 ether);
        vm.deal(bobDepositor, 50 ether);
        vm.deal(relayer, 1 ether);
    }

    function _defaultBnbConfig() internal pure returns (T.LaunchConfig memory cfg) {
        // Calibrated directly to live BSC Four.meme TokenManager2 bonding curve:
        // 800,000,000 sale tokens, 17.018 BNB graduation cap, 100 bps (1%) fee,
        // V_q = 5.828084 BNB, V_t = 1,073,972,389 tokens.
        cfg = T.LaunchConfig({
            name: "GhostDoge",
            symbol: "GDOGE",
            quoteAsset: address(0),
            virtualQuoteReserve: 5.828084 ether,
            virtualTokenReserve: 1_073_972_389 ether,
            maxSaleTokens: 800_000_000 ether,
            graduationQuote: 17.018 ether,
            commitDuration: 120,
            revealDuration: 60,
            maxGhostSupplyBps: 2500, // 25% hard public cap = 200M tokens
            tradingFeeBps: 100,      // 1.00% matching Four.meme TokenManager2
            nonRevealSlashBps: 500,  // 5% griefing slash -> 100% LP reserve
            postGhostAntiSniperBps: 300, // 3% initial decaying post-Ghost surcharge
            antiSniperBlocks: 20,
            allowDecoyTickets: true,
            tierAmounts: [uint256(0.05 ether), 0.25 ether, 1 ether, 5 ether]
        });
    }

    function testBnbCalibrationMatchesLiveFourMemeTokenManager2() public {
        vm.prank(creator);
        uint256 lid = engine.createGhostLaunch(_defaultBnbConfig());

        // Fast-forward past empty Ghost Window and settle so public curve opens cleanly
        vm.warp(block.timestamp + 181);
        engine.settleGhostWindow(lid);
        // Move past post-Ghost anti-sniper blocks to compare pure 1% Four.meme fee
        vm.roll(block.number + 25);

        address buyer = address(0x1234);
        vm.deal(buyer, 2 ether);
        vm.prank(buyer);
        uint256 tokensOut = engine.publicBuy{value: 1 ether}(lid, 1 ether, 0, buyer);

        // Live BSC TokenManagerHelper3.tryBuy(0xc221...ffff, 0, 1e18) returned 155,956,352.6323 tokens
        // Verify our calibrated constant-product engine matches within 0.05%!
        uint256 liveTokensOut = 155_956_352_632_317_357_000_000_000;
        uint256 diff = tokensOut > liveTokensOut ? tokensOut - liveTokensOut : liveTokensOut - tokensOut;
        assertLe(diff * 10_000 / liveTokensOut, 5, "Curve must match live TokenManager2 within 5 bps");
    }

    function testEndToEndStealthCommitRelayedRevealUniformSettleAndClaim() public {
        vm.prank(creator);
        uint256 lid = engine.createGhostLaunch(_defaultBnbConfig());

        bytes32 saltA = keccak256("alice-secret-salt");
        bytes32 saltB = keccak256("bob-secret-salt");
        bytes32 commitA = engine.computeCommitment(lid, 2, aliceStealth, aliceRevealSigner, 80_000_000 ether, false, saltA);
        bytes32 commitB = engine.computeCommitment(lid, 2, bobStealth, bobRevealSigner, 80_000_000 ether, false, saltB);

        // Phase I: Both commit Tier 2 (1.0 BNB) — zero stealth address revealed on-chain
        vm.prank(aliceDepositor);
        uint256 tA = engine.commitTicket{value: 1 ether}(lid, 2, commitA);
        vm.prank(bobDepositor);
        uint256 tB = engine.commitTicket{value: 1 ether}(lid, 2, commitB);

        // Verify stealth addresses have ZERO balance and are NOT stored on-chain during commit
        assertEq(engine.getTicket(lid, tA).stealthRecipient, address(0), "Stealth hidden during commit");
        assertEq(aliceStealth.balance, 0, "Alice stealth holds 0 BNB gas");

        // Phase II: Reveal via gasless EIP-712 relayer (Alice) and direct (Bob)
        vm.warp(block.timestamp + 125);
        uint256 relayerFee = 0.005 ether; // 0.5% relayer tip
        uint256 deadline = block.timestamp + 30;
        bytes32 digest = engine.relayAuthDigest(lid, tA, relayer, relayerFee, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ALICE_REVEAL_PK, digest);

        vm.prank(relayer);
        engine.revealTicketWithRelayer(
            lid, tA, aliceStealth, aliceRevealSigner, 80_000_000 ether, false, saltA, relayerFee, deadline, v, r, s
        );

        vm.prank(bobDepositor);
        engine.revealTicket(lid, tB, bobStealth, bobRevealSigner, 80_000_000 ether, false, saltB);

        // Phase III: Atomic Uniform-Clearing Settlement
        vm.warp(block.timestamp + 65);
        engine.settleGhostWindow(lid);

        T.LaunchState memory L = engine.getLaunch(lid);
        assertTrue(L.settled, "Launch must be settled");
        assertGt(L.uniformClearingPrice, 0, "Uniform clearing price set");

        // Permissionless delivery to stealth addresses (neither stealth address needs BNB gas!)
        vm.prank(relayer);
        engine.claimStealthAllocation(lid, tA);
        vm.prank(relayer);
        engine.claimStealthAllocation(lid, tB);

        uint256 balA = engine.stealthTokenBalances(lid, aliceStealth);
        uint256 balB = engine.stealthTokenBalances(lid, bobStealth);
        assertGt(balA, 80_000_000 ether, "Alice stealth tokens delivered");
        assertGt(balB, 80_000_000 ether, "Bob stealth tokens delivered");

        // Verify exact uniform clearing price equality (ratio of tokens == ratio of net deposits)
        uint256 priceA = (0.995 ether * 1e18) / balA;
        uint256 priceB = (1.0 ether * 1e18) / balB;
        uint256 priceDiff = priceA > priceB ? priceA - priceB : priceB - priceA;
        assertLe(priceDiff, 2, "Uniform clearing price must match within 2 wei rounding");

        // Relayer withdraws tip
        uint256 relayerBefore = relayer.balance;
        vm.prank(relayer);
        engine.withdrawRefund(lid);
        assertEq(relayer.balance - relayerBefore, relayerFee, "Relayer received exact fee");
    }

    function testGraduationCapRefundsExcessAndLocksCurve() public {
        vm.prank(creator);
        uint256 lid = engine.createGhostLaunch(_defaultBnbConfig());

        vm.warp(block.timestamp + 185);
        engine.settleGhostWindow(lid);
        vm.roll(block.number + 25);

        address whale = address(0x8888);
        vm.deal(whale, 25 ether);
        vm.prank(whale);
        engine.publicBuy{value: 22 ether}(lid, 22 ether, 1, whale);

        T.LaunchState memory L = engine.getLaunch(lid);
        assertTrue(L.graduated, "Launch must graduate at 17.018 BNB");
        assertEq(L.fundsRaised, 17.018 ether, "Curve raised exact graduation cap");
        assertGt(engine.pendingRefunds(lid, whale), 4 ether, "Excess BNB refunded cleanly");

        // Post-graduation buys must revert
        vm.prank(whale);
        vm.expectRevert(T.AlreadyGraduated.selector);
        engine.publicBuy{value: 0.1 ether}(lid, 0.1 ether, 0, whale);
    }

    function testFourStockErc20StockMemeLaunchAndSellExit() public {
        // 4Stock ERC-20 Stock Meme calibrated to Four.meme 10,000 USDT / 4Stock graduation curve
        T.LaunchConfig memory cfg = T.LaunchConfig({
            name: "4NVDA Meme",
            symbol: "NVDA4M",
            quoteAsset: address(fourStock),
            virtualQuoteReserve: 3_424.8 ether,
            virtualTokenReserve: 1_073_972_389 ether,
            maxSaleTokens: 800_000_000 ether,
            graduationQuote: 10_000 ether,
            commitDuration: 90,
            revealDuration: 60,
            maxGhostSupplyBps: 2500,
            tradingFeeBps: 100,
            nonRevealSlashBps: 500,
            postGhostAntiSniperBps: 200,
            antiSniperBlocks: 10,
            allowDecoyTickets: true,
            tierAmounts: [uint256(50 ether), 250 ether, 1_000 ether, 2_500 ether]
        });

        vm.prank(creator);
        uint256 lid = engine.createGhostLaunch(cfg);

        fourStock.mint(aliceDepositor, 5_000 ether);
        vm.startPrank(aliceDepositor);
        fourStock.approve(address(engine), 5_000 ether);
        bytes32 salt = keccak256("4stock-salt");
        bytes32 cm = engine.computeCommitment(lid, 2, aliceStealth, aliceRevealSigner, 1 ether, false, salt);
        uint256 tid = engine.commitTicket(lid, 2, cm);
        vm.stopPrank();

        vm.warp(block.timestamp + 95);
        vm.prank(relayer);
        engine.revealTicket(lid, tid, aliceStealth, aliceRevealSigner, 1 ether, false, salt);

        vm.warp(block.timestamp + 65);
        engine.settleGhostWindow(lid);
        engine.claimStealthAllocation(lid, tid);

        uint256 stealthTokens = engine.stealthTokenBalances(lid, aliceStealth);
        assertGt(stealthTokens, 0, "Stealth received 4Stock meme tokens");

        // Stealth exits half position to a brand-new payout address (zero link to aliceDepositor)
        address freshPayout = address(0x9999);
        vm.prank(aliceStealth);
        uint256 quoteOut = engine.publicSell(lid, stealthTokens / 2, 1, freshPayout);
        assertGt(quoteOut, 400 ether, "Stealth exit paid in 4Stock ERC-20");
        assertEq(fourStock.balanceOf(freshPayout), quoteOut, "Fresh payout received exact 4Stock");
    }

    function testDecoyChaffTicketRefundsCleanlyWithZeroCurveDistortion() public {
        vm.prank(creator);
        uint256 lid = engine.createGhostLaunch(_defaultBnbConfig());

        bytes32 saltReal = keccak256("real");
        bytes32 saltDecoy = keccak256("decoy");
        bytes32 cReal = engine.computeCommitment(lid, 2, aliceStealth, aliceRevealSigner, 0, false, saltReal);
        bytes32 cDecoy = engine.computeCommitment(lid, 2, bobStealth, bobRevealSigner, 0, true, saltDecoy);

        vm.prank(aliceDepositor);
        uint256 tReal = engine.commitTicket{value: 1 ether}(lid, 2, cReal);
        vm.prank(bobDepositor);
        uint256 tDecoy = engine.commitTicket{value: 1 ether}(lid, 2, cDecoy);

        // During commit phase, mempool observers see 2.0 BNB committed — indistinguishable!
        assertEq(engine.getLaunch(lid).totalCommittedQuote, 2 ether, "Observers see 2 BNB total");

        vm.warp(block.timestamp + 125);
        engine.revealTicket(lid, tReal, aliceStealth, aliceRevealSigner, 0, false, saltReal);
        engine.revealTicket(lid, tDecoy, bobStealth, bobRevealSigner, 0, true, saltDecoy);

        vm.warp(block.timestamp + 65);
        engine.settleGhostWindow(lid);

        // Only Alice's 1.0 BNB moved the curve; Bob's 1.0 BNB decoy had ZERO curve impact!
        T.LaunchState memory L = engine.getLaunch(lid);
        assertEq(L.revealedRealCount, 1, "1 real ticket");
        assertEq(L.revealedDecoyCount, 1, "1 decoy ticket");
        assertEq(L.batchCurveQuote, 1 ether, "Decoy did not distort curve");

        // Bob's stealth address withdraws 100% of decoy deposit
        uint256 beforeBob = bobStealth.balance;
        vm.prank(bobStealth);
        engine.withdrawRefund(lid);
        assertEq(bobStealth.balance - beforeBob, 1 ether, "Decoy refunded 100%");
    }

    function testOpenFourTradeModuleAndCustomDataSchemaParity() public {
        OpenFourGhostTradeModule tradeMod = new OpenFourGhostTradeModule();
        OpenFourGhostCustomData customData = new OpenFourGhostCustomData();
        address mockToken = address(0x7001);
        address mockCore = address(0xC04E);
        address lpVault = address(0x1111);

        bytes memory tradeParams = abi.encode(uint64(120), uint64(60), uint16(2500), uint16(300), uint32(20), address(engine), lpVault);
        tradeMod.init(mockToken, mockCore, tradeParams, "1.0.0");

        // 1. Check ITagDescriptor
        (bytes8 tagId, string memory tag, string memory ver) = tradeMod.descriptor();
        assertEq(tag, "module.trade.ghost_curve", "Exact OpenFour trade tag");
        assertEq(ver, "1.0.0", "Version snapshot");
        assertEq(bytes32(tagId), bytes32(bytes8(keccak256("module.trade.ghost_curve"))), "Exact tagId");

        // 2. Check IOpenFourModuleSchema auto-UI descriptors
        ModuleEncodeSchema memory schema = tradeMod.moduleEncodeSchema();
        assertEq(schema.kind, "trade", "Trade schema kind");
        assertEq(schema.params.length, 7, "7 auto-rendered Boost UI params");
        assertEq(schema.params[0].name, "commitDuration", "Param 0 name");
        assertEq(schema.params[2].name, "maxGhostSupplyBps", "Param 2 name");

        // 3. Sniper blocked during Ghost Window; GhostCurveEngine router allowed up to 25% cap
        OpenFourTypes.TradeContext memory sniperCtx = OpenFourTypes.TradeContext({
            token: mockToken,
            trader: address(0xBAD),
            amount: 50_000_000 ether,
            isBuy: true,
            timestamp: block.timestamp + 10,
            blockNumber: block.number,
            remainingForSale: 800_000_000 ether,
            totalRaised: 0,
            curveQuote: 0.5 ether,
            proof: ""
        });
        OpenFourTypes.TradeResult memory sniperRes = tradeMod.evaluate(sniperCtx);
        assertFalse(sniperRes.allowed, "Direct sniper must be blocked during Ghost Window");

        OpenFourTypes.TradeContext memory routerCtx = sniperCtx;
        routerCtx.trader = address(engine);
        OpenFourTypes.TradeResult memory routerRes = tradeMod.evaluate(routerCtx);
        assertTrue(routerRes.allowed, "Authorized GhostCurve router allowed");
        assertEq(routerRes.maxAmount, 200_000_000 ether, "Router capped at 25% maxGhostSupplyBps");

        // 4. After Ghost Window settles, public trading opens with linear decaying anti-sniper FeeTier
        vm.warp(block.timestamp + 185);
        vm.roll(100);
        vm.prank(address(engine));
        tradeMod.markGhostSettled();

        OpenFourTypes.TradeContext memory postCtx = sniperCtx;
        postCtx.timestamp = block.timestamp;
        postCtx.blockNumber = 110; // Halfway through 20-block decay -> 150 bps (half of 300 bps)
        OpenFourTypes.TradeResult memory postRes = tradeMod.evaluate(postCtx);
        assertTrue(postRes.allowed, "Public trading allowed after Ghost Window");
        assertEq(postRes.fees.length, 1, "Anti-sniper fee tier active");
        assertEq(postRes.fees[0].bps, 150, "Decayed linearly to 150 bps at block +10");
        assertEq(postRes.fees[0].recipient, lpVault, "Fee routed to LP vault");

        // 5. CustomData module tracks 4Stock -> bStock SIH graduation cutover
        address mockBStock = address(0xB570);
        customData.init(mockToken, mockCore, abi.encode(uint256(1), true, mockBStock), "1.0.0");
        assertEq(customData.moduleEncodeSchema().params.length, 3, "3 customData UI params");

        vm.prank(mockCore);
        customData.afterHook(
            OpenFourTypes.TradeHookContext({
                token: mockToken,
                trader: aliceStealth,
                requestedAmount: 100 ether,
                executedAmount: 100 ether,
                isBuy: true,
                timestamp: block.timestamp,
                blockNumber: block.number,
                curveQuote: 1 ether,
                traderQuote: 1.01 ether,
                proof: ""
            })
        );
        assertEq(customData.publicBuyCount(), 1, "afterHook recorded buy");

        vm.prank(mockCore);
        customData.onMigrate(
            OpenFourTypes.MigrateHookContext({
                vault: lpVault,
                token: mockToken,
                quoteAsset: address(fourStock),
                creator: creator,
                totalRaised: 10_000 ether,
                remainingForSale: 0,
                timestamp: block.timestamp
            })
        );
        assertTrue(customData.migrated(), "onMigrate recorded graduation");
        assertEq(customData.targetBStockAsset(), mockBStock, "bStock cutover tracked");
    }

    function testSelectiveDisclosureStealthClubMerkleProof() public {
        vm.prank(creator);
        uint256 lid = engine.createGhostLaunch(_defaultBnbConfig());

        // Construct a 2-leaf sorted Merkle tree of stealth holder snapshots
        uint256 aliceBal = 150_000_000 ether;
        uint256 bobBal = 20_000_000 ether;
        bytes32 leafA = keccak256(abi.encodePacked(lid, aliceStealth, aliceBal));
        bytes32 leafB = keccak256(abi.encodePacked(lid, bobStealth, bobBal));
        bytes32 root = leafA <= leafB ? keccak256(abi.encodePacked(leafA, leafB)) : keccak256(abi.encodePacked(leafB, leafA));

        bytes32 clubId = keccak256("FOUR_MEME_WHALE_CLUB");
        uint256 minBal = 100_000_000 ether;
        vm.prank(creator);
        engine.registerClubRoot(lid, clubId, root, minBal);

        // Alice proves club eligibility via her stealth key + Merkle proof (zero link to aliceDepositor!)
        bytes32 sessionNullifier = keccak256("telegram-session-001");
        bytes32 structHash = keccak256(abi.encode(engine.CLUB_CLAIM_TYPEHASH(), lid, clubId, sessionNullifier, minBal));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", engine.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ALICE_STEALTH_PK, digest);

        bytes32[] memory proof = new bytes32[](1);
        proof[0] = leafB;

        bool verified = engine.verifyStealthClubMembership(
            lid, clubId, aliceStealth, aliceBal, sessionNullifier, proof, v, r, s
        );
        assertTrue(verified, "Stealth whale club membership verified");
        assertTrue(engine.usedClubNullifiers(sessionNullifier), "Nullifier burned against replay");
    }
}
