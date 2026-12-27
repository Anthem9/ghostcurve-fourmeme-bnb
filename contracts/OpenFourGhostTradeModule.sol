// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {
    IOpenFourTradeModule,
    IOpenFourModuleSchema,
    OpenFourTypes,
    ParamDescriptor,
    ModuleEncodeSchema
} from "./interfaces/OpenFourInterfaces.sol";

/// @title OpenFourGhostTradeModule
/// @notice Drop-in OpenFour `IOpenFourTradeModule` + `IOpenFourModuleSchema` implementation.
/// @dev Plugs directly into Four.meme's OpenFour Contract Hub & OpenFour Boost Launchpad OS:
///      - During the Ghost Window (`block.timestamp < ghostWindowEnd`), rejects all direct public
///        mempool snipers (`allowed = false`) except the authorized GhostCurve batch settlement router,
///        enforcing sealed fixed-denomination commit-reveal fair entry.
///      - After the Ghost Window closes, opens public bonding-curve trading with a linear decaying
///        anti-sniper `FeeTier` routed directly to the token's LP/shielded rebate vault.
///      - Exposes `moduleEncodeSchema()` so OpenFour Boost renders the launch configuration UI
///        automatically with zero custom frontend glue.
contract OpenFourGhostTradeModule is IOpenFourTradeModule, IOpenFourModuleSchema {
    error GhostWindowActiveOnlyBatchRouter(uint256 ghostWindowEnd);
    error TradeModuleAlreadyInitialized();
    error TradeModuleNotInitialized();
    error TradeModuleWrongToken();
    error InvalidGhostTradeParams();

    struct GhostTradeInitParams {
        uint64 commitDuration;
        uint64 revealDuration;
        uint16 maxGhostSupplyBps;
        uint16 postGhostAntiSniperBps;
        uint32 antiSniperBlocks;
        address ghostRouter;
        address lpBonusVault;
    }

    bool private _initialized;
    address public boundToken;
    address public fourCore;
    string private _moduleVersion;
    bytes private _initParams;

    uint64 public launchTimestamp;
    uint64 public ghostWindowEnd;
    uint64 public postGhostStartBlock;
    uint16 public maxGhostSupplyBps;
    uint16 public postGhostAntiSniperBps;
    uint32 public antiSniperBlocks;
    address public ghostRouter;
    address public lpBonusVault;

    function init(address token, address fourCore_, bytes calldata params, string calldata moduleVersion_)
        external
        override
    {
        if (_initialized) revert TradeModuleAlreadyInitialized();
        if (token == address(0) || fourCore_ == address(0)) revert InvalidGhostTradeParams();

        (
            uint64 commitDuration_,
            uint64 revealDuration_,
            uint16 maxGhostSupplyBps_,
            uint16 postGhostAntiSniperBps_,
            uint32 antiSniperBlocks_,
            address ghostRouter_,
            address lpBonusVault_
        ) = abi.decode(params, (uint64, uint64, uint16, uint16, uint32, address, address));

        if (
            commitDuration_ == 0 || revealDuration_ == 0 || maxGhostSupplyBps_ == 0 || maxGhostSupplyBps_ > 5_000
                || postGhostAntiSniperBps_ > 5_000 || ghostRouter_ == address(0) || lpBonusVault_ == address(0)
        ) revert InvalidGhostTradeParams();

        _initialized = true;
        boundToken = token;
        fourCore = fourCore_;
        _moduleVersion = moduleVersion_;
        _initParams = params;

        launchTimestamp = uint64(block.timestamp);
        ghostWindowEnd = uint64(block.timestamp + commitDuration_ + revealDuration_);
        postGhostStartBlock = 0; // Latched on settlement (or estimated from elapsed seconds if unlatched)
        maxGhostSupplyBps = maxGhostSupplyBps_;
        postGhostAntiSniperBps = postGhostAntiSniperBps_;
        antiSniperBlocks = antiSniperBlocks_;
        ghostRouter = ghostRouter_;
        lpBonusVault = lpBonusVault_;
    }

    /// @notice Stable OpenFour tag descriptor (`ITagDescriptor`).
    function descriptor() external view override returns (bytes8 tagId, string memory tag, string memory version) {
        tag = "module.trade.ghost_curve";
        return (bytes8(keccak256(bytes(tag))), tag, _moduleVersion);
    }

    /// @notice Latches the exact BSC block when GhostCurve batch settlement completes.
    function markGhostSettled() external {
        if (!_initialized) revert TradeModuleNotInitialized();
        if (msg.sender != ghostRouter && msg.sender != fourCore) revert InvalidGhostTradeParams();
        if (postGhostStartBlock == 0) {
            postGhostStartBlock = uint64(block.number);
        }
    }

    /// @notice Evaluates trade eligibility & dynamic anti-sniper fee tiers for OpenFourCore.
    function evaluate(OpenFourTypes.TradeContext calldata ctx)
        external
        view
        override
        returns (OpenFourTypes.TradeResult memory)
    {
        if (!_initialized) revert TradeModuleNotInitialized();
        if (ctx.token != boundToken) revert TradeModuleWrongToken();

        // Phase I–II: Inside Ghost Window — only the uniform-clearing GhostCurve router may settle!
        if (ctx.timestamp < ghostWindowEnd) {
            if (ctx.trader != ghostRouter) {
                return OpenFourTypes.TradeResult({
                    allowed: false,
                    minAmount: 0,
                    maxAmount: 0,
                    fees: new OpenFourTypes.FeeTier[](0),
                    revertData: abi.encodeWithSelector(GhostWindowActiveOnlyBatchRouter.selector, ghostWindowEnd)
                });
            }
            // Enforce auditable Ghost Window supply ceiling on the batch router itself
            uint256 totalSupplyPool = ctx.remainingForSale;
            uint256 maxAllowed = (totalSupplyPool * maxGhostSupplyBps) / 10_000;
            return OpenFourTypes.TradeResult({
                allowed: true,
                minAmount: 0,
                maxAmount: maxAllowed,
                fees: new OpenFourTypes.FeeTier[](0),
                revertData: ""
            });
        }

        // Phase IV: Post-Ghost Public Trading with linear decaying anti-sniper surcharge on buys
        OpenFourTypes.FeeTier[] memory tiers;
        if (ctx.isBuy && postGhostAntiSniperBps > 0 && antiSniperBlocks > 0) {
            uint256 blocksSinceWindow = postGhostStartBlock > 0
                ? (ctx.blockNumber > postGhostStartBlock ? ctx.blockNumber - postGhostStartBlock : 0)
                : (ctx.timestamp > ghostWindowEnd ? ctx.timestamp - ghostWindowEnd : 0);
            // Decay over antiSniperBlocks after the Ghost Window opens
            if (blocksSinceWindow < antiSniperBlocks) {
                uint16 decayedBps =
                    uint16((uint256(postGhostAntiSniperBps) * (antiSniperBlocks - blocksSinceWindow)) / antiSniperBlocks);
                if (decayedBps > 0) {
                    tiers = new OpenFourTypes.FeeTier[](1);
                    tiers[0] = OpenFourTypes.FeeTier({recipient: lpBonusVault, bps: decayedBps});
                } else {
                    tiers = new OpenFourTypes.FeeTier[](0);
                }
            } else {
                tiers = new OpenFourTypes.FeeTier[](0);
            }
        } else {
            tiers = new OpenFourTypes.FeeTier[](0);
        }

        return OpenFourTypes.TradeResult({
            allowed: true,
            minAmount: 0,
            maxAmount: type(uint256).max,
            fees: tiers,
            revertData: ""
        });
    }

    /// @notice Auto-renders OpenFour Hub & OpenFour Boost configuration UI form with zero custom code.
    function moduleEncodeSchema() external pure override returns (ModuleEncodeSchema memory) {
        ParamDescriptor[] memory p = new ParamDescriptor[](7);
        p[0] = ParamDescriptor({
            name: "commitDuration",
            abiType: "uint64",
            decimals: 0,
            optional: false,
            title: "Ghost Commit Window (seconds)",
            defaultValue: "120",
            hint: "Duration where buyers submit sealed fixed-denomination tickets + decoy chaff",
            minValue: "30",
            maxValue: "3600"
        });
        p[1] = ParamDescriptor({
            name: "revealDuration",
            abiType: "uint64",
            decimals: 0,
            optional: false,
            title: "Stealth Reveal Window (seconds)",
            defaultValue: "60",
            hint: "Duration for direct or gasless EIP-712 relayer reveals before atomic uniform clearing",
            minValue: "30",
            maxValue: "1800"
        });
        p[2] = ParamDescriptor({
            name: "maxGhostSupplyBps",
            abiType: "uint16",
            decimals: 0,
            optional: false,
            title: "Max Ghost Window Supply Cap (bps)",
            defaultValue: "2500",
            hint: "Publicly verifiable ceiling (2500 = 25% of bonding supply) preventing insider bundling",
            minValue: "500",
            maxValue: "5000"
        });
        p[3] = ParamDescriptor({
            name: "postGhostAntiSniperBps",
            abiType: "uint16",
            decimals: 0,
            optional: true,
            title: "Post-Ghost Anti-Sniper Tax (bps)",
            defaultValue: "300",
            hint: "Initial decaying buy surcharge routed to LP reserve when public trading opens",
            minValue: "0",
            maxValue: "5000"
        });
        p[4] = ParamDescriptor({
            name: "antiSniperBlocks",
            abiType: "uint32",
            decimals: 0,
            optional: true,
            title: "Anti-Sniper Decay Horizon (blocks)",
            defaultValue: "20",
            hint: "Number of BSC blocks for post-Ghost surcharge to decay linearly to 0%",
            minValue: "0",
            maxValue: "200"
        });
        p[5] = ParamDescriptor({
            name: "ghostRouter",
            abiType: "address",
            decimals: 0,
            optional: false,
            title: "GhostCurve Batch Settlement Router",
            defaultValue: "0x0000000000000000000000000000000000000000",
            hint: "Authorized GhostCurveEngine contract settling the sealed uniform-price batch",
            minValue: "",
            maxValue: ""
        });
        p[6] = ParamDescriptor({
            name: "lpBonusVault",
            abiType: "address",
            decimals: 0,
            optional: false,
            title: "LP Bonus & Slashed-Deposit Vault",
            defaultValue: "0x0000000000000000000000000000000000000000",
            hint: "Receives post-Ghost anti-sniper surcharges and non-reveal slashes for LP depth",
            minValue: "",
            maxValue: ""
        });
        return ModuleEncodeSchema({kind: "trade", version: 1, params: p});
    }

    function getInitParams() external view override returns (bytes memory) {
        return _initParams;
    }
}
