// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20Minimal} from "./interfaces/OpenFourInterfaces.sol";
import {GhostCurveTypes as T} from "./GhostCurveTypes.sol";

/// @title GhostCurveEngine
/// @notice Anti-Sniper Sealed-Launch, Fixed-Denomination Commit-Reveal & Uniform-Clearing
///         Bonding-Curve Engine for Four.meme memecoins and 4Stock ("Stock Meme") assets on BNB Chain.
/// @dev Privacy Guarantees & Auditable Public Rules:
///      1. PRIVATE during Commit Window: stealthRecipient, decoy-vs-real intent, minTokensOut,
///         and odd deposit sizes (quantized to 4 fixed-denomination tiers).
///      2. UNLINKABLE at Reveal & Claim: optional permissionless EIP-712 gasless relayer authorized
///         by an ephemeral `revealSigner` breaks depositor <-> stealthRecipient gas-funding graphs.
///      3. PUBLIC & AUDITABLE Rules: exact `maxGhostSupplyBps` ceiling, fixed uniform clearing price
///         (0-wei advantage for reveal ordering), 100% wei conservation, and non-reveal griefing slash
///         routed to LP reserve rather than any admin.
///      4. SELECTIVE DISCLOSURE: Merkle + nullifier token-gated club verifier lets stealth holders
///         prove balance eligibility without exposing their primary wallet.
contract GhostCurveEngine {
    using T for *;

    bytes32 public constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 public constant COMMIT_TYPEHASH = keccak256(
        "GhostCommit(uint256 chainId,address engine,uint256 launchId,uint8 tierId,address stealthRecipient,address revealSigner,uint256 minTokensOut,bool isDecoy,bytes32 salt)"
    );
    bytes32 public constant RELAY_AUTH_TYPEHASH = keccak256(
        "GhostRelayAuth(uint256 launchId,uint256 ticketId,address relayer,uint256 relayerFee,uint256 deadline)"
    );
    bytes32 public constant CLUB_CLAIM_TYPEHASH = keccak256(
        "GhostClubClaim(uint256 launchId,bytes32 clubId,bytes32 sessionNullifier,uint256 minBalance)"
    );

    bytes32 public immutable DOMAIN_SEPARATOR;
    address public immutable feeRecipient;

    uint256 private _locked = 1;
    uint256 public nextLaunchId = 1;

    mapping(uint256 => T.LaunchState) internal _launches;
    mapping(uint256 => mapping(uint256 => T.Ticket)) internal _tickets;
    mapping(uint256 => uint256[]) internal _revealedRealTicketIds;
    mapping(uint256 => mapping(address => uint256)) public stealthTokenBalances;
    mapping(uint256 => mapping(address => uint256)) public pendingRefunds;
    mapping(uint256 => uint256) public totalPendingRefunds;

    // Selective-disclosure Merkle club verification (token-gated communities without wallet doxxing)
    mapping(uint256 => mapping(bytes32 => bytes32)) public clubMerkleRoots; // launchId => clubId => root
    mapping(uint256 => mapping(bytes32 => uint256)) public clubMinBalances; // launchId => clubId => minBalance
    mapping(bytes32 => bool) public usedClubNullifiers;

    event GhostLaunchCreated(
        uint256 indexed launchId,
        address indexed creator,
        address indexed quoteAsset,
        string name,
        string symbol,
        uint64 commitEnd,
        uint64 revealEnd,
        uint16 maxGhostSupplyBps
    );
    event TicketCommitted(
        uint256 indexed launchId,
        uint256 indexed ticketId,
        uint8 indexed tierId,
        uint256 depositAmount,
        bytes32 commitment
    );
    event TicketRevealed(
        uint256 indexed launchId,
        uint256 indexed ticketId,
        bool isDecoy,
        address indexed relayer,
        uint256 relayerFee
    );
    event GhostWindowSettled(
        uint256 indexed launchId,
        uint256 acceptedGrossQuote,
        uint256 curveQuote,
        uint256 tokensOut,
        uint256 uniformClearingPrice,
        uint256 acceptedTicketCount,
        uint256 slippageRefundedCount
    );
    event StealthAllocationClaimed(
        uint256 indexed launchId,
        uint256 indexed ticketId,
        address indexed stealthRecipient,
        uint256 tokensAllocated,
        uint256 excessRefunded
    );
    event UnrevealedTicketSlashed(
        uint256 indexed launchId,
        uint256 indexed ticketId,
        uint256 slashedToLp,
        uint256 refundedToDepositor
    );
    event PublicCurveBuy(
        uint256 indexed launchId,
        address indexed buyer,
        uint256 grossQuote,
        uint256 tokensOut,
        uint256 protocolFee,
        uint256 antiSniperToLp,
        bool graduated
    );
    event PublicCurveSell(
        uint256 indexed launchId,
        address indexed seller,
        uint256 tokensIn,
        uint256 netQuoteOut,
        uint256 protocolFee
    );
    event RefundWithdrawn(uint256 indexed launchId, address indexed recipient, uint256 amount);
    event ClubRootRegistered(uint256 indexed launchId, bytes32 indexed clubId, bytes32 merkleRoot, uint256 minBalance);
    event StealthClubVerified(
        uint256 indexed launchId, bytes32 indexed clubId, bytes32 indexed sessionNullifier, uint256 minBalance
    );

    modifier nonReentrant() {
        if (_locked != 1) revert T.Reentrancy();
        _locked = 2;
        _;
        _locked = 1;
    }

    constructor(address feeRecipient_) {
        if (feeRecipient_ == address(0)) revert T.InvalidConfig();
        feeRecipient = feeRecipient_;
        DOMAIN_SEPARATOR = keccak256(
            abi.encode(
                EIP712_DOMAIN_TYPEHASH,
                keccak256("GhostCurveEngine"),
                keccak256("1"),
                block.chainid,
                address(this)
            )
        );
    }

    // -------------------------------------------------------------------------
    // Phase 0: Create Launch
    // -------------------------------------------------------------------------

    function createGhostLaunch(T.LaunchConfig calldata cfg) external returns (uint256 launchId) {
        if (
            cfg.virtualQuoteReserve == 0 || cfg.virtualTokenReserve == 0 || cfg.maxSaleTokens == 0
                || cfg.maxSaleTokens >= cfg.virtualTokenReserve || cfg.graduationQuote == 0
                || cfg.commitDuration == 0 || cfg.revealDuration == 0
                || cfg.maxGhostSupplyBps == 0 || cfg.maxGhostSupplyBps > T.MAX_GHOST_SUPPLY_BPS
                || cfg.tradingFeeBps > T.MAX_TRADING_FEE_BPS
                || cfg.nonRevealSlashBps > T.MAX_SLASH_BPS
                || cfg.postGhostAntiSniperBps > 5_000
        ) revert T.InvalidConfig();

        for (uint256 i = 0; i < 4; ++i) {
            if (cfg.tierAmounts[i] == 0) revert T.InvalidConfig();
            if (i > 0 && cfg.tierAmounts[i] <= cfg.tierAmounts[i - 1]) revert T.InvalidConfig();
        }

        launchId = nextLaunchId++;
        T.LaunchState storage L = _launches[launchId];
        L.creator = msg.sender;
        L.quoteAsset = cfg.quoteAsset;
        L.name = cfg.name;
        L.symbol = cfg.symbol;
        L.virtualQuoteReserve = cfg.virtualQuoteReserve;
        L.virtualTokenReserve = cfg.virtualTokenReserve;
        L.maxSaleTokens = cfg.maxSaleTokens;
        L.graduationQuote = cfg.graduationQuote;
        L.commitStart = uint64(block.timestamp);
        L.commitEnd = uint64(block.timestamp + cfg.commitDuration);
        L.revealEnd = uint64(block.timestamp + cfg.commitDuration + cfg.revealDuration);
        L.maxGhostSupplyBps = cfg.maxGhostSupplyBps;
        L.tradingFeeBps = cfg.tradingFeeBps;
        L.nonRevealSlashBps = cfg.nonRevealSlashBps;
        L.postGhostAntiSniperBps = cfg.postGhostAntiSniperBps;
        L.antiSniperBlocks = cfg.antiSniperBlocks;
        L.allowDecoyTickets = cfg.allowDecoyTickets;
        L.tierAmounts = cfg.tierAmounts;

        emit GhostLaunchCreated(
            launchId,
            msg.sender,
            cfg.quoteAsset,
            cfg.name,
            cfg.symbol,
            L.commitEnd,
            L.revealEnd,
            cfg.maxGhostSupplyBps
        );
    }

    // -------------------------------------------------------------------------
    // Phase I: Sealed Fixed-Denomination Commitments (Zero Intent Leakage)
    // -------------------------------------------------------------------------

    function computeCommitment(
        uint256 launchId,
        uint8 tierId,
        address stealthRecipient,
        address revealSigner,
        uint256 minTokensOut,
        bool isDecoy,
        bytes32 salt
    ) public view returns (bytes32) {
        return keccak256(
            abi.encode(
                COMMIT_TYPEHASH,
                block.chainid,
                address(this),
                launchId,
                tierId,
                stealthRecipient,
                revealSigner,
                minTokensOut,
                isDecoy,
                salt
            )
        );
    }

    function commitTicket(uint256 launchId, uint8 tierId, bytes32 commitment)
        external
        payable
        nonReentrant
        returns (uint256 ticketId)
    {
        T.LaunchState storage L = _launches[launchId];
        if (L.creator == address(0)) revert T.LaunchNotFound();
        if (block.timestamp < L.commitStart || block.timestamp >= L.commitEnd) revert T.NotInCommitPhase();
        if (tierId >= 4) revert T.InvalidTier();
        if (commitment == bytes32(0)) revert T.InvalidCommitment();

        uint256 depositAmount = L.tierAmounts[tierId];
        _pullQuote(L.quoteAsset, msg.sender, depositAmount);

        ticketId = ++L.ticketCount;
        L.unrevealedCount += 1;
        L.totalCommittedQuote += depositAmount;

        _tickets[launchId][ticketId] = T.Ticket({
            depositor: msg.sender,
            tierId: tierId,
            depositAmount: depositAmount,
            commitment: commitment,
            status: T.TicketStatus.Committed,
            isDecoy: false,
            stealthRecipient: address(0),
            revealSigner: address(0),
            minTokensOut: 0,
            netDepositAfterRelayer: 0
        });

        emit TicketCommitted(launchId, ticketId, tierId, depositAmount, commitment);
    }

    // -------------------------------------------------------------------------
    // Phase II: Direct or Gasless EIP-712 Relayed Reveal
    // -------------------------------------------------------------------------

    function revealTicket(
        uint256 launchId,
        uint256 ticketId,
        address stealthRecipient,
        address revealSigner,
        uint256 minTokensOut,
        bool isDecoy,
        bytes32 salt
    ) external nonReentrant {
        _revealInternal(launchId, ticketId, stealthRecipient, revealSigner, minTokensOut, isDecoy, salt, address(0), 0);
    }

    function revealTicketWithRelayer(
        uint256 launchId,
        uint256 ticketId,
        address stealthRecipient,
        address revealSigner,
        uint256 minTokensOut,
        bool isDecoy,
        bytes32 salt,
        uint256 relayerFee,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant {
        if (block.timestamp > deadline) revert T.RelayerDeadlineExpired();
        T.Ticket storage tk = _tickets[launchId][ticketId];
        uint256 maxRelayerFee = (tk.depositAmount * T.MAX_RELAYER_FEE_BPS) / T.BPS_DENOMINATOR;
        if (relayerFee > maxRelayerFee) revert T.RelayerFeeTooHigh();

        bytes32 digest = relayAuthDigest(launchId, ticketId, msg.sender, relayerFee, deadline);
        address recovered = _recoverSigner(digest, v, r, s);
        if (recovered == address(0) || recovered != revealSigner) revert T.InvalidRelayerSignature();

        _revealInternal(
            launchId, ticketId, stealthRecipient, revealSigner, minTokensOut, isDecoy, salt, msg.sender, relayerFee
        );
    }

    function relayAuthDigest(
        uint256 launchId,
        uint256 ticketId,
        address relayer,
        uint256 relayerFee,
        uint256 deadline
    ) public view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(RELAY_AUTH_TYPEHASH, launchId, ticketId, relayer, relayerFee, deadline));
        return keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR, structHash));
    }

    function _revealInternal(
        uint256 launchId,
        uint256 ticketId,
        address stealthRecipient,
        address revealSigner,
        uint256 minTokensOut,
        bool isDecoy,
        bytes32 salt,
        address relayer,
        uint256 relayerFee
    ) internal {
        T.LaunchState storage L = _launches[launchId];
        if (L.creator == address(0)) revert T.LaunchNotFound();
        if (block.timestamp < L.commitEnd || block.timestamp >= L.revealEnd) revert T.NotInRevealPhase();

        T.Ticket storage tk = _tickets[launchId][ticketId];
        if (tk.status != T.TicketStatus.Committed) revert T.InvalidTicketStatus();
        if (stealthRecipient == address(0)) revert T.InvalidStealthRecipient();
        if (isDecoy && !L.allowDecoyTickets) revert T.DecoysDisabled();

        bytes32 expected = computeCommitment(
            launchId, tk.tierId, stealthRecipient, revealSigner, minTokensOut, isDecoy, salt
        );
        if (expected != tk.commitment) revert T.InvalidCommitment();

        tk.stealthRecipient = stealthRecipient;
        tk.revealSigner = revealSigner;
        tk.minTokensOut = minTokensOut;
        tk.isDecoy = isDecoy;
        uint256 netAfterRelayer = tk.depositAmount - relayerFee;
        tk.netDepositAfterRelayer = netAfterRelayer;

        L.unrevealedCount -= 1;

        if (relayerFee > 0 && relayer != address(0)) {
            _creditRefund(launchId, relayer, relayerFee);
        }

        if (isDecoy) {
            tk.status = T.TicketStatus.DecoyRefunded;
            L.revealedDecoyCount += 1;
            _creditRefund(launchId, stealthRecipient, netAfterRelayer);
        } else {
            tk.status = T.TicketStatus.Revealed;
            L.revealedRealCount += 1;
            L.totalRevealedRealNetQuote += netAfterRelayer;
            _revealedRealTicketIds[launchId].push(ticketId);
        }

        emit TicketRevealed(launchId, ticketId, isDecoy, relayer, relayerFee);
    }

    // -------------------------------------------------------------------------
    // Phase III: Atomic Uniform-Price Curve Clearing (Zero Reveal-Order Edge)
    // -------------------------------------------------------------------------

    function settleGhostWindow(uint256 launchId) external nonReentrant {
        T.LaunchState storage L = _launches[launchId];
        if (L.creator == address(0)) revert T.LaunchNotFound();
        if (block.timestamp < L.revealEnd) revert T.RevealPhaseNotEnded();
        if (L.settled) revert T.AlreadySettled();

        uint256[] storage realIds = _revealedRealTicketIds[launchId];
        uint256 count = realIds.length;

        if (count == 0) {
            L.settled = true;
            L.settledBlock = uint64(block.number);
            emit GhostWindowSettled(launchId, 0, 0, 0, 0, 0, 0);
            return;
        }

        uint256 maxGhostTokens = (L.maxSaleTokens * L.maxGhostSupplyBps) / T.BPS_DENOMINATOR;
        // Net curve quote needed to purchase exactly maxGhostTokens on x * y = k:
        // Δq = V_q * Δt / (V_t - Δt)
        uint256 maxCurveQuoteForCap = (L.virtualQuoteReserve * maxGhostTokens) / (L.virtualTokenReserve - maxGhostTokens);
        // Gross quote cap including protocol fee: gross = curveQuote * (10000 + feeBps) / 10000
        uint256 maxGrossQuoteForCap = (maxCurveQuoteForCap * (T.BPS_DENOMINATOR + L.tradingFeeBps)) / T.BPS_DENOMINATOR;
        if (maxGrossQuoteForCap > L.graduationQuote) {
            maxGrossQuoteForCap = L.graduationQuote;
        }

        // Iteratively filter out any ticket whose `minTokensOut` cannot be satisfied under the
        // resulting uniform clearing allocation, refunding 100% of its net deposit cleanly.
        bool[] memory excluded = new bool[](count);
        uint256 activeGrossQuote = L.totalRevealedRealNetQuote;
        uint256 slippageRefundedCount = 0;

        while (activeGrossQuote > 0) {
            uint256 candAcceptedGross = activeGrossQuote > maxGrossQuoteForCap ? maxGrossQuoteForCap : activeGrossQuote;
            uint256 candCurveQuote = (candAcceptedGross * T.BPS_DENOMINATOR) / (T.BPS_DENOMINATOR + L.tradingFeeBps);
            uint256 candTokensOut = (L.virtualTokenReserve * candCurveQuote) / (L.virtualQuoteReserve + candCurveQuote);
            if (candTokensOut > maxGhostTokens) {
                candTokensOut = maxGhostTokens;
            }

            bool anyExcludedThisPass = false;
            for (uint256 i = 0; i < count; ++i) {
                if (excluded[i]) continue;
                T.Ticket storage tk = _tickets[launchId][realIds[i]];
                uint256 ticketTokens = (candTokensOut * tk.netDepositAfterRelayer) / activeGrossQuote;
                if (ticketTokens < tk.minTokensOut) {
                    excluded[i] = true;
                    activeGrossQuote -= tk.netDepositAfterRelayer;
                    tk.status = T.TicketStatus.SlippageRefunded;
                    _creditRefund(launchId, tk.stealthRecipient, tk.netDepositAfterRelayer);
                    slippageRefundedCount += 1;
                    anyExcludedThisPass = true;
                }
            }
            if (!anyExcludedThisPass) break;
        }

        if (activeGrossQuote == 0) {
            L.settled = true;
            L.settledBlock = uint64(block.number);
            emit GhostWindowSettled(launchId, 0, 0, 0, 0, 0, slippageRefundedCount);
            return;
        }

        uint256 acceptedGrossQuote = activeGrossQuote > maxGrossQuoteForCap ? maxGrossQuoteForCap : activeGrossQuote;
        uint256 curveQuote = (acceptedGrossQuote * T.BPS_DENOMINATOR) / (T.BPS_DENOMINATOR + L.tradingFeeBps);
        uint256 protocolFee = acceptedGrossQuote - curveQuote;
        uint256 tokensOut = (L.virtualTokenReserve * curveQuote) / (L.virtualQuoteReserve + curveQuote);
        if (tokensOut > maxGhostTokens) {
            tokensOut = maxGhostTokens;
        }

        // Single atomic bonding-curve sweep
        L.virtualQuoteReserve += curveQuote;
        L.virtualTokenReserve -= tokensOut;
        L.tokensSold += tokensOut;
        L.fundsRaised += curveQuote;
        L.protocolFeesAccrued += protocolFee;
        L.batchAcceptedGrossQuote = activeGrossQuote; // denominator for pro-rata ticket claims
        L.batchCurveQuote = acceptedGrossQuote;       // actual gross spent on curve + fee
        L.batchTokensOut = tokensOut;
        L.uniformClearingPrice = tokensOut > 0 ? (acceptedGrossQuote * 1e18) / tokensOut : 0;
        L.settled = true;
        L.settledBlock = uint64(block.number);
        if (L.fundsRaised >= L.graduationQuote || L.tokensSold >= L.maxSaleTokens) {
            L.graduated = true;
        }

        // Credit protocol fee to feeRecipient (pull pattern for zero griefing)
        if (protocolFee > 0) {
            _creditRefund(launchId, feeRecipient, protocolFee);
        }

        emit GhostWindowSettled(
            launchId,
            acceptedGrossQuote,
            curveQuote,
            tokensOut,
            L.uniformClearingPrice,
            count - slippageRefundedCount,
            slippageRefundedCount
        );
    }

    /// @notice Permissionlessly delivers a settled ticket's stealth token allocation (and any
    ///         oversubscription pro-rata excess refund) directly to `stealthRecipient`.
    function claimStealthAllocation(uint256 launchId, uint256 ticketId) external nonReentrant {
        T.LaunchState storage L = _launches[launchId];
        if (!L.settled) revert T.NotSettled();

        T.Ticket storage tk = _tickets[launchId][ticketId];
        if (tk.status != T.TicketStatus.Revealed || tk.isDecoy) revert T.InvalidTicketStatus();

        tk.status = T.TicketStatus.Claimed;

        uint256 allocatedTokens = (L.batchTokensOut * tk.netDepositAfterRelayer) / L.batchAcceptedGrossQuote;
        // Ceiling division on grossSpent ensures sum(excessRefund) never exceeds actual oversubscription excess.
        uint256 grossSpent =
            (L.batchCurveQuote * tk.netDepositAfterRelayer + L.batchAcceptedGrossQuote - 1) / L.batchAcceptedGrossQuote;
        if (grossSpent > tk.netDepositAfterRelayer) {
            grossSpent = tk.netDepositAfterRelayer;
        }
        uint256 excessRefund = tk.netDepositAfterRelayer - grossSpent;

        stealthTokenBalances[launchId][tk.stealthRecipient] += allocatedTokens;
        if (excessRefund > 0) {
            _creditRefund(launchId, tk.stealthRecipient, excessRefund);
        }

        emit StealthAllocationClaimed(launchId, ticketId, tk.stealthRecipient, allocatedTokens, excessRefund);
    }

    /// @notice Slashes an unrevealed commit after revealEnd to defeat commit-griefing / free-option withholding.
    ///         100% of slashed quote goes directly to the bonding-curve LP reserve (`slashedToLpReserve`).
    function slashUnrevealedTicket(uint256 launchId, uint256 ticketId) external nonReentrant {
        T.LaunchState storage L = _launches[launchId];
        if (L.creator == address(0)) revert T.LaunchNotFound();
        if (block.timestamp < L.revealEnd) revert T.RevealPhaseNotEnded();

        T.Ticket storage tk = _tickets[launchId][ticketId];
        if (tk.status != T.TicketStatus.Committed) revert T.InvalidTicketStatus();

        tk.status = T.TicketStatus.Slashed;
        L.unrevealedCount -= 1;

        uint256 slashAmount = (tk.depositAmount * L.nonRevealSlashBps) / T.BPS_DENOMINATOR;
        uint256 refundAmount = tk.depositAmount - slashAmount;

        L.slashedToLpReserve += slashAmount;
        if (refundAmount > 0) {
            _creditRefund(launchId, tk.depositor, refundAmount);
        }

        emit UnrevealedTicketSlashed(launchId, ticketId, slashAmount, refundAmount);
    }

    // -------------------------------------------------------------------------
    // Phase IV: Post-Ghost Public Bonding Curve Trading (Decaying Anti-Sniper Ladder)
    // -------------------------------------------------------------------------

    function currentPostGhostAntiSniperBps(uint256 launchId) public view returns (uint256) {
        T.LaunchState storage L = _launches[launchId];
        if (!L.settled || L.postGhostAntiSniperBps == 0 || L.antiSniperBlocks == 0) return 0;
        if (block.number <= L.settledBlock) return L.postGhostAntiSniperBps;
        uint256 elapsed = block.number - L.settledBlock;
        if (elapsed >= L.antiSniperBlocks) return 0;
        return (uint256(L.postGhostAntiSniperBps) * (L.antiSniperBlocks - elapsed)) / L.antiSniperBlocks;
    }

    function publicBuy(uint256 launchId, uint256 grossQuote, uint256 minTokensOut, address recipient)
        external
        payable
        nonReentrant
        returns (uint256 tokensOut)
    {
        T.LaunchState storage L = _launches[launchId];
        if (L.creator == address(0)) revert T.LaunchNotFound();
        if (!L.settled) revert T.NotSettled();
        if (L.graduated) revert T.AlreadyGraduated();
        if (grossQuote == 0) revert T.ZeroAmount();
        if (recipient == address(0)) revert T.InvalidStealthRecipient();

        _pullQuote(L.quoteAsset, msg.sender, grossQuote);

        uint256 antiSniperBps = currentPostGhostAntiSniperBps(launchId);
        uint256 totalFeeBps = uint256(L.tradingFeeBps) + antiSniperBps;
        uint256 curveQuote = (grossQuote * T.BPS_DENOMINATOR) / (T.BPS_DENOMINATOR + totalFeeBps);
        uint256 totalFee = grossQuote - curveQuote;
        uint256 protocolFee = totalFeeBps > 0 ? (totalFee * L.tradingFeeBps) / totalFeeBps : 0;
        uint256 antiSniperFee = totalFee - protocolFee;

        // Clamp at graduation cap and refund unused quote if buy crosses graduation
        uint256 remainingRaise = L.graduationQuote > L.fundsRaised ? L.graduationQuote - L.fundsRaised : 0;
        uint256 unusedRefund = 0;
        if (curveQuote > remainingRaise) {
            uint256 actualCurveQuote = remainingRaise;
            uint256 actualGross = (actualCurveQuote * (T.BPS_DENOMINATOR + totalFeeBps)) / T.BPS_DENOMINATOR;
            unusedRefund = grossQuote > actualGross ? grossQuote - actualGross : 0;
            curveQuote = actualCurveQuote;
            uint256 actualFee = actualGross - actualCurveQuote;
            protocolFee = totalFeeBps > 0 ? (actualFee * L.tradingFeeBps) / totalFeeBps : 0;
            antiSniperFee = actualFee - protocolFee;
        }

        tokensOut = (L.virtualTokenReserve * curveQuote) / (L.virtualQuoteReserve + curveQuote);
        uint256 remainingTokens = L.maxSaleTokens - L.tokensSold;
        if (tokensOut > remainingTokens) {
            tokensOut = remainingTokens;
        }
        if (tokensOut < minTokensOut) revert T.SlippageExceeded();

        L.virtualQuoteReserve += curveQuote;
        L.virtualTokenReserve -= tokensOut;
        L.tokensSold += tokensOut;
        L.fundsRaised += curveQuote;
        L.protocolFeesAccrued += protocolFee;
        L.antiSniperFeesToLp += antiSniperFee;

        stealthTokenBalances[launchId][recipient] += tokensOut;

        if (protocolFee > 0) {
            _creditRefund(launchId, feeRecipient, protocolFee);
        }
        if (unusedRefund > 0) {
            _creditRefund(launchId, msg.sender, unusedRefund);
        }
        if (L.fundsRaised >= L.graduationQuote || L.tokensSold >= L.maxSaleTokens) {
            L.graduated = true;
        }

        emit PublicCurveBuy(launchId, recipient, grossQuote - unusedRefund, tokensOut, protocolFee, antiSniperFee, L.graduated);
    }

    function publicSell(uint256 launchId, uint256 tokensIn, uint256 minQuoteOut, address payoutRecipient)
        external
        nonReentrant
        returns (uint256 netQuoteOut)
    {
        T.LaunchState storage L = _launches[launchId];
        if (L.creator == address(0)) revert T.LaunchNotFound();
        if (!L.settled) revert T.NotSettled();
        if (L.graduated) revert T.AlreadyGraduated();
        if (tokensIn == 0) revert T.ZeroAmount();
        if (payoutRecipient == address(0)) revert T.InvalidStealthRecipient();
        if (stealthTokenBalances[launchId][msg.sender] < tokensIn) revert T.InsufficientStealthBalance();

        stealthTokenBalances[launchId][msg.sender] -= tokensIn;

        uint256 grossQuoteOut = (L.virtualQuoteReserve * tokensIn) / (L.virtualTokenReserve + tokensIn);
        if (grossQuoteOut > L.fundsRaised) {
            grossQuoteOut = L.fundsRaised;
        }
        uint256 protocolFee = (grossQuoteOut * L.tradingFeeBps) / T.BPS_DENOMINATOR;
        netQuoteOut = grossQuoteOut - protocolFee;
        if (netQuoteOut < minQuoteOut) revert T.SlippageExceeded();

        L.virtualQuoteReserve -= grossQuoteOut;
        L.virtualTokenReserve += tokensIn;
        L.tokensSold -= tokensIn;
        L.fundsRaised -= grossQuoteOut;
        L.protocolFeesAccrued += protocolFee;

        if (protocolFee > 0) {
            _creditRefund(launchId, feeRecipient, protocolFee);
        }
        _pushQuote(L.quoteAsset, payoutRecipient, netQuoteOut);

        emit PublicCurveSell(launchId, msg.sender, tokensIn, netQuoteOut, protocolFee);
    }

    function withdrawRefund(uint256 launchId) external nonReentrant returns (uint256 amount) {
        T.LaunchState storage L = _launches[launchId];
        if (L.creator == address(0)) revert T.LaunchNotFound();
        amount = pendingRefunds[launchId][msg.sender];
        if (amount == 0) revert T.NothingToWithdraw();
        pendingRefunds[launchId][msg.sender] = 0;
        totalPendingRefunds[launchId] -= amount;
        _pushQuote(L.quoteAsset, msg.sender, amount);
        emit RefundWithdrawn(launchId, msg.sender, amount);
    }

    // -------------------------------------------------------------------------
    // Selective-Disclosure Token-Gated Club Proof (Zero Primary-Wallet Link)
    // -------------------------------------------------------------------------

    function registerClubRoot(uint256 launchId, bytes32 clubId, bytes32 merkleRoot, uint256 minBalance) external {
        T.LaunchState storage L = _launches[launchId];
        if (L.creator == address(0)) revert T.LaunchNotFound();
        if (msg.sender != L.creator) revert T.InvalidConfig();
        if (merkleRoot == bytes32(0) || minBalance == 0) revert T.InvalidConfig();
        clubMerkleRoots[launchId][clubId] = merkleRoot;
        clubMinBalances[launchId][clubId] = minBalance;
        emit ClubRootRegistered(launchId, clubId, merkleRoot, minBalance);
    }

    /// @notice Proves a stealth holder owns >= clubMinBalances[launchId][clubId] without linking
    ///         to their primary depositor wallet, using a Merkle proof + stealth EIP-712 signature
    ///         + single-use session nullifier to prevent replay across Sybil club memberships.
    function verifyStealthClubMembership(
        uint256 launchId,
        bytes32 clubId,
        address stealthAddr,
        uint256 balanceSnapshot,
        bytes32 sessionNullifier,
        bytes32[] calldata merkleProof,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external returns (bool) {
        bytes32 root = clubMerkleRoots[launchId][clubId];
        uint256 minBal = clubMinBalances[launchId][clubId];
        if (root == bytes32(0) || balanceSnapshot < minBal) revert T.InvalidClubProof();
        if (usedClubNullifiers[sessionNullifier]) revert T.ClubNullifierAlreadyUsed();

        // 1. Verify stealth holder signed this specific club session nullifier
        bytes32 structHash =
            keccak256(abi.encode(CLUB_CLAIM_TYPEHASH, launchId, clubId, sessionNullifier, minBal));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR, structHash));
        address recovered = _recoverSigner(digest, v, r, s);
        if (recovered == address(0) || recovered != stealthAddr) revert T.InvalidClubProof();

        // 2. Verify sorted-pair Merkle proof of (launchId, stealthAddr, balanceSnapshot)
        bytes32 computed = keccak256(abi.encodePacked(launchId, stealthAddr, balanceSnapshot));
        for (uint256 i = 0; i < merkleProof.length; ++i) {
            bytes32 sibling = merkleProof[i];
            if (computed <= sibling) {
                computed = keccak256(abi.encodePacked(computed, sibling));
            } else {
                computed = keccak256(abi.encodePacked(sibling, computed));
            }
        }
        if (computed != root) revert T.InvalidClubProof();

        usedClubNullifiers[sessionNullifier] = true;
        emit StealthClubVerified(launchId, clubId, sessionNullifier, minBal);
        return true;
    }

    // -------------------------------------------------------------------------
    // Public Auditable Views & Conservation Accounting
    // -------------------------------------------------------------------------

    function getLaunch(uint256 launchId) external view returns (T.LaunchState memory) {
        return _launches[launchId];
    }

    function getTicket(uint256 launchId, uint256 ticketId) external view returns (T.Ticket memory) {
        return _tickets[launchId][ticketId];
    }

    function getRevealedRealTicketIds(uint256 launchId) external view returns (uint256[] memory) {
        return _revealedRealTicketIds[launchId];
    }

    function currentSpotPrice(uint256 launchId) external view returns (uint256) {
        T.LaunchState storage L = _launches[launchId];
        if (L.virtualTokenReserve == 0) return 0;
        return (L.virtualQuoteReserve * 1e18) / L.virtualTokenReserve;
    }

    /// @notice Returns exact accounted quote liabilities for launchId (for conservation invariants).
    function accountedQuoteLiabilities(uint256 launchId)
        external
        view
        returns (
            uint256 curveReserve,
            uint256 slashedLp,
            uint256 antiSniperLp,
            uint256 pendingRefundLiability,
            uint256 unrevealedOrUnclaimedDepositLiability
        )
    {
        T.LaunchState storage L = _launches[launchId];
        curveReserve = L.fundsRaised;
        slashedLp = L.slashedToLpReserve;
        antiSniperLp = L.antiSniperFeesToLp;
        pendingRefundLiability = totalPendingRefunds[launchId];

        uint256 held = 0;
        for (uint256 i = 1; i <= L.ticketCount; ++i) {
            T.Ticket storage tk = _tickets[launchId][i];
            if (tk.status == T.TicketStatus.Committed) {
                held += tk.depositAmount;
            } else if (tk.status == T.TicketStatus.Revealed) {
                if (!L.settled) {
                    held += tk.netDepositAfterRelayer;
                } else {
                    uint256 grossSpent = (L.batchCurveQuote * tk.netDepositAfterRelayer + L.batchAcceptedGrossQuote - 1)
                        / L.batchAcceptedGrossQuote;
                    if (grossSpent > tk.netDepositAfterRelayer) {
                        grossSpent = tk.netDepositAfterRelayer;
                    }
                    held += tk.netDepositAfterRelayer - grossSpent;
                }
            }
        }
        unrevealedOrUnclaimedDepositLiability = held;
    }

    // -------------------------------------------------------------------------
    // Internal Helpers
    // -------------------------------------------------------------------------

    function _creditRefund(uint256 launchId, address recipient, uint256 amount) internal {
        pendingRefunds[launchId][recipient] += amount;
        totalPendingRefunds[launchId] += amount;
    }

    function _pullQuote(address quoteAsset, address from, uint256 amount) internal {
        if (quoteAsset == address(0)) {
            if (msg.value != amount) revert T.InvalidDepositAmount();
        } else {
            if (msg.value != 0) revert T.InvalidDepositAmount();
            bool ok = IERC20Minimal(quoteAsset).transferFrom(from, address(this), amount);
            if (!ok) revert T.TransferFailed();
        }
    }

    function _pushQuote(address quoteAsset, address to, uint256 amount) internal {
        if (quoteAsset == address(0)) {
            (bool ok,) = payable(to).call{value: amount}("");
            if (!ok) revert T.TransferFailed();
        } else {
            bool ok = IERC20Minimal(quoteAsset).transfer(to, amount);
            if (!ok) revert T.TransferFailed();
        }
    }

    function _recoverSigner(bytes32 digest, uint8 v, bytes32 r, bytes32 s) internal pure returns (address) {
        if (v != 27 && v != 28) return address(0);
        // Reject malleable upper-half s values (EIP-2)
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) {
            return address(0);
        }
        return ecrecover(digest, v, r, s);
    }
}
