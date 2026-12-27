// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {MiniTest} from "./utils/MiniTest.sol";
import {GhostCurveEngine} from "../contracts/GhostCurveEngine.sol";
import {GhostCurveTypes as T} from "../contracts/GhostCurveTypes.sol";

/// @title GhostCurveAdversarialTest
/// @notice Explicit adversarial test suite proving defense against the 8 primary Four.meme / BSC
///         MEV, sniping, copytrading, insider-bundling, griefing, and replay threat vectors.
contract GhostCurveAdversarialTest is MiniTest {
    GhostCurveEngine internal engine;
    address internal feeRecipient = address(0xFEE1);
    address internal creator = address(0xC0DE);
    address internal sniper = address(0xBAD1);
    address internal honest1 = address(0xA11CE);
    address internal honest2 = address(0xB0B);
    address internal griefer = address(0x6666);
    address internal rogueRelayer = address(0x9999);

    uint256 internal constant PK_S1 = 0x10101;
    uint256 internal constant PK_R1 = 0x10102;
    uint256 internal constant PK_S2 = 0x20201;
    uint256 internal constant PK_R2 = 0x20202;
    uint256 internal constant PK_SNIPER = 0x30301;

    function setUp() public {
        engine = new GhostCurveEngine(feeRecipient);
        vm.deal(sniper, 100 ether);
        vm.deal(honest1, 100 ether);
        vm.deal(honest2, 100 ether);
        vm.deal(griefer, 100 ether);
        vm.deal(rogueRelayer, 10 ether);
    }

    function _launch() internal returns (uint256) {
        T.LaunchConfig memory cfg = T.LaunchConfig({
            name: "AntiSniperPepe",
            symbol: "ASPEPE",
            quoteAsset: address(0),
            virtualQuoteReserve: 5.828084 ether,
            virtualTokenReserve: 1_073_972_389 ether,
            maxSaleTokens: 800_000_000 ether,
            graduationQuote: 17.018 ether,
            commitDuration: 120,
            revealDuration: 60,
            maxGhostSupplyBps: 2500, // Hard 25% public ceiling = 200M tokens
            tradingFeeBps: 100,
            nonRevealSlashBps: 500,  // 5% slash to LP
            postGhostAntiSniperBps: 400,
            antiSniperBlocks: 20,
            allowDecoyTickets: true,
            tierAmounts: [uint256(0.05 ether), 0.25 ether, 1 ether, 5 ether]
        });
        vm.prank(creator);
        return engine.createGhostLaunch(cfg);
    }

    /// @notice Vector 1: Block-0 Sniper tries to call publicBuy before Ghost Window settles -> REVERTS.
    function testAttack1_Block0SniperBlockedDuringGhostWindow() public {
        uint256 lid = _launch();
        vm.prank(sniper);
        vm.expectRevert(T.NotSettled.selector);
        engine.publicBuy{value: 5 ether}(lid, 5 ether, 0, sniper);
    }

    /// @notice Vector 2: Amount-Fingerprinting / Odd-Size Injection blocked by fixed denomination tiers.
    function testAttack2_OddDepositSizeRejectedToPreventGraphFingerprinting() public {
        uint256 lid = _launch();
        bytes32 cm = keccak256("fake-commit");
        vm.prank(sniper);
        vm.expectRevert(T.InvalidDepositAmount.selector);
        engine.commitTicket{value: 1.337 ether}(lid, 2, cm);
    }

    /// @notice Vector 3: Reveal-Order Gas War — Sniper reveals FIRST in block 0 of reveal phase,
    ///         honest retail reveals LAST at second 59 -> Sniper gets EXACTLY 0-wei price advantage!
    function testAttack3_RevealOrderGasWarYieldsZeroPriceAdvantage() public {
        uint256 lid = _launch();
        address sniperStealth = vm.addr(PK_SNIPER);
        address honestStealth = vm.addr(PK_S1);

        bytes32 cSniper = engine.computeCommitment(lid, 2, sniperStealth, sniperStealth, 0, false, bytes32(uint256(1)));
        bytes32 cHonest = engine.computeCommitment(lid, 2, honestStealth, honestStealth, 0, false, bytes32(uint256(2)));

        vm.prank(sniper);
        uint256 tSniper = engine.commitTicket{value: 1 ether}(lid, 2, cSniper);
        vm.prank(honest1);
        uint256 tHonest = engine.commitTicket{value: 1 ether}(lid, 2, cHonest);

        // Sniper reveals immediately at commitEnd + 0s
        vm.warp(block.timestamp + 120);
        vm.prank(sniper);
        engine.revealTicket(lid, tSniper, sniperStealth, sniperStealth, 0, false, bytes32(uint256(1)));

        // Honest retail reveals at revealEnd - 1s
        vm.warp(block.timestamp + 59);
        vm.prank(honest1);
        engine.revealTicket(lid, tHonest, honestStealth, honestStealth, 0, false, bytes32(uint256(2)));

        vm.warp(block.timestamp + 2);
        engine.settleGhostWindow(lid);
        engine.claimStealthAllocation(lid, tSniper);
        engine.claimStealthAllocation(lid, tHonest);

        // EXACT token equality: 0-wei advantage for front-running reveal!
        assertEq(
            engine.stealthTokenBalances(lid, sniperStealth),
            engine.stealthTokenBalances(lid, honestStealth),
            "Sniper and honest buyer MUST get identical tokens regardless of reveal order"
        );
    }

    /// @notice Vector 4: Dev / Whale Insider Stealth-Bundling — Attacker commits 15 BNB across 3 XL
    ///         tickets trying to swallow >70% of supply; engine enforces hard 25% public ceiling +
    ///         pro-rata fairness for honest retail buyer!
    function testAttack4_InsiderStealthBundleCappedAtAuditableSupplyCeiling() public {
        uint256 lid = _launch();
        address s1 = address(0x5001);
        address s2 = address(0x5002);
        address s3 = address(0x5003);
        address h1 = vm.addr(PK_S1);

        vm.startPrank(sniper);
        uint256 t1 = engine.commitTicket{value: 5 ether}(lid, 3, engine.computeCommitment(lid, 3, s1, s1, 0, false, bytes32(uint256(11))));
        uint256 t2 = engine.commitTicket{value: 5 ether}(lid, 3, engine.computeCommitment(lid, 3, s2, s2, 0, false, bytes32(uint256(12))));
        uint256 t3 = engine.commitTicket{value: 5 ether}(lid, 3, engine.computeCommitment(lid, 3, s3, s3, 0, false, bytes32(uint256(13))));
        vm.stopPrank();

        vm.prank(honest1);
        uint256 th = engine.commitTicket{value: 1 ether}(lid, 2, engine.computeCommitment(lid, 2, h1, h1, 0, false, bytes32(uint256(14))));

        vm.warp(block.timestamp + 125);
        engine.revealTicket(lid, t1, s1, s1, 0, false, bytes32(uint256(11)));
        engine.revealTicket(lid, t2, s2, s2, 0, false, bytes32(uint256(12)));
        engine.revealTicket(lid, t3, s3, s3, 0, false, bytes32(uint256(13)));
        engine.revealTicket(lid, th, h1, h1, 0, false, bytes32(uint256(14)));

        vm.warp(block.timestamp + 65);
        engine.settleGhostWindow(lid);

        T.LaunchState memory L = engine.getLaunch(lid);
        uint256 maxGhostTokens = (800_000_000 ether * 2500) / 10_000; // 200,000,000 tokens
        assertLe(L.tokensSold, maxGhostTokens, "Total Ghost allocation MUST NOT exceed 25% public cap");

        engine.claimStealthAllocation(lid, t1);
        engine.claimStealthAllocation(lid, t2);
        engine.claimStealthAllocation(lid, t3);
        engine.claimStealthAllocation(lid, th);

        // Honest retail got exact 1/16th pro-rata fill AND got excess unused BNB refunded to stealth h1
        assertGt(engine.stealthTokenBalances(lid, h1), 12_000_000 ether, "Honest retail got fair pro-rata fill");
        assertGt(engine.pendingRefunds(lid, h1), 0.8 ether, "Unused oversubscribed BNB refunded to stealth");
    }

    /// @notice Vector 5: Free-Option Commit-Griefing / Non-Reveal Withholding -> 5% slashed directly to LP!
    function testAttack5_CommitGrieferSlashedToLpReserve() public {
        uint256 lid = _launch();
        vm.prank(griefer);
        uint256 tGrief = engine.commitTicket{value: 5 ether}(lid, 3, keccak256("withheld-secret"));

        // Griefer refuses to reveal during reveal phase
        vm.warp(block.timestamp + 185);
        engine.settleGhostWindow(lid);

        // Anyone slashes unrevealed commit after revealEnd
        vm.prank(honest1);
        engine.slashUnrevealedTicket(lid, tGrief);

        T.LaunchState memory L = engine.getLaunch(lid);
        assertEq(L.slashedToLpReserve, 0.25 ether, "5% of 5 BNB (0.25 BNB) slashed to LP reserve");
        assertEq(engine.pendingRefunds(lid, griefer), 4.75 ether, "95% returned to griefer via pull refund");

        // Double-slash must revert
        vm.expectRevert(T.InvalidTicketStatus.selector);
        engine.slashUnrevealedTicket(lid, tGrief);
    }

    /// @notice Vector 6: Rogue Relayer tries to steal higher fee or redirect stealthRecipient -> REVERTS!
    function testAttack6_RogueRelayerFeeTamperingAndStealthHijackBlocked() public {
        uint256 lid = _launch();
        address stealth = vm.addr(PK_S1);
        address revealSigner = vm.addr(PK_R1);
        bytes32 salt = keccak256("s1");
        bytes32 cm = engine.computeCommitment(lid, 2, stealth, revealSigner, 0, false, salt);

        vm.prank(honest1);
        uint256 tid = engine.commitTicket{value: 1 ether}(lid, 2, cm);

        vm.warp(block.timestamp + 125);
        uint256 authorizedFee = 0.002 ether;
        uint256 deadline = block.timestamp + 30;
        bytes32 digest = engine.relayAuthDigest(lid, tid, rogueRelayer, authorizedFee, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(PK_R1, digest);

        // Attempt A: Rogue relayer tries to inflate fee from 0.002 -> 0.015 BNB
        vm.prank(rogueRelayer);
        vm.expectRevert(T.InvalidRelayerSignature.selector);
        engine.revealTicketWithRelayer(lid, tid, stealth, revealSigner, 0, false, salt, 0.015 ether, deadline, v, r, s);

        // Attempt B: Rogue relayer tries to substitute their own address as stealthRecipient
        vm.prank(rogueRelayer);
        vm.expectRevert(T.InvalidCommitment.selector);
        engine.revealTicketWithRelayer(
            lid, tid, rogueRelayer, revealSigner, 0, false, salt, authorizedFee, deadline, v, r, s
        );
    }

    /// @notice Vector 7: Slippage-Protected Ticket Excluded Cleanly with 100% Refund & Zero Stranded Funds.
    function testAttack7_SlippageProtectedTicketRefundedCleanlyWithoutStranding() public {
        uint256 lid = _launch();
        address h1 = vm.addr(PK_S1);
        address h2 = vm.addr(PK_S2);

        // h1 demands impossibly high minTokensOut (190M tokens for 1 BNB when total batch is 2 BNB)
        bytes32 c1 = engine.computeCommitment(lid, 2, h1, h1, 190_000_000 ether, false, bytes32(uint256(1)));
        bytes32 c2 = engine.computeCommitment(lid, 2, h2, h2, 100_000_000 ether, false, bytes32(uint256(2)));

        vm.prank(honest1);
        uint256 t1 = engine.commitTicket{value: 1 ether}(lid, 2, c1);
        vm.prank(honest2);
        uint256 t2 = engine.commitTicket{value: 1 ether}(lid, 2, c2);

        vm.warp(block.timestamp + 125);
        engine.revealTicket(lid, t1, h1, h1, 190_000_000 ether, false, bytes32(uint256(1)));
        engine.revealTicket(lid, t2, h2, h2, 100_000_000 ether, false, bytes32(uint256(2)));

        vm.warp(block.timestamp + 65);
        engine.settleGhostWindow(lid);

        // h1 is cleanly SlippageRefunded 100% of 1 BNB; h2 settles solo and gets full 155.9M tokens!
        assertEq(engine.pendingRefunds(lid, h1), 1 ether, "h1 refunded 100% on slippage violation");
        engine.claimStealthAllocation(lid, t2);
        assertGt(engine.stealthTokenBalances(lid, h2), 150_000_000 ether, "h2 filled cleanly");
    }

    /// @notice Vector 8: Token-Gated Club Proof Replay & Forged Balance Spoofing -> REVERTS!
    function testAttack8_StealthClubReplayAndForgedBalanceBlocked() public {
        uint256 lid = _launch();
        address whale = vm.addr(PK_S1);
        address spoof = vm.addr(PK_SNIPER);

        bytes32 leafWhale = keccak256(abi.encodePacked(lid, whale, uint256(200_000_000 ether)));
        bytes32 leafSmall = keccak256(abi.encodePacked(lid, spoof, uint256(10_000_000 ether)));
        bytes32 root = leafWhale <= leafSmall
            ? keccak256(abi.encodePacked(leafWhale, leafSmall))
            : keccak256(abi.encodePacked(leafSmall, leafWhale));

        bytes32 clubId = keccak256("WHALE_CHAT");
        uint256 minBal = 100_000_000 ether;
        vm.prank(creator);
        engine.registerClubRoot(lid, clubId, root, minBal);

        // Attempt A: Small holder tries to claim whale club -> fails minBal check
        bytes32 null1 = keccak256("null-1");
        bytes32 dSpoof = keccak256(
            abi.encodePacked(
                "\x19\x01",
                engine.DOMAIN_SEPARATOR(),
                keccak256(abi.encode(engine.CLUB_CLAIM_TYPEHASH(), lid, clubId, null1, minBal))
            )
        );
        (uint8 vs, bytes32 rs, bytes32 ss) = vm.sign(PK_SNIPER, dSpoof);
        bytes32[] memory proofSpoof = new bytes32[](1);
        proofSpoof[0] = leafWhale;

        vm.expectRevert(T.InvalidClubProof.selector);
        engine.verifyStealthClubMembership(lid, clubId, spoof, 10_000_000 ether, null1, proofSpoof, vs, rs, ss);

        // Attempt B: Whale succeeds once, then replay of same sessionNullifier REVERTS!
        bytes32 null2 = keccak256("null-2");
        bytes32 dWhale = keccak256(
            abi.encodePacked(
                "\x19\x01",
                engine.DOMAIN_SEPARATOR(),
                keccak256(abi.encode(engine.CLUB_CLAIM_TYPEHASH(), lid, clubId, null2, minBal))
            )
        );
        (uint8 vw, bytes32 rw, bytes32 sw) = vm.sign(PK_S1, dWhale);
        bytes32[] memory proofWhale = new bytes32[](1);
        proofWhale[0] = leafSmall;

        assertTrue(
            engine.verifyStealthClubMembership(lid, clubId, whale, 200_000_000 ether, null2, proofWhale, vw, rw, sw),
            "First valid proof succeeds"
        );

        vm.expectRevert(T.ClubNullifierAlreadyUsed.selector);
        engine.verifyStealthClubMembership(lid, clubId, whale, 200_000_000 ether, null2, proofWhale, vw, rw, sw);
    }
}
