// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {
    IOpenFourCustomDataModule,
    IOpenFourModuleSchema,
    OpenFourTypes,
    ParamDescriptor,
    ModuleEncodeSchema
} from "./interfaces/OpenFourInterfaces.sol";

/// @title OpenFourGhostCustomData
/// @notice Per-token OpenFour `IOpenFourCustomDataModule` storing GhostCurve public audit metrics,
///         4Stock -> bStock SIH graduation cutover metadata, and post-trade telemetry hooks.
contract OpenFourGhostCustomData is IOpenFourCustomDataModule, IOpenFourModuleSchema {
    error CustomDataAlreadyInitialized();
    error OnlyOpenFourCore();
    error InvalidCustomDataParams();

    bool private _initialized;
    address public boundToken;
    address public fourCore;
    string private _moduleVersion;

    uint256 public linkedGhostLaunchId;
    bool public isStockMeme4Stock;
    address public targetBStockAsset;

    uint256 public publicBuyCount;
    uint256 public publicSellCount;
    uint256 public cumulativeQuoteVolume;
    bool public migrated;
    uint256 public migratedTotalRaised;
    uint256 public migratedTimestamp;

    event GhostTelemetryUpdated(
        address indexed token, bool isBuy, uint256 executedAmount, uint256 traderQuote, uint256 blockNumber
    );
    event GhostMigrationRecorded(
        address indexed token,
        address indexed quoteAsset,
        bool stockMemeCutover,
        address targetBStockAsset,
        uint256 totalRaised
    );

    function init(address token, address fourCore_, bytes calldata params, string calldata moduleVersion_)
        external
        override
    {
        if (_initialized) revert CustomDataAlreadyInitialized();
        if (token == address(0) || fourCore_ == address(0)) revert InvalidCustomDataParams();

        (uint256 launchId_, bool isStockMeme_, address bStock_) = abi.decode(params, (uint256, bool, address));
        if (isStockMeme_ && bStock_ == address(0)) revert InvalidCustomDataParams();

        _initialized = true;
        boundToken = token;
        fourCore = fourCore_;
        _moduleVersion = moduleVersion_;
        linkedGhostLaunchId = launchId_;
        isStockMeme4Stock = isStockMeme_;
        targetBStockAsset = bStock_;
    }

    function descriptor() external view override returns (bytes8 tagId, string memory tag, string memory version) {
        tag = "module.data.ghost_curve";
        return (bytes8(keccak256(bytes(tag))), tag, _moduleVersion);
    }

    function afterHook(OpenFourTypes.TradeHookContext calldata ctx) external override {
        if (msg.sender != fourCore) revert OnlyOpenFourCore();
        if (ctx.isBuy) {
            publicBuyCount += 1;
        } else {
            publicSellCount += 1;
        }
        cumulativeQuoteVolume += ctx.traderQuote;
        emit GhostTelemetryUpdated(ctx.token, ctx.isBuy, ctx.executedAmount, ctx.traderQuote, ctx.blockNumber);
    }

    function onMigrate(OpenFourTypes.MigrateHookContext calldata ctx) external override {
        if (msg.sender != fourCore) revert OnlyOpenFourCore();
        migrated = true;
        migratedTotalRaised = ctx.totalRaised;
        migratedTimestamp = ctx.timestamp;
        emit GhostMigrationRecorded(
            ctx.token, ctx.quoteAsset, isStockMeme4Stock, targetBStockAsset, ctx.totalRaised
        );
    }

    function moduleEncodeSchema() external pure override returns (ModuleEncodeSchema memory) {
        ParamDescriptor[] memory p = new ParamDescriptor[](3);
        p[0] = ParamDescriptor({
            name: "linkedGhostLaunchId",
            abiType: "uint256",
            decimals: 0,
            optional: false,
            title: "GhostCurve Launch ID",
            defaultValue: "1",
            hint: "Launch ID on GhostCurveEngine linked to this OpenFour token",
            minValue: "1",
            maxValue: ""
        });
        p[1] = ParamDescriptor({
            name: "isStockMeme4Stock",
            abiType: "bool",
            decimals: 0,
            optional: true,
            title: "4Stock Stock-Meme Mode",
            defaultValue: "false",
            hint: "Enable 4Stock -> bStock PancakeSwap V4 SIH migration tracking",
            minValue: "",
            maxValue: ""
        });
        p[2] = ParamDescriptor({
            name: "targetBStockAsset",
            abiType: "address",
            decimals: 0,
            optional: true,
            title: "Target bStock Cutover Asset",
            defaultValue: "0x0000000000000000000000000000000000000000",
            hint: "Optional bStock ERC-20 address for 4Stock -> bStock SIH graduation",
            minValue: "",
            maxValue: ""
        });
        return ModuleEncodeSchema({kind: "customData", version: 1, params: p});
    }
}
